import CoreGraphics
import Foundation

/// Lists and fills the fields a PDF form brings with it, by name. For a form
/// without fields, `FormFiller` types on the page.
///
/// The filled file holds every object of the original, copied without being
/// redrawn (see `PDFObjectWriter`); only the named fields get a new value and
/// a new appearance. The result is read back before it is written: the named
/// fields must hold the new values and have an appearance, and everything else
/// must be the same, object by object.
public enum FormFields {

    public struct Result: Equatable, Sendable {
        /// Fields whose text does not fit in the box at the size the form
        /// sets; the value is stored in full, but part of it does not show.
        public let clippedFields: [String]
    }

    public static func list(in form: URL) throws -> [FormField] {
        try FormFieldTree(url: form).nodes.map(\.field)
    }

    /// Writes a copy of `form` to `output` with `values` in the fields of
    /// those names. A value is one string, except that a list takes several
    /// when it allows them, and none to clear it. For checkboxes, radio
    /// buttons, dropdowns and lists it is the stored value of an option or
    /// its label; `FormField.off` unticks a checkbox or radio button.
    ///
    /// The fields' own scripts are not run, so totals are not recalculated
    /// and values are shown as given.
    @discardableResult
    public static func fill(_ values: [String: [String]], in form: URL, output: URL) throws -> Result {
        let inputs = [(form, "blank form")]
        try FormStamper.refuseOverwriting(inputs: inputs, with: output)
        let tree = try FormFieldTree(url: form)
        defer { withExtendedLifetime(tree) {} }
        if let unknown = values.keys.sorted().first(where: { name in !tree.nodes.contains { $0.field.name == name } }) {
            throw FormFieldError.unknownField(unknown)
        }
        guard !tree.isSigned else { throw FormFieldError.signed(form.path) }

        var expected = tree.nodes.map(\.field)
        var writer = PDFObjectWriter(wholeDocument: true)
        // Read by the writer until it has finished.
        var appearances: [FieldAppearance] = []
        defer { withExtendedLifetime(appearances) {} }
        var clipped: [String] = []
        let data: Data
        do {
            for (index, node) in tree.nodes.enumerated() {
                guard let given = values[node.field.name] else { continue }
                let value = try node.accepted(given)
                expected[index].value = value.filter { !(node.isButton && $0 == FormField.off) }
                if try set(value, node, tree, &writer, &appearances) { clipped.append(node.field.name) }
            }
            data = try copy(tree, &writer)
            try check(data, against: tree, expected: expected, changes: writer.overrides)
        } catch let refusal as StampRefusal {
            throw FormFillError.unstampable(refusal)
        }
        try FormStamper.write(data, to: output, inputs: inputs)
        return Result(clippedFields: clipped)
    }

    /// Records the changes that give `node` its value; true when part of the
    /// text does not show.
    private static func set(_ value: [String], _ node: FormFieldNode, _ tree: FormFieldTree, _ writer: inout PDFObjectWriter,
                            _ appearances: inout [FieldAppearance]) throws -> Bool {
        typealias W = PDFObjectWriter
        var clipped = false
        var changes: [String: Data?] = [:]
        if node.isButton {
            let state = value[0] == FormField.off ? Array(FormField.off.utf8) : node.states[value[0]]!
            changes["V"] = W.name(bytes: state)
            for widget in node.widgets {
                let shown = widget.states.contains(state) ? state : Array(FormField.off.utf8)
                writer.change(widget.dictionary, ["AS": W.name(bytes: shown)])
            }
        } else {
            let strings = value.map(W.textString)
            switch strings.count {
            case 0: changes.updateValue(nil, forKey: "V")
            case 1: changes["V"] = strings[0]
            default: changes["V"] = Data("[".utf8) + Data(strings.joined(separator: Data(" ".utf8))) + Data("]".utf8)
            }
            // The rich-text copy and the selected indices restate the old value.
            changes.updateValue(nil, forKey: "RV")
            changes.updateValue(nil, forKey: "I")
            if strings.count > 1 {
                // Required beside several values.
                let chosen = node.field.options.indices.filter { value.contains(node.field.options[$0].value) }
                changes["I"] = Data("[\(chosen.map(String.init).joined(separator: " "))]".utf8)
            }
            for widget in node.widgets {
                guard widget.isVisible else {
                    writer.change(widget.dictionary, ["AP": nil])
                    continue
                }
                let appearance = try FieldAppearance(value, node: node, widget: widget, tree: tree)
                appearances.append(appearance)
                clipped = clipped || appearance.isClipped
                if let first = appearance.firstVisibleRow { changes["TI"] = Data(String(first).utf8) }
                let normal = try appearance.write(to: &writer)
                writer.change(widget.dictionary, ["AP": Data("<< /N \(normal) 0 R >>".utf8)])
            }
        }
        writer.change(node.dictionary, changes)
        return clipped
    }

    private static func copy(_ tree: FormFieldTree, _ writer: inout PDFObjectWriter) throws -> Data {
        guard let catalog = tree.document.catalog else { throw StampRefusal.unreadable(.dictionary) }
        let root = try writer.dictionary(catalog)
        var trailer: [(String, Data)] = []
        if let info = tree.document.info { trailer.append(("Info", PDFObjectWriter.reference(try writer.dictionary(info)))) }
        if let identifier = tree.document.fileIdentifier { trailer.append(("ID", try writer.array(identifier))) }
        try writer.finish()
        return try writer.data(root: root, trailer: trailer)
    }

    /// Reads the finished file back.
    static func check(_ data: Data, against original: FormFieldTree, expected: [FormField],
                      changes: [CGPDFDictionaryRef: [String: Data?]]) throws {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider) else {
            throw FormFieldError.readBack(what: "the document")
        }
        let filled = try FormFieldTree(document: document, path: "the filled file")
        let fields = filled.nodes.map(\.field)
        guard fields.count == expected.count else { throw FormFieldError.readBack(what: "the list of fields") }
        for (field, intended) in zip(fields, expected) where field != intended {
            throw FormFieldError.readBack(what: intended.name)
        }
        for (before, after) in zip(original.nodes, filled.nodes) where !before.isButton && changes[before.dictionary] != nil {
            var stream: CGPDFStreamRef?
            for widget in after.widgets where widget.isVisible {
                guard let looks = widget.dictionary.dictionary("AP"), CGPDFDictionaryGetStream(looks, "N", &stream) else {
                    throw FormFieldError.readBack(what: after.field.name)
                }
            }
        }
        guard document.numberOfPages == original.document.numberOfPages else {
            throw FormFieldError.readBack(what: "the list of pages")
        }
        var comparison = PDFObjectComparison(changes: changes)
        guard comparison.matches(original.document, document) else {
            throw FormFieldError.readBack(what: "the rest of the document")
        }
    }
}

extension PDFObjectWriter {
    /// Adds to the overrides of `dictionary`; a field and its only widget are
    /// often one dictionary.
    mutating func change(_ dictionary: CGPDFDictionaryRef, _ changes: [String: Data?]) {
        overrides[dictionary, default: [:]].merge(changes) { $1 }
    }
}
