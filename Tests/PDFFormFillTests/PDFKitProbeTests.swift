import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import PDFFormFill

/// Temporary: what PDFKit alone does with a filled field (PsychQuant/macdoc#353).
@Suite("PDFKit probe")
struct PDFKitProbeTests {
    @Test("setting widgetStringValue and writing the document")
    func probe() throws {
        let form = try FormFieldsTests.form(), output = FormFieldsTests.output()
        let document = try #require(PDFDocument(url: form)), page = try #require(document.page(at: 0))
        for annotation in page.annotations {
            switch annotation.fieldName {
            case .some(let name) where name.hasSuffix("name"): annotation.widgetStringValue = "王小明 (A)"
            case "notes": annotation.widgetStringValue = "第一行\nsecond"
            case "agree": annotation.buttonWidgetState = .onState
            default: break
            }
        }
        print("PROBE write", document.write(to: output))
        for field in (try? FormFields.list(in: output)) ?? [] {
            print("PROBE field", field.name, field.kind, field.value, field.places.count)
        }
        for (name, rect) in [("name", CGRect(x: 100, y: 340, width: 200, height: 20)),
                             ("notes", CGRect(x: 100, y: 280, width: 200, height: 50)),
                             ("agree", CGRect(x: 100, y: 220, width: 20, height: 20))] {
            print("PROBE ink", name, (try? FormFieldsTests.ink(output, in: rect)) ?? -1)
        }
        let tree = try FormFieldTree(url: output)
        for node in tree.nodes {
            for widget in node.widgets {
                let normal = widget.dictionary.dictionary("AP")?.object("N")
                print("PROBE appearance", node.field.name, normal.map { "\(CGPDFObjectGetType($0).rawValue)" } ?? "none")
            }
        }
        let before = try #require(CGPDFDocument(form as CFURL)?.page(at: 1)), after = try #require(CGPDFDocument(output as CFURL)?.page(at: 1))
        for (label, page) in [("before", before), ("after", after)] {
            for stream in try FormStamper.contentStreams(of: page) {
                var format = CGPDFDataFormat.raw
                print("PROBE content", label, String(decoding: CGPDFStreamCopyData(stream, &format)! as Data, as: UTF8.self).debugDescription)
            }
        }
    }
}
