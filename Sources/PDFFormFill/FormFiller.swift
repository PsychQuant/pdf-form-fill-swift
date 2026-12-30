import CoreGraphics
import Foundation
import PDFVisualDiff

/// The outcome of filling a form. `passed` is false when any overlay check
/// found a pixel; the output file is written either way so it can be
/// inspected.
public struct FillResult: Sendable {
    public let output: URL
    public let pageSize: CGSize
    public let report: OverlayReport
    /// Field macros (`FieldA`, …) of the .tex that hold text but are used by no
    /// line that is not a comment, in order. Their text is not on the form,
    /// and the pixel checks cannot tell: they compare against the overlay.
    public let unusedFields: [String]
    public var passed: Bool { report.passed }
}

/// Compile → stamp → verify, in one call.
public enum FormFiller {

    /// Everything that can be checked without the engine is checked first,
    /// so a bad resolution, an output path that names an input, or an
    /// unusable original fails before any file is written. The original is
    /// rendered before the output is written, and the overlay's temporary
    /// directory is removed when the call returns.
    public static func fill(tex: URL, output: URL, pageMode: PageMode = .a4, dpi: Double = 144,
                            engine: String = "xelatex", diffDirectory: URL? = nil,
                            timeout: Double = OverlayCompiler.defaultTimeout) throws -> FillResult {
        guard dpi.isFinite, dpi > 0, dpi <= PageRaster.maxDPI else { throw PDFVisualDiffError.invalidResolution(dpi) }
        guard timeout.isFinite, timeout > 0 else { throw FormFillError.invalidTimeout(timeout) }
        // A .tex reached through a symbolic link behaves like the file itself:
        // \BlankForm and TeX's relative paths resolve next to the real file.
        let tex = tex.resolvingSymlinksInPath()
        let source = try OverlaySource(contentsOf: tex)
        let original = try blankForm(for: tex, source: source)
        try FormStamper.refuseOverwriting(inputs: [(original, "blank form"), (tex, ".tex source")], with: output)
        let protected = [(output, "output"), (original, "blank form"), (tex, ".tex source")]
        try refuseArtifactCollisions(diffDirectory, protected)
        let target = try FormStamper.targetSize(original: original, pageMode: pageMode)
        // One bitmap height for every render compared below: anti-aliasing
        // is not invariant under the height, and in page mode a4 the original
        // and the output differ in height.
        let (originalDocument, originalPage) = try firstPage(of: original)
        defer { withExtendedLifetime(originalDocument) {} }
        let originalHeight = originalPage.getBoxRect(.cropBox).height
        let firstCanvas = PageRaster.canvasHeight(heights: [originalHeight, target.height], dpi: dpi)
        let firstRaster = try PageRaster.render(page: originalPage, dpi: dpi, canvasHeight: firstCanvas)

        let overlay = try OverlayCompiler(engine: engine).compile(tex: tex, pageSize: target, timeout: timeout)
        defer { OverlayCompiler.discard(overlay) }
        // The compiled overlay may be up to 0.01 bp taller than the target,
        // one more row at some resolutions; the original is then drawn again
        // on the taller canvas, still before the output is written.
        let (overlayDocument, overlayPage) = try firstPage(of: overlay)
        defer { withExtendedLifetime(overlayDocument) {} }
        let overlayHeight = overlayPage.getBoxRect(.cropBox).height
        let canvas = PageRaster.canvasHeight(heights: [originalHeight, target.height, overlayHeight], dpi: dpi)
        let originalRaster = canvas == firstCanvas
            ? firstRaster
            : try PageRaster.render(url: original, pageIndex: 0, dpi: dpi, canvasHeight: canvas)
        // Ink beyond the overlay's page is clipped from every render, so the
        // overlay checks would never see typed text that was cut off.
        let offPage = try PageGeometry.inkOutsideCropBox(page: overlayPage)
        guard offPage == 0 else { throw FormFillError.overlayInkOffPage(pixels: offPage) }
        // The render covers one page beyond each edge; the content stream
        // finds drawing more than 0.9 of a page off, at any distance.
        let extent = ContentExtent.scan(page: overlayPage)
        guard extent.outside == 0 else { throw FormFillError.overlayTextOffPage(characters: extent.outside) }
        guard extent.undecidable == 0 else { throw FormFillError.overlayUnverifiable(parts: extent.undecidable) }
        try FormStamper.stamp(original: original, overlay: overlay, pageMode: pageMode, output: output)

        let verification = try OverlayVerifier.verify(
            original: originalRaster,
            output: PageRaster.render(url: output, pageIndex: 0, dpi: dpi, canvasHeight: canvas),
            overlay: PageRaster.render(url: overlay, pageIndex: 0, dpi: dpi, canvasHeight: canvas))
        if let diffDirectory {
            // Checked again now that the output exists, by file identity too.
            try refuseArtifactCollisions(diffDirectory, protected)
            try DiffArtifacts.write(diff: verification.diff, checks: verification.report.checks, to: diffDirectory)
        }
        let (outputDocument, outputPage) = try firstPage(of: output)
        let size = withExtendedLifetime(outputDocument) { outputPage.getBoxRect(.cropBox).size }
        return FillResult(output: output, pageSize: size, report: verification.report, unusedFields: source.unusedFields)
    }

    /// The first page of `url` and its document. A `CGPDFPage` does not keep
    /// its document alive, so the caller holds the document while it uses the page.
    private static func firstPage(of url: URL) throws -> (CGPDFDocument, CGPDFPage) {
        guard let document = CGPDFDocument(url as CFURL) else { throw PDFVisualDiffError.unreadablePDF(url.path) }
        guard let page = document.page(at: 1) else {
            throw PDFVisualDiffError.pageOutOfRange(index: 0, pageCount: document.numberOfPages)
        }
        return (document, page)
    }

    private static func refuseArtifactCollisions(_ directory: URL?, _ protected: [(URL, String)]) throws {
        guard let directory, let hit = DiffArtifacts.collision(in: directory, with: protected) else { return }
        throw FormFillError.diffArtifactCollides(path: hit.artifact.path, role: hit.role)
    }

    /// The blank form named by `\newcommand{\BlankForm}{…}` or `\def\BlankForm{…}`
    /// in `tex`. A relative path is resolved next to the real .tex file, as in fill.
    /// Definitions with different values are refused, since which one TeX
    /// would use depends on the code around them.
    public static func blankForm(for tex: URL) throws -> URL {
        try blankForm(for: tex, source: OverlaySource(contentsOf: tex))
    }

    private static func blankForm(for tex: URL, source: OverlaySource) throws -> URL {
        let values = source.blankForms
        guard let value = values.first else { throw FormFillError.blankFormMacroMissing(tex.path) }
        guard values.count == 1 else { throw FormFillError.ambiguousBlankForm(path: tex.path, values: values) }
        let expanded = (value as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("/")
            ? URL(fileURLWithPath: expanded)
            : tex.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent(expanded)
        let resolved = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: resolved.path) else {
            throw FormFillError.blankFormNotFound(resolved.path)
        }
        return resolved
    }
}
