import CoreGraphics
import CoreText
import Foundation

/// What a reader shows for the value of a text field, dropdown or list.
///
/// Core Graphics draws it as a one-page PDF, which brings the fonts it needs,
/// Chinese ones included, embedded as subsets; that page's content becomes
/// the field's appearance stream. The font, size, colour and alignment are
/// the ones the form sets.
final class FieldAppearance {
    /// Whether part of the text lies outside the field.
    private(set) var isClipped = false
    /// For a list, the row it is scrolled to.
    private(set) var firstVisibleRow: Int?

    private let document: CGPDFDocument
    private let page: CGPDFPage
    private let size: CGSize
    private let matrix: String

    /// The size of the characters when the form leaves it to the reader and
    /// the field has several lines.
    private static let automaticSize: CGFloat = 12
    private static let minimumSize: CGFloat = 4
    /// The colour readers put behind a list's selected rows.
    private static let selection: [CGFloat] = [0.6, 0.75, 0.85]

    init(_ value: [String], node: FormFieldNode, widget: FormFieldNode.Widget, tree: FormFieldTree) throws {
        let look = widget.dictionary.dictionary("MK")
        let turned = ((look?.integer("R") ?? 0) % 360 + 360) % 360
        let frame = widget.frame.size
        size = turned == 90 || turned == 270 ? CGSize(width: frame.height, height: frame.width) : frame
        let (w, h) = try (PDFObjectWriter.number(frame.width), PDFObjectWriter.number(frame.height))
        switch turned {
        case 90: matrix = "[0 1 -1 0 \(w) 0]"
        case 180: matrix = "[-1 0 0 -1 \(w) \(h)]"
        case 270: matrix = "[0 -1 1 0 0 \(h)]"
        default: matrix = "[1 0 0 1 0 0]"
        }

        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: CGSize(width: max(size.width, 1), height: max(size.height, 1)))
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw FormFieldError.readBack(what: node.field.name)
        }
        context.beginPDFPage(nil)
        let width = Self.drawBox(look, widget.dictionary, CGRect(origin: .zero, size: size), in: context)
        let text = TextStyle(node.inherited.refined(by: widget.dictionary), form: tree.acroForm)
        let inner = CGRect(origin: .zero, size: size).insetBy(dx: width, dy: width)
        context.clip(to: inner)
        let missing: Set<String>
        switch node.field.kind {
        case .list:
            (missing, firstVisibleRow, isClipped) = Self.drawList(node.field.options, value, text, inner, in: context)
        default:
            let shown = node.field.options.first { $0.value == value.first }?.label ?? value.first ?? ""
            if node.field.isMultiline {
                (missing, isClipped) = Self.drawParagraph(shown, text, inner.insetBy(dx: 2, dy: 2), in: context)
            } else if node.inherited.has(flag: 25), let cells = node.field.maximumLength, cells > 0 {
                (missing, isClipped) = Self.drawComb(shown, cells, text, inner, in: context)
            } else {
                (missing, isClipped) = Self.drawLine(shown, text, inner.insetBy(dx: 2, dy: 0), in: context)
            }
        }
        context.endPDFPage()
        context.closePDF()
        guard missing.isEmpty else {
            throw FormFieldError.missingCharacters(field: node.field.name, characters: missing.sorted())
        }
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider),
              let page = document.page(at: 1) else {
            throw FormFieldError.readBack(what: node.field.name)
        }
        self.document = document
        self.page = page
    }

    /// Adds the appearance to `writer` as a form XObject. The object must
    /// outlive the writer, which reads the fonts later.
    func write(to writer: inout PDFObjectWriter) throws -> Int {
        // Readers replace what is between these marks when the field is edited.
        var content = Data("/Tx BMC\nq\n".utf8)
        for stream in try FormStamper.contentStreams(of: page) {
            var format = CGPDFDataFormat.raw
            guard let data = CGPDFStreamCopyData(stream, &format), format == .raw else { throw StampRefusal.undecodableStream }
            content.append(data as Data)
            content.append(Data("\n".utf8))
        }
        content.append(Data("Q\nEMC\n".utf8))
        var entries: [(String, Data)] = [
            ("Type", Data("/XObject".utf8)), ("Subtype", Data("/Form".utf8)),
            ("BBox", try FormStamper.rectangle(CGRect(origin: .zero, size: size))), ("Matrix", Data(matrix.utf8)),
            ("Filter", Data("/FlateDecode".utf8)),
        ]
        if let resources = ContentExtent.inheritedResources(of: page) {
            entries.append(("Resources", PDFObjectWriter.reference(try writer.dictionary(resources))))
        }
        return try writer.stream(entries: entries, data: PDFObjectWriter.deflate(content))
    }

    // MARK: The box

    /// Draws the field's background and border, and returns the border's width.
    private static func drawBox(_ look: CGPDFDictionaryRef?, _ widget: CGPDFDictionaryRef, _ rect: CGRect,
                                in context: CGContext) -> CGFloat {
        if let fill = color(look?.array("BG")?.numbers) {
            context.setFillColor(fill)
            context.fill(rect)
        }
        let border = widget.dictionary("BS")
        let width = max(0, border?.number("W") ?? 1)
        guard let stroke = color(look?.array("BC")?.numbers), width > 0 else { return 1 }
        context.saveGState()
        context.setStrokeColor(stroke)
        context.setLineWidth(width)
        let style = border?.name("S").map { String(decoding: $0, as: UTF8.self) }
        if style == "U" {
            context.strokeLineSegments(between: [CGPoint(x: rect.minX, y: rect.minY + width / 2),
                                                 CGPoint(x: rect.maxX, y: rect.minY + width / 2)])
        } else {
            if style == "D" { context.setLineDash(phase: 0, lengths: border?.array("D")?.numbers.filter { $0 > 0 } ?? [3]) }
            context.stroke(rect.insetBy(dx: width / 2, dy: width / 2))
        }
        context.restoreGState()
        return width
    }

    /// Grey, RGB or CMYK by the number of components; nil for none.
    fileprivate static func color(_ components: [CGFloat]?) -> CGColor? {
        guard let components else { return nil }
        let space: CGColorSpace
        switch components.count {
        case 1: space = CGColorSpaceCreateDeviceGray()
        case 3: space = CGColorSpaceCreateDeviceRGB()
        case 4: space = CGColorSpaceCreateDeviceCMYK()
        default: return nil
        }
        return CGColor(colorSpace: space, components: components + [1])
    }

    // MARK: The text

    private static func drawLine(_ text: String, _ style: TextStyle, _ rect: CGRect, in context: CGContext)
        -> (missing: Set<String>, clipped: Bool) {
        var size = style.size
        if size == 0 {
            // As high as the field allows, then narrower until the text fits.
            let unit = Line(text, style, size: 100)
            size = unit.height > 0 ? 100 * rect.height / unit.height : automaticSize
            if unit.width > 0 { size = min(size, 100 * rect.width / unit.width) }
            size = max(minimumSize, size)
        }
        let line = Line(text, style, size: size)
        line.draw(at: CGPoint(x: style.start(of: line.width, in: rect), y: line.centredBaseline(in: rect)), in: context)
        return (line.missing, line.width > rect.width + 0.5)
    }

    /// One character in the middle of each of `cells` equal cells.
    private static func drawComb(_ text: String, _ cells: Int, _ style: TextStyle, _ rect: CGRect, in context: CGContext)
        -> (missing: Set<String>, clipped: Bool) {
        let cell = rect.width / CGFloat(cells)
        let size = style.size > 0 ? style.size : max(minimumSize, min(automaticSize, rect.height * 0.7))
        var missing: Set<String> = [], clipped = false
        for (index, character) in text.enumerated() {
            let line = Line(String(character), style, size: size)
            let left = rect.minX + cell * CGFloat(index)
            line.draw(at: CGPoint(x: left + (cell - line.width) / 2, y: line.centredBaseline(in: rect)), in: context)
            missing.formUnion(line.missing)
            clipped = clipped || line.width > cell + 0.5
        }
        return (missing, clipped)
    }

    private static func drawParagraph(_ text: String, _ style: TextStyle, _ rect: CGRect, in context: CGContext)
        -> (missing: Set<String>, clipped: Bool) {
        let missing = Line(text, style, size: automaticSize).missing
        var size = style.size > 0 ? style.size : automaticSize
        var setter = CTFramesetterCreateWithAttributedString(style.string(text, size: size))
        func fits() -> Bool {
            CTFramesetterSuggestFrameSizeWithConstraints(
                setter, CFRange(), nil, CGSize(width: rect.width, height: .greatestFiniteMagnitude), nil).height <= rect.height
        }
        while style.size == 0, size > minimumSize, !fits() {
            size -= 0.5
            setter = CTFramesetterCreateWithAttributedString(style.string(text, size: size))
        }
        // Tall enough for every line; what does not fit is clipped at the bottom.
        let height = max(rect.height, 100_000)
        let path = CGPath(rect: CGRect(x: rect.minX, y: rect.maxY - height, width: rect.width, height: height), transform: nil)
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), path, nil), context)
        return (missing, !fits())
    }

    private static func drawList(_ options: [FormField.Option], _ value: [String], _ style: TextStyle, _ rect: CGRect,
                                 in context: CGContext) -> (missing: Set<String>, first: Int?, clipped: Bool) {
        let size = style.size > 0 ? style.size : automaticSize
        let lines = options.map { Line($0.label, style, size: size) }
        let row = lines.map(\.height).max() ?? size
        let rows = max(1, Int(rect.height / row))
        let chosen = options.firstIndex { value.contains($0.value) } ?? 0
        let first = max(0, min(chosen, options.count - rows))
        var missing: Set<String> = []
        for (offset, index) in (first..<min(options.count, first + rows + 1)).enumerated() {
            let bottom = rect.maxY - row * CGFloat(offset + 1)
            let place = CGRect(x: rect.minX, y: bottom, width: rect.width, height: row)
            if value.contains(options[index].value), let highlight = color(selection) {
                context.setFillColor(highlight)
                context.fill(place)
            }
            let line = lines[index]
            line.draw(at: CGPoint(x: style.start(of: line.width, in: place.insetBy(dx: 2, dy: 0)),
                                  y: line.centredBaseline(in: place)), in: context)
            missing.formUnion(line.missing)
        }
        // Only the chosen rows matter: a list is made to be scrolled.
        let hidden = options.indices.contains { value.contains(options[$0].value) && !(first..<first + rows).contains($0) }
        return (missing, first, hidden)
    }

    /// One laid-out line.
    private struct Line {
        private let line: CTLine
        let width: CGFloat
        private let ascent: CGFloat
        private let descent: CGFloat
        /// Characters that no installed font has.
        let missing: Set<String>

        init(_ text: String, _ style: TextStyle, size: CGFloat) {
            let string = style.string(text, size: size)
            line = CTLineCreateWithAttributedString(string)
            // The font's own metrics, so an empty or fallback line sits like any other.
            var ascent: CGFloat = 0, descent: CGFloat = 0
            width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
            self.ascent = ascent
            self.descent = descent
            var missing: Set<String> = []
            let characters = text as NSString
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: count), indices = [CFIndex](repeating: 0, count: count)
                CTRunGetGlyphs(run, CFRange(), &glyphs)
                CTRunGetStringIndices(run, CFRange(), &indices)
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let font = attributes[kCTFontAttributeName].map { CTFontCopyPostScriptName($0 as! CTFont) as String } ?? ""
                for (glyph, index) in zip(glyphs, indices) where glyph == 0 || font.hasSuffix("LastResort") {
                    let character = characters.substring(with: characters.rangeOfComposedCharacterSequence(at: index))
                    if !character.allSatisfy(\.isWhitespace) { missing.insert(character) }
                }
            }
            self.missing = missing
        }

        var height: CGFloat { ascent + descent }

        func centredBaseline(in rect: CGRect) -> CGFloat { rect.midY - (ascent - descent) / 2 }

        func draw(at point: CGPoint, in context: CGContext) {
            context.textPosition = point
            CTLineDraw(line, context)
        }
    }
}

