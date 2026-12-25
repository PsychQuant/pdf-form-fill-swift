import CoreGraphics
import Foundation

/// The fields of a PDF's AcroForm, with the dictionaries that hold them.
final class FormFieldTree {
    let document: CGPDFDocument
    let acroForm: CGPDFDictionaryRef
    private(set) var nodes: [FormFieldNode] = []
    /// Whether a signature field holds a signature, or the document carries
    /// signed permissions.
    private(set) var isSigned = false

    /// 1-based page numbers by annotation dictionary.
    private var pageNumbers: [CGPDFDictionaryRef: Int] = [:]
    private var visited: Set<CGPDFDictionaryRef> = []

    convenience init(url: URL) throws {
        guard let document = CGPDFDocument(url as CFURL) else { throw FormFillError.unreadablePDF(url.path) }
        try self.init(document: document, path: url.path)
    }

    init(document: CGPDFDocument, path: String) throws {
        // Copying decrypts, so even restrictions that open without a password would be lost.
        guard !document.isEncrypted else { throw FormFieldError.encrypted(path) }
        guard let form = document.catalog?.dictionary("AcroForm") else { throw FormFieldError.noFields(path) }
        self.document = document
        acroForm = form
        guard form.object("XFA") == nil else { throw FormFieldError.xfa(path) }
        for number in 0..<document.numberOfPages {
            for annotation in document.page(at: number + 1)?.dictionary?.array("Annots")?.dictionaries ?? [] {
                pageNumbers[annotation] = number + 1
            }
        }
        for field in form.array("Fields")?.dictionaries ?? [] {
            collect(field, name: nil, inherited: FormFieldNode.Inherited(form: form))
        }
        guard !nodes.isEmpty else { throw FormFieldError.noFields(path) }
        if document.catalog?.object("Perms") != nil { isSigned = true }
    }

    /// Adds the fields at and below `dictionary`. A child with a name of its
    /// own is a field; one without is a part of its parent drawn on a page.
    private func collect(_ dictionary: CGPDFDictionaryRef, name parent: String?, inherited: FormFieldNode.Inherited) {
        guard visited.insert(dictionary).inserted, visited.count <= Self.limit else { return }
        let inherited = inherited.refined(by: dictionary)
        let own = dictionary.text("T")
        let name = [parent, own].compactMap { $0 }.joined(separator: ".")
        let kids = dictionary.array("Kids")?.dictionaries ?? []
        let fields = kids.filter { $0.object("T") != nil }
        for field in fields { collect(field, name: name, inherited: inherited) }
        guard fields.isEmpty, inherited.type != nil else { return }
        let widgets = kids.isEmpty ? [dictionary] : kids
        if inherited.type == "Sig", inherited.value != nil { isSigned = true }
        nodes.append(FormFieldNode(dictionary, name: name, inherited: inherited, widgets: widgets.map { widget in
            FormFieldNode.Widget(widget, page: pageNumbers[widget].flatMap { number in
                document.page(at: number).map { (number, $0.getBoxRect(.cropBox)) }
            })
        }))
    }

    /// Far beyond any form; a stop for files built to be endless.
    private static let limit = 100_000
}

/// One field and the places where it is drawn.
struct FormFieldNode {
    /// What a field takes from the groups it is in when it does not say.
    struct Inherited {
        var type: String?
        var flags = 0
        var value: CGPDFObjectRef?
        var maximumLength: Int?
        /// The font, size and colour of the text, as content-stream operators.
        var defaultAppearance: String?
        /// 0 left, 1 centred, 2 right.
        var alignment: Int
        var options: CGPDFArrayRef?

        init(form: CGPDFDictionaryRef) {
            defaultAppearance = form.string("DA")
            alignment = form.integer("Q") ?? 0
        }

        func refined(by dictionary: CGPDFDictionaryRef) -> Inherited {
            var out = self
            out.type = dictionary.name("FT").map { String(decoding: $0, as: UTF8.self) } ?? type
            out.flags = dictionary.integer("Ff") ?? flags
            out.value = dictionary.object("V") ?? value
            out.maximumLength = dictionary.integer("MaxLen") ?? maximumLength
            out.defaultAppearance = dictionary.string("DA") ?? defaultAppearance
            out.alignment = dictionary.integer("Q") ?? alignment
            out.options = dictionary.array("Opt") ?? options
            return out
        }

        /// `bit` counts from 1, as in the PDF specification.
        func has(flag bit: Int) -> Bool { flags & (1 << (bit - 1)) != 0 }
    }

