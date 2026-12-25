import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import PDFFormFill

@Suite("fields of a PDF form")
struct FormFieldsTests {
    /// A form with one field of every kind. Object 4 is the page content, and
    /// `name` sits in the group `person`, which carries its type and font.
    static func form(catalog: String = "", form: String = "", name: String = "", extra: [String] = []) throws -> URL {
        let mark = Round6FixTests.stream("/Type /XObject /Subtype /Form /BBox [0 0 20 20]", "4 4 12 12 re f")
        let empty = Round6FixTests.stream("/Type /XObject /Subtype /Form /BBox [0 0 20 20]", "")
        return try Round6FixTests.rawPDF([
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [6 0 R 8 0 R 9 0 R 12 0 R 13 0 R 14 0 R 15 0 R 16 0 R 17 0 R] "
                + "/DA (/Helv 0 Tf 0 g) /DR << /Font << /Helv 5 0 R >> >> \(form) >> \(catalog) >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 400] /Contents 4 0 R /Resources << /Font << /Helv 5 0 R >> >> "
                + "/Annots [7 0 R 8 0 R 10 0 R 11 0 R 12 0 R 13 0 R 14 0 R 15 0 R 16 0 R 17 0 R] >>",
            Round6FixTests.stream("", "BT /Helv 12 Tf 20 380 Td (Printed text) Tj ET 20 20 360 1 re f"),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /T (person) /FT /Tx /DA (/Helv 11 Tf 0 0 1 rg) /Kids [7 0 R] >>",
            "<< /T (name) /Parent 6 0 R /Type /Annot /Subtype /Widget /Rect [100 340 300 360] /P 3 0 R /V (old) /MaxLen 12 \(name) >>",
            "<< /T (notes) /FT /Tx /Ff 4096 /Type /Annot /Subtype /Widget /Rect [100 280 300 330] /Q 1 >>",
            "<< /T (size) /FT /Btn /Ff 49152 /V /Off /Kids [10 0 R 11 0 R] /Opt [(Small) (Large)] >>",
            "<< /Parent 9 0 R /Type /Annot /Subtype /Widget /Rect [100 250 120 270] /AS /Off /AP << /N << /0 18 0 R /Off 19 0 R >> >> >>",
            "<< /Parent 9 0 R /Type /Annot /Subtype /Widget /Rect [140 250 160 270] /AS /Off /AP << /N << /1 18 0 R /Off 19 0 R >> >> >>",
            "<< /T (agree) /FT /Btn /Type /Annot /Subtype /Widget /Rect [100 220 120 240] /AS /Off /AP << /N << /Yes 18 0 R /Off 19 0 R >> >> >>",
            "<< /T (city) /FT /Ch /Ff 131072 /Type /Annot /Subtype /Widget /Rect [100 190 200 210] /Opt [[(tp) (Taipei)] [(kh) (Kaohsiung)]] >>",
            "<< /T (days) /FT /Ch /Ff 2097152 /Type /Annot /Subtype /Widget /Rect [100 120 200 180] /Opt [(Mon) (Tue) (Wed)] /I [0] /V (Mon) >>",
            "<< /T (serial) /FT /Tx /Ff 1 /V (A-1) /Type /Annot /Subtype /Widget /Rect [220 190 300 210] >>",
            "<< /T (send) /FT /Btn /Ff 65536 /Type /Annot /Subtype /Widget /Rect [220 150 300 170] >>",
            "<< /T (signature) /FT /Sig /Type /Annot /Subtype /Widget /Rect [220 100 300 140] >>",
            mark, empty,
        ] + extra)
    }

    static func output() -> URL { TestFiles.directory.appendingPathComponent("fields-\(UUID().uuidString).pdf") }

    static func field(_ name: String, in url: URL) throws -> FormField {
        try #require(try FormFields.list(in: url).first { $0.name == name })
    }