/// The font, size, colour and alignment a form sets for a field's text.
struct TextStyle {
    /// 0 when the reader chooses.
    private(set) var size: CGFloat = 0
    private(set) var fontName = "Helvetica"
    private(set) var color = CGColor(colorSpace: CGColorSpaceCreateDeviceGray(), components: [0, 1])!
    private let alignment: Int

    init(_ inherited: FormFieldNode.Inherited, form: CGPDFDictionaryRef) {
        alignment = inherited.alignment
        let tokens = (inherited.defaultAppearance ?? "").replacingOccurrences(of: "/", with: " /")
            .split(whereSeparator: \.isWhitespace).map(String.init)
        func operands(before index: Int, _ count: Int) -> [CGFloat]? {
            guard index >= count else { return nil }
            let numbers = tokens[(index - count)..<index].compactMap { Double($0) }.map { CGFloat($0) }
            return numbers.count == count ? numbers : nil
        }
        for (index, token) in tokens.enumerated() {
            switch token {
            case "Tf":
                if let value = operands(before: index, 1)?.first { size = abs(value) }
                if index >= 2, tokens[index - 2].hasPrefix("/"), let name = Self.installedFont(String(tokens[index - 2].dropFirst()), form) {
                    fontName = name
                }
            case "g", "rg", "k":
                let count = ["g": 1, "rg": 3, "k": 4][token]!
                if let set = FieldAppearance.color(operands(before: index, count)) { color = set }
            default: break
            }
        }
    }

