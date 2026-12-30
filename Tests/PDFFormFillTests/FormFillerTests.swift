import CoreGraphics
import Foundation
import PDFFormFill
import PDFVisualDiff
import Testing

struct FormFillerTests {

    /// Writes the spec's near-A4 form as blank.pdf and an overlay .tex next to it.
    static func project(typed: String, blankFormLine: String = "\\newcommand{\\BlankForm}{blank.pdf}") throws -> URL {
        let dir = try OverlayCompilerTests.workspace()
        try SyntheticPDF.write([SyntheticPDF.Page(size: SyntheticPDF.nearA4, items: FormStamperTests.formItems)],
                               to: dir.appendingPathComponent("blank.pdf"))
        return try OverlayCompilerTests.write("""
        \\documentclass{article}
        \\usepackage[a4paper,margin=0pt]{geometry}
        \\usepackage{tikz}
        \\usetikzlibrary{calc}
        \\pagestyle{empty}
        \(blankFormLine)
        \\newcommand{\\at}[3]{\\node[anchor=base west,inner sep=0pt,font=\\fontsize{#3}{#3}\\selectfont] at ($(current page.north west)+(#1 bp,-#2 bp)$)}
        \\begin{document}
        \\null
        \\begin{tikzpicture}[remember picture,overlay]
        \(typed)
        \\end{tikzpicture}
        \\end{document}
        """, in: dir, name: "filled.tex")
    }

    @Test("a clean fill passes every check and is exact A4", .enabled(if: xelatexAvailable, "xelatex not found"))
    func cleanFill() throws {
        let tex = try Self.project(typed: "\\at{123}{310}{12}{42};")
        let output = tex.deletingPathExtension().appendingPathExtension("pdf")
        let result = try FormFiller.fill(tex: tex, output: output)
        #expect(result.passed)
        #expect(result.output == output)
        #expect(FileManager.default.fileExists(atPath: output.path))
        #expect(abs(result.pageSize.width - PageGeometry.a4.width) < 0.01)
        for check in OverlayCheck.allCases {
            #expect(result.report.result(for: check).count == 0, "\(check)")
        }
    }

    @Test("text placed over a printed label fails the fill and is located", .enabled(if: xelatexAvailable, "xelatex not found"))
    func collision() throws {
        // Same baseline as 甲 (150, 300), starting 2 bp to its left.
        let tex = try Self.project(typed: "\\at{148}{300}{12}{42};")
        let output = tex.deletingPathExtension().appendingPathExtension("pdf")
        let result = try FormFiller.fill(tex: tex, output: output)
        #expect(!result.passed)
        #expect(FileManager.default.fileExists(atPath: output.path))
        let overlap = result.report.result(for: .overlayInkOnOriginalInk)
        #expect(overlap.count > 0)
        let band = try #require(overlap.bands.first)
        #expect(band.left >= 148 && band.right <= 163)
        #expect(band.top >= 286 && band.bottom <= 303)
    }

    @Test("diff artifacts are written when a directory is given", .enabled(if: xelatexAvailable, "xelatex not found"))
    func artifacts() throws {
        let tex = try Self.project(typed: "\\at{123}{310}{12}{42};")
        let diffDirectory = tex.deletingLastPathComponent().appendingPathComponent("diff")
        _ = try FormFiller.fill(tex: tex, output: tex.deletingPathExtension().appendingPathExtension("pdf"),
                                diffDirectory: diffDirectory)
        for name in ["diff_signed.png", "diff_abs.png", "diff.bin", "report.json"] {
            #expect(FileManager.default.fileExists(atPath: diffDirectory.appendingPathComponent(name).path), "\(name)")
        }
    }

    @Test("\\def\\BlankForm is read as well as \\newcommand")
    func defMacro() throws {
        let tex = try Self.project(typed: "", blankFormLine: "\\def\\BlankForm{blank.pdf}")
        #expect(try FormFiller.blankForm(for: tex).lastPathComponent == "blank.pdf")
    }