    /// Page 1 drawn with its annotations, one byte per bp², top row first.
    static func render(_ url: URL) throws -> [UInt8] {
        let page = try #require(PDFDocument(url: url)?.page(at: 0))
        var pixels = [UInt8](repeating: 255, count: 400 * 400)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: 400, height: 400, bitsPerComponent: 8, bytesPerRow: 400,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            page.draw(with: .mediaBox, to: context)
        }
        return pixels
    }

    /// The number of dark pixels of page 1, drawn with its annotations, in `rect`.
    static func ink(_ url: URL, in rect: CGRect) throws -> Int {
        let pixels = try render(url)
        var count = 0
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) where pixels[(399 - y) * 400 + x] < 200 { count += 1 }
        }
        return count
    }

    /// The appearance streams in `url`, drawn where their widgets are, as a page
    /// of its own. PDFKit does not show them: it draws the text of a field
    /// itself, leaving out a widget's turn and picking its own automatic size.
    static func appearances(_ url: URL) throws -> URL {
        let tree = try FormFieldTree(url: url)
        var writer = PDFObjectWriter()
        let catalog = writer.reserve(), pages = writer.reserve(), page = writer.reserve()
        var content = "", forms: [(String, Data)] = []
        for widget in tree.nodes.flatMap(\.widgets) {
            guard let normal = widget.dictionary.dictionary("AP")?.object("N"), CGPDFObjectGetType(normal) == .stream else { continue }
            content += "q 1 0 0 1 \(widget.frame.minX) \(widget.frame.minY) cm /A\(forms.count) Do Q\n"
            forms.append(("A\(forms.count)", try writer.value(normal)))
        }
        let contents = try writer.stream(entries: [], data: Data(content.utf8))
        try writer.set(page, PDFObjectWriter.dictionaryBody([
            ("Type", Data("/Page".utf8)), ("Parent", PDFObjectWriter.reference(pages)),
            ("MediaBox", Data("[0 0 400 400]".utf8)), ("Contents", PDFObjectWriter.reference(contents)),
            ("Resources", PDFObjectWriter.dictionaryBody([("XObject", PDFObjectWriter.dictionaryBody(forms))])),
        ]))
        try writer.set(pages, Data("<< /Type /Pages /Kids [\(page) 0 R] /Count 1 >>".utf8))
        try writer.set(catalog, Data("<< /Type /Catalog /Pages \(pages) 0 R >>".utf8))
        let drawn = output()
        try withExtendedLifetime(tree) { try writer.data(root: catalog) }.write(to: drawn)
        return drawn
    }

    @Test("lists every field with its full name, kind, value, options and place")
    func lists() throws {
        let fields = try FormFields.list(in: Self.form())
        #expect(fields.map(\.name) == ["person.name", "notes", "size", "agree", "city", "days", "serial", "send", "signature"])
        #expect(fields.map(\.kind) == [.text, .text, .radio, .checkbox, .dropdown, .list, .text, .button, .signature])
        #expect(fields[0].value == ["old"])
        #expect(fields[0].maximumLength == 12)
        #expect(fields[0].places == [FormField.Place(page: 1, left: 100, top: 40, right: 300, bottom: 60)])
        #expect(fields[1].isMultiline)
        #expect(fields[2].value.isEmpty)
        #expect(fields[2].places.count == 2)
        #expect(fields[2].options == [FormField.Option(value: "0", label: "Small"), FormField.Option(value: "1", label: "Large")])
        #expect(fields[3].options.map(\.value) == ["Yes"])
        #expect(fields[4].options.map(\.label) == ["Taipei", "Kaohsiung"])
        #expect(fields[5].value == ["Mon"])
        #expect(fields[6].isReadOnly)
    }

    @Test("fills every kind of field, as another reader sees it")
    func fills() throws {
        let form = try Self.form(), output = Self.output()
        let result = try FormFields.fill([
            "person.name": ["王小明 (A)"], "notes": ["第一行\r\nsecond line"], "size": ["Large"], "agree": ["Yes"],
            "city": ["Taipei"], "days": ["Tue", "Wed"],
        ], in: form, output: output)
        #expect(result.clippedFields.isEmpty)
        #expect(try Self.field("person.name", in: output).value == ["王小明 (A)"])
        #expect(try Self.field("notes", in: output).value == ["第一行\nsecond line"])
        #expect(try Self.field("size", in: output).value == ["1"])
        #expect(try Self.field("city", in: output).value == ["tp"])
        #expect(try Self.field("days", in: output).value == ["Tue", "Wed"])
        #expect(try Self.field("serial", in: output).value == ["A-1"])

        let page = try #require(PDFDocument(url: output)?.page(at: 0))
        #expect(page.annotations.count == 10)
        #expect(page.annotations.first { $0.fieldName?.hasSuffix("name") == true }?.widgetStringValue == "王小明 (A)")
        #expect(page.string?.contains("Printed text") == true)
        // The text of each field is drawn, and so are the ticks, in the right place.
        #expect(try Self.ink(form, in: CGRect(x: 100, y: 280, width: 200, height: 50)) == 0)
        for rect in [CGRect(x: 100, y: 340, width: 200, height: 20), CGRect(x: 100, y: 280, width: 200, height: 50),
                     CGRect(x: 140, y: 250, width: 20, height: 20), CGRect(x: 100, y: 220, width: 20, height: 20),
                     CGRect(x: 100, y: 190, width: 100, height: 20), CGRect(x: 100, y: 120, width: 100, height: 60)] {
            #expect(try Self.ink(output, in: rect) > 20, "\(rect)")
        }
        let drawn = try Self.appearances(output)
        for rect in [CGRect(x: 100, y: 340, width: 200, height: 20), CGRect(x: 100, y: 280, width: 200, height: 50),
                     CGRect(x: 100, y: 190, width: 100, height: 20), CGRect(x: 100, y: 120, width: 100, height: 60)] {
            #expect(try Self.ink(drawn, in: rect) > 20, "\(rect)")
        }
        #expect(try Self.ink(output, in: CGRect(x: 100, y: 250, width: 20, height: 20)) == 0)
    }

    @Test("a filled form can be filled again, unticked and cleared")
    func refills() throws {
        let first = Self.output(), second = Self.output()
        try FormFields.fill(["size": ["0"], "agree": ["Yes"], "days": ["Tue"], "person.name": ["x"]], in: Self.form(), output: first)
        try FormFields.fill(["size": ["Off"], "agree": ["Off"], "days": [], "person.name": [""]], in: first, output: second)
        for name in ["size", "agree", "days"] { #expect(try Self.field(name, in: second).value.isEmpty) }
        #expect(try Self.field("person.name", in: second).value == [""])
        #expect(try Self.ink(second, in: CGRect(x: 100, y: 220, width: 60, height: 50)) == 0)
        #expect(try Self.ink(second, in: CGRect(x: 100, y: 340, width: 200, height: 20)) == 0)
    }

    @Test("everything else of the document is kept")
    func keepsTheRest() throws {
        let form = try Self.form(
            catalog: "/Outlines 20 0 R /Lang (zh-TW)",
            extra: ["<< /Type /Outlines /First 21 0 R /Last 21 0 R /Count 1 >>",
                    // The last destination leads to a page that is not there.
                    "<< /Title (Part one) /Parent 20 0 R /Dest [3 0 R /Fit] /Gone [99 0 R /Fit] >>"])
        let output = Self.output()
        try FormFields.fill(["agree": ["Yes"]], in: form, output: output)
        let filled = try #require(PDFDocument(url: output))
        #expect(filled.outlineRoot?.child(at: 0)?.label == "Part one")
        #expect(filled.outlineRoot?.child(at: 0)?.destination?.page === filled.page(at: 0))
        let before = try FormFields.list(in: form), after = try FormFields.list(in: output)
        #expect(before.filter { $0.name != "agree" } == after.filter { $0.name != "agree" })
    }

    @Test("text wider than its box is stored in full and reported")
    func clipped() throws {
        let form = try Self.form(name: "/DA (/Helv 40 Tf 0 g)"), output = Self.output()
        let result = try FormFields.fill(["person.name": ["WWWWWWWWWWWW"]], in: form, output: output)
        #expect(result.clippedFields == ["person.name"])
        #expect(try Self.field("person.name", in: output).value == ["WWWWWWWWWWWW"])
    }

    @Test("a widget's own font, colour and alignment go before the field's")
    func widgetStyle() throws {
        // The two boxes are 60 high; at 9 points the letters fill a fraction of that.
        func form(_ field: String, _ widget: String) throws -> URL {
            try Round6FixTests.rawPDF([
                "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R] /DA (/Helv 0 Tf 0 g) >> >>",
                "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 400] /Annots [5 0 R 6 0 R] >>",
                "<< /T (a) /FT /Tx /Kids [5 0 R 6 0 R] \(field) >>",
                "<< /Parent 4 0 R /Type /Annot /Subtype /Widget /Rect [100 300 300 360] \(widget) >>",
                "<< /Parent 4 0 R /Type /Annot /Subtype /Widget /Rect [100 200 300 260] >>",
            ])
        }
        let output = Self.output()
        try FormFields.fill(["a": ["HHH"]], in: form("", "/DA (/Helv 9 Tf 0 g) /Q 2"), output: output)
        let drawn = try Self.appearances(output)
        let own = CGRect(x: 100, y: 300, width: 200, height: 60), other = CGRect(x: 100, y: 200, width: 200, height: 60)
        let small = try Self.ink(drawn, in: own), large = try Self.ink(drawn, in: other)
        #expect(small * 4 < large, "\(small), \(large)")
        #expect(try Self.ink(drawn, in: CGRect(x: 100, y: 300, width: 150, height: 60)) == 0)
        #expect(try Self.ink(drawn, in: own) > 20)
    }

    @Test("a value that means two options is refused")
    func ambiguousOptions() throws {
        // The states are named 0 and 1, and the labels are 1 and 2.
        let url = try Self.form()
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            .replacingOccurrences(of: "[(Small) (Large)]", with: "[(1) (2)]        ")
            .replacingOccurrences(of: "[[(tp) (Taipei)] [(kh) (Kaohsiung)]]", with: "[[(x) (Taipei)] [(x) (Kaohsiung)]]  ")
        try Data(text.utf8).write(to: url)
        let output = Self.output()
        let size = try Self.field("size", in: url).options, city = try Self.field("city", in: url).options
        #expect(throws: FormFieldError.ambiguousOption(field: "size", value: "1", options: size)) {
            try FormFields.fill(["size": ["1"]], in: url, output: output)
        }
        #expect(throws: FormFieldError.ambiguousOption(field: "city", value: "Kaohsiung", options: city)) {
            try FormFields.fill(["city": ["Kaohsiung"]], in: url, output: output)
        }
        try FormFields.fill(["size": ["2"]], in: url, output: output)
        #expect(try Self.field("size", in: output).value == ["1"])
    }

    @Test("fields without room or with a password are handled without drawing or showing them")
    func hiddenFields() throws {
        let form = try Self.form(name: "/Ff 8192"), output = Self.output()
        #expect(try Self.field("person.name", in: form).value.isEmpty)
        #expect(throws: FormFieldError.unsupported(field: "person.name")) {
            try FormFields.fill(["person.name": ["x"]], in: form, output: output)
        }
        let hidden = try Round6FixTests.rawPDF([
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R] >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 400] /Annots [4 0 R] >>",
            "<< /T (a) /FT /Tx /Type /Annot /Subtype /Widget /Rect [0 0 0 0] >>",
        ])
        #expect(try FormFields.fill(["a": ["x"]], in: hidden, output: output).clippedFields.isEmpty)
        #expect(try Self.field("a", in: output).value == ["x"])
    }

    @Test("a copy that lost something is found when it is read back", arguments: [
        ("/Font << /Helv 5 0 R >> >>", "/Font << >>             >>"), ("/Title (Part one)", "/Title (Part two)"), ("20 20 360 1 re f", "20 20 360 2 re f"),
    ])
    func readsBack(original: String, changed: String) throws {
        let form = try Self.form(
            catalog: "/Outlines 20 0 R", extra: ["<< /Type /Outlines /First 21 0 R /Last 21 0 R /Count 1 >>",
                                                 "<< /Title (Part one) /Parent 20 0 R /Dest [3 0 R /Fit] /Next 99 0 R >>"])
        let data = try Data(contentsOf: form), tree = try FormFieldTree(url: form)
        try FormFields.check(data, against: tree, expected: tree.nodes.map(\.field), changes: [:])
        let other = String(decoding: data, as: UTF8.self).replacingOccurrences(of: original, with: changed)
        #expect(other.utf8.count == data.count && Data(other.utf8) != data)
        #expect(throws: FormFieldError.readBack(what: "the rest of the document")) {
            try FormFields.check(Data(other.utf8), against: tree, expected: tree.nodes.map(\.field), changes: [:])
        }
        #expect(throws: FormFieldError.readBack(what: "person.name")) {
            try FormFields.check(data, against: tree, expected: tree.nodes.map(\.field), changes: [tree.nodes[0].dictionary: [:]])
        }
    }

    @Test("a comb field puts one character in each cell, on a turned widget too")
    func comb() throws {
        let form = try Self.form(name: "/Ff 16777216 /MK << /R 180 /BC [0] /BG [1 1 0.9] >>"), output = Self.output()
        let result = try FormFields.fill(["person.name": ["A"]], in: form, output: output)
        #expect(result.clippedFields.isEmpty)
        // Turned by 180 degrees, the first cell is at the right.
        let drawn = try Self.appearances(output)
        #expect(try Self.ink(drawn, in: CGRect(x: 286, y: 343, width: 10, height: 14)) > 5)
        #expect(try Self.ink(drawn, in: CGRect(x: 104, y: 343, width: 170, height: 14)) == 0)
    }

    @Test("values a field does not take are refused, and nothing is written")
    func refusals() throws {
        let form = try Self.form()
        let city = try Self.field("city", in: form).options
        let cases: [([String: [String]], FormFieldError)] = [
            (["nome": ["x"]], .unknownField("nome")),
            (["person": ["x"]], .unknownField("person")),
            (["person.name": ["1234567890123"]], .tooLong(field: "person.name", length: 13, limit: 12)),
            (["person.name": ["a\nb"]], .lineBreak(field: "person.name")),
            (["person.name": ["a", "b"]], .valueCount(field: "person.name", given: 2)),
            (["person.name": []], .valueCount(field: "person.name", given: 0)),
            (["person.name": ["a\u{F0000}"]], .missingCharacters(field: "person.name", characters: ["\u{F0000}"])),
            (["city": ["Tainan"]], .notAnOption(field: "city", value: "Tainan", options: city)),
            (["serial": ["x"]], .readOnly(field: "serial")),
            (["send": ["x"]], .notFillable(field: "send", kind: .button)),
            (["signature": ["x"]], .notFillable(field: "signature", kind: .signature)),
        ]
        for (values, error) in cases {
            let output = Self.output()
            #expect(throws: error) { try FormFields.fill(values, in: form, output: output) }
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }
        #expect(throws: FormFillError.self) { try FormFields.fill(["agree": ["Yes"]], in: form, output: form) }
    }

    /// The same 40 × 40 drawing (a disc with a hole and a diagonal) in both encodings.
    static let faxImage = "26a1abad69641fd2c20d2c20d2d34b4d2d0aeb4bad79a0fadffffffffc7ffb5fb5fb5fd696968e4169061690e9"
            + "455540040040"
    static let jbig2Image = "000000003000010000001300000028000000280000000000000000010000000000012600010000005200000028"
            + "000000280000000000000000000003fffdff02fefefe9a652d817348bfc32f95149bb75f467f7416be9b592299"
            + "3e4cb739e20b96d116387b6f730a76fc4cc48d2771662454013d39c4d0ecc3ffac"

    @Test("a scanned page's fax and JBIG2 images look the same after filling", arguments: [
        ("[/ASCIIHexDecode /CCITTFaxDecode] /DecodeParms [null << /K -1 /Columns 40 /Rows 40 >>]", faxImage),
        ("[/ASCIIHexDecode /JBIG2Decode]", jbig2Image),
    ])
    func bilevelImages(filter: String, data: String) throws {
        let form = try Round6FixTests.rawPDF([
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [6 0 R] /DA (/Helv 10 Tf 0 g) >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 400] /Contents 4 0 R /Annots [6 0 R] "
                + "/Resources << /XObject << /I 5 0 R >> >> >>",
            Round6FixTests.stream("", "q 80 0 0 80 10 300 cm /I Do Q"),
            Round6FixTests.stream("/Type /XObject /Subtype /Image /Width 40 /Height 40 /BitsPerComponent 1 "
                                  + "/ColorSpace /DeviceGray /Filter \(filter)", data + ">"),
            "<< /T (a) /FT /Tx /Type /Annot /Subtype /Widget /Rect [10 100 200 120] >>",
        ])
        let output = Self.output()
        _ = try FormFields.fill(["a": ["typed"]], in: form, output: output)
        let image = CGRect(x: 10, y: 300, width: 80, height: 80)
        #expect((500..<5900).contains(try Self.ink(form, in: image)))
        // Everything above the field.
        #expect(try Self.render(form).prefix(400 * 270) == Self.render(output).prefix(400 * 270))
        #expect(try Self.ink(output, in: CGRect(x: 10, y: 100, width: 190, height: 20)) > 20)
    }

    @Test("forms that cannot be filled safely are refused")
    func refusedForms() throws {
        let xfa = try Self.form(form: "/XFA (x)")
        #expect(throws: FormFieldError.xfa(xfa.path)) { try FormFields.list(in: xfa) }
        let signed = try Round6FixTests.rawPDF([
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R 5 0 R] >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 400] /Annots [4 0 R 5 0 R] >>",
            "<< /T (a) /FT /Tx /Subtype /Widget /Rect [0 0 100 20] >>",
            "<< /T (s) /FT /Sig /Subtype /Widget /Rect [0 40 100 60] /V << /Type /Sig /Contents <00> >> >>",
        ])
        #expect(try FormFields.list(in: signed).count == 2)
        #expect(throws: FormFieldError.signed(signed.path)) {
            try FormFields.fill(["a": ["x"]], in: signed, output: Self.output())
        }
        let permitted = try Self.form(catalog: "/Perms << /UR3 << /Type /Sig /Contents <00> >> >>")
        #expect(throws: FormFieldError.signed(permitted.path)) {
            try FormFields.fill(["agree": ["Yes"]], in: permitted, output: Self.output())
        }
        let plain = try SyntheticPDF.make(size: SyntheticPDF.a4, [])
        #expect(throws: FormFieldError.noFields(plain.path)) { try FormFields.list(in: plain) }
    }
}