    /// The PostScript name of the form's font `resource`, when this Mac has it.
    private static func installedFont(_ resource: String, _ form: CGPDFDictionaryRef) -> String? {
        guard let bytes = form.dictionary("DR")?.dictionary("Font")?.dictionary(resource)?.name("BaseFont") else { return nil }
        var name = String(decoding: bytes, as: UTF8.self)
        // "ABCDEF+Name" is a subset of Name.
        if let plus = name.firstIndex(of: "+") { name = String(name[name.index(after: plus)...]) }
        let font = CTFontCreateWithName(name as CFString, 12, nil)
        return CTFontCopyPostScriptName(font) as String == name ? name : nil
    }

    func string(_ text: String, size: CGFloat) -> CFAttributedString {
        var alignment: CTTextAlignment = [1: .center, 2: .right][self.alignment] ?? .left
        let paragraph = withUnsafePointer(to: &alignment) { pointer in
            [CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: pointer)]
                .withUnsafeBufferPointer { CTParagraphStyleCreate($0.baseAddress, $0.count) }
        }
        return CFAttributedStringCreate(nil, text as CFString, [
            kCTFontAttributeName: CTFontCreateWithName(fontName as CFString, size, nil),
            kCTForegroundColorAttributeName: color,
            kCTParagraphStyleAttributeName: paragraph,
        ] as CFDictionary)
    }

    /// Where a line `width` wide starts in `rect`; one too wide starts at the left.
    func start(of width: CGFloat, in rect: CGRect) -> CGFloat {
        guard width < rect.width else { return rect.minX }
        switch alignment {
        case 1: return rect.minX + (rect.width - width) / 2
        case 2: return rect.maxX - width
        default: return rect.minX
        }
    }
}