    struct Widget {
        let dictionary: CGPDFDictionaryRef
        /// The widget's rectangle in page space.
        let frame: CGRect
        let place: FormField.Place
        /// Whether the field takes up any room; hidden ones often do not.
        var isVisible: Bool { frame.width > 0 && frame.height > 0 }
        /// The ticked appearances a checkbox or radio button has here.
        let states: [[UInt8]]

        init(_ dictionary: CGPDFDictionaryRef, page: (number: Int, box: CGRect)?) {
            self.dictionary = dictionary
            let numbers = dictionary.array("Rect")?.numbers ?? []
            frame = numbers.count == 4
                ? CGRect(x: numbers[0], y: numbers[1], width: numbers[2] - numbers[0], height: numbers[3] - numbers[1]).standardized
                : .zero
            let box = page?.box ?? .zero
            place = FormField.Place(page: page?.number, left: frame.minX - box.minX, top: box.maxY - frame.maxY,
                                    right: frame.maxX - box.minX, bottom: box.maxY - frame.minY)
            states = (dictionary.dictionary("AP")?.dictionary("N")?.keys ?? [])
                .filter { $0 != Array(FormField.off.utf8) }.sorted { $0.lexicographicallyPrecedes($1) }
        }
    }

    let dictionary: CGPDFDictionaryRef
    let inherited: Inherited
    let widgets: [Widget]
    let field: FormField
    /// The bytes of each tick state by the value that stands for it.
    let states: [String: [UInt8]]

    var isButton: Bool { field.kind == .checkbox || field.kind == .radio }

    init(_ dictionary: CGPDFDictionaryRef, name: String, inherited: Inherited, widgets: [Widget]) {
        self.dictionary = dictionary
        self.inherited = inherited
        self.widgets = widgets
        let kind: FormField.Kind
        switch inherited.type {
        case "Tx": kind = .text
        case "Ch": kind = inherited.has(flag: 18) ? .dropdown : .list
        case "Sig": kind = .signature
        default: kind = inherited.has(flag: 17) ? .button : inherited.has(flag: 16) ? .radio : .checkbox
        }

        var states: [String: [UInt8]] = [:]
        var options: [FormField.Option] = []
        var value: [String] = []
        switch kind {
        case .checkbox, .radio:
            // With /Opt, the states are named by position and /Opt holds the labels.
            let labels = inherited.options?.objects.map(\.texts.first) ?? []
            for state in widgets.flatMap(\.states) {
                let text = String(decoding: state, as: UTF8.self)
                guard states[text] == nil else { continue }
                states[text] = state
                let label = Int(text).flatMap { labels.indices.contains($0) ? labels[$0] : nil }
                options.append(FormField.Option(value: text, label: label ?? text))
            }
            value = (inherited.value?.texts ?? []).filter { $0 != FormField.off }
        case .dropdown, .list:
            options = inherited.options?.objects.compactMap { object in
                let texts = object.texts
                return texts.first.map { FormField.Option(value: $0, label: texts.count > 1 ? texts[1] : $0) }
            } ?? []
            value = inherited.value?.texts ?? []
        case .text:
            // What a password or file field holds is not to be shown.
            value = inherited.has(flag: 14) || inherited.has(flag: 21) ? [] : inherited.value?.texts ?? []
        case .button, .signature:
            break
        }
        self.states = states
        field = FormField(
            name: name, kind: kind, value: value, options: options, places: widgets.map(\.place),
            isReadOnly: inherited.has(flag: 1), isRequired: inherited.has(flag: 2),
            isMultiline: kind == .text && inherited.has(flag: 13),
            acceptsOtherValues: kind == .dropdown && inherited.has(flag: 19),
            maximumLength: kind == .text ? inherited.maximumLength : nil)
    }

    /// `given` as it is stored, after the checks that need no drawing.
    func accepted(_ given: [String]) throws -> [String] {
        let name = field.name
        switch field.kind {
        case .button, .signature:
            throw FormFieldError.notFillable(field: name, kind: field.kind)
        case .text where inherited.has(flag: 14) || inherited.has(flag: 21):
            throw FormFieldError.unsupported(field: name)
        default: break
        }
        guard !field.isReadOnly else { throw FormFieldError.readOnly(field: name) }
        let several = field.kind == .list && (given.isEmpty || inherited.has(flag: 22))
        guard given.count == 1 || several else { throw FormFieldError.valueCount(field: name, given: given.count) }

        guard field.kind == .text else { return try given.map(option) }
        let text = given[0].replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard field.isMultiline || !text.contains(where: \.isNewline) else { throw FormFieldError.lineBreak(field: name) }
        if let limit = field.maximumLength, text.count > limit {
            throw FormFieldError.tooLong(field: name, length: text.count, limit: limit)
        }
        return [text]
    }