    @Test("blankForm follows the .tex symlink even when another blank.pdf exists next to the link")
    func blankFormThroughSymlink() throws {
        let tex = try Self.project(typed: "")
        let other = try OverlayCompilerTests.workspace()
        let link = other.appendingPathComponent("link.tex")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tex)
        let original = tex.deletingLastPathComponent().appendingPathComponent("blank.pdf")
        try FileManager.default.copyItem(at: original, to: other.appendingPathComponent("blank.pdf"))
        let selected = try FormFiller.blankForm(for: link)
        #expect(selected.resolvingSymlinksInPath() == original.resolvingSymlinksInPath())
    }

    @Test("a .tex without \\BlankForm is reported")
    func missingMacro() throws {
        let tex = try Self.project(typed: "", blankFormLine: "")
        #expect(throws: FormFillError.blankFormMacroMissing(tex.path)) {
            try FormFiller.blankForm(for: tex)
        }
    }

    @Test("two \\BlankForm definitions with different values are refused", arguments: [
        "\\newcommand{\\BlankForm}{b.pdf}", "\\renewcommand{\\BlankForm}{b.pdf}", "\\providecommand*\\BlankForm{b.pdf}",
        #"\renewcommand{\BlankForm}[0]{b.pdf}"#, #"\renewcommand*\BlankForm [0] {b.pdf}"#,
        "\\def\\BlankForm{b.pdf}", "\\iffalse \\newcommand{\\BlankForm}{b.pdf} \\fi",
    ])
    func ambiguousBlankForm(second: String) throws {
        let tex = try Self.project(typed: "", blankFormLine: "\\newcommand{\\BlankForm}{blank.pdf}\n\(second)")
        #expect(throws: FormFillError.ambiguousBlankForm(path: tex.path, values: ["blank.pdf", "b.pdf"])) {
            try FormFiller.blankForm(for: tex)
        }
    }

    @Test("a second \\BlankForm in a comment or with the same value changes nothing", arguments: [
        "% \\newcommand{\\BlankForm}{b.pdf}", "x\\% % \\newcommand{\\BlankForm}{b.pdf}", "\\renewcommand{\\BlankForm}{ blank.pdf }",
    ])
    func harmlessSecondBlankForm(second: String) throws {
        let tex = try Self.project(typed: "", blankFormLine: "\\newcommand{\\BlankForm}{blank.pdf}\n\(second)")
        #expect(try FormFiller.blankForm(for: tex).lastPathComponent == "blank.pdf")
    }

    @Test("a \\BlankForm in a file with Windows line endings is read")
    func windowsLineEndings() throws {
        let tex = try Self.project(typed: "")
        let source = "% a comment\r\n" + (try String(contentsOf: tex, encoding: .utf8)).replacingOccurrences(of: "\n", with: "\r\n")
        try source.write(to: tex, atomically: true, encoding: .utf8)
        #expect(try FormFiller.blankForm(for: tex).lastPathComponent == "blank.pdf")
    }

    @Test("a filled field whose placement line is still a comment is reported", .enabled(if: xelatexAvailable, "xelatex not found"))
    func unusedField() throws {
        let fields = "\\newcommand{\\BlankForm}{blank.pdf}\n\\newcommand{\\FieldA}{42}\n\\newcommand{\\FieldB}{}"
        func fill(_ placement: String) throws -> FillResult {
            let tex = try Self.project(typed: placement, blankFormLine: fields)
            return try FormFiller.fill(tex: tex, output: tex.deletingPathExtension().appendingPathExtension("pdf"))
        }
        let commented = try fill("% \\at{123}{310}{12}{\\FieldA};\n% \\at{123}{330}{12}{\\FieldB};")
        #expect(commented.passed)
        #expect(commented.unusedFields == ["FieldA"])
        #expect(try fill("\\at{123}{310}{12}{\\FieldA};").unusedFields == [])
    }

    @Test("a \\BlankForm that does not exist is reported with the resolved path")
    func missingForm() throws {
        let tex = try Self.project(typed: "", blankFormLine: "\\newcommand{\\BlankForm}{nowhere/blank.pdf}")
        let expected = tex.deletingLastPathComponent().appendingPathComponent("nowhere/blank.pdf").standardizedFileURL.path
        #expect(throws: FormFillError.blankFormNotFound(expected)) {
            try FormFiller.blankForm(for: tex)
        }
    }
}