    private func option(_ given: String) throws -> String {
        if isButton && given == FormField.off { return given }
        let named = field.options.filter { $0.value == given || $0.label == given }
        guard let option = named.first else {
            guard field.acceptsOtherValues else {
                throw FormFieldError.notAnOption(field: field.name, value: given, options: field.options)
            }
            return given
        }
        // One option's label can be another's value, and two options can store the same value.
        guard field.options.allSatisfy({ $0 == option || ($0.value != option.value && !named.contains($0)) }) else {
            throw FormFieldError.ambiguousOption(field: field.name, value: given, options: field.options)
        }
        return option.value
    }
}

// MARK: - Reading dictionaries

extension CGPDFDictionaryRef {
    func object(_ key: String) -> CGPDFObjectRef? {
        var value: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(self, key, &value), let value, CGPDFObjectGetType(value) != .null else { return nil }
        return value
    }

    func dictionary(_ key: String) -> CGPDFDictionaryRef? {
        var value: CGPDFDictionaryRef?
        return CGPDFDictionaryGetDictionary(self, key, &value) ? value : nil
    }

    func array(_ key: String) -> CGPDFArrayRef? {
        var value: CGPDFArrayRef?
        return CGPDFDictionaryGetArray(self, key, &value) ? value : nil
    }

    func integer(_ key: String) -> Int? {
        var value: CGPDFInteger = 0
        return CGPDFDictionaryGetInteger(self, key, &value) ? value : nil
    }

    func number(_ key: String) -> CGFloat? {
        var value: CGPDFReal = 0
        return CGPDFDictionaryGetNumber(self, key, &value) ? value : nil
    }

    func name(_ key: String) -> [UInt8]? {
        var value: UnsafePointer<CChar>?
        return CGPDFDictionaryGetName(self, key, &value) ? value.map(PDFObjectWriter.bytes) : nil
    }

    /// A text string, decoded.
    func text(_ key: String) -> String? { object(key)?.texts.first }

    /// A byte string that holds content-stream operators.
    func string(_ key: String) -> String? {
        var value: CGPDFStringRef?
        guard CGPDFDictionaryGetString(self, key, &value), let value, let bytes = CGPDFStringGetBytePtr(value) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: CGPDFStringGetLength(value)), as: UTF8.self)
    }

    var keys: [[UInt8]] {
        var out: [[UInt8]] = []
        CGPDFDictionaryApplyBlock(self, { key, _, _ in
            out.append(PDFObjectWriter.bytes(key))
            return true
        }, nil)
        return out
    }
}

extension CGPDFArrayRef {
    var objects: [CGPDFObjectRef] {
        (0..<CGPDFArrayGetCount(self)).compactMap { index in
            var value: CGPDFObjectRef?
            return CGPDFArrayGetObject(self, index, &value) ? value : nil
        }
    }

    var dictionaries: [CGPDFDictionaryRef] {
        (0..<CGPDFArrayGetCount(self)).compactMap { index in
            var value: CGPDFDictionaryRef?
            return CGPDFArrayGetDictionary(self, index, &value) ? value : nil
        }
    }

    var numbers: [CGFloat] {
        (0..<CGPDFArrayGetCount(self)).compactMap { index in
            var value: CGPDFReal = 0
            return CGPDFArrayGetNumber(self, index, &value) ? value : nil
        }
    }
}

extension CGPDFObjectRef {
    /// The text of a string, name or stream, or of each entry of an array.
    var texts: [String] {
        switch CGPDFObjectGetType(self) {
        case .string:
            var value: CGPDFStringRef?
            guard CGPDFObjectGetValue(self, .string, &value), let value else { return [] }
            return [CGPDFStringCopyTextString(value).map { $0 as String } ?? ""]
        case .name:
            var value: UnsafePointer<CChar>?
            guard CGPDFObjectGetValue(self, .name, &value), let value else { return [] }
            return [String(decoding: PDFObjectWriter.bytes(value), as: UTF8.self)]
        case .array:
            var value: CGPDFArrayRef?
            guard CGPDFObjectGetValue(self, .array, &value), let value else { return [] }
            return value.objects.flatMap { CGPDFObjectGetType($0) == .array ? [] : $0.texts }
        case .stream:
            // A long value may be kept as a stream.
            var value: CGPDFStreamRef?
            var format = CGPDFDataFormat.raw
            guard CGPDFObjectGetValue(self, .stream, &value), let value,
                  let data = CGPDFStreamCopyData(value, &format) as Data? else { return [] }
            let encoding: String.Encoding = data.starts(with: [0xFE, 0xFF]) ? .utf16 : .isoLatin1
            return [String(data: data, encoding: encoding) ?? ""]
        default:
            return []
        }
    }
}
