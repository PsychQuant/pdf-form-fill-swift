import Foundation

/// Why a PDF's own form fields could not be listed or filled. Nothing is
/// written in any of these cases.
public enum FormFieldError: Error, Equatable, CustomStringConvertible {
    /// The PDF has no form fields; type on the page instead (`FormFiller`).
    case noFields(String)
    /// The form is XFA, whose own data the fields only mirror.
    case xfa(String)
    case encrypted(String)
    /// The document is signed; any change would break the signature.
    case signed(String)
    case unknownField(String)
    /// The kind of field cannot be given a value (buttons, signatures).
    case notFillable(field: String, kind: FormField.Kind)
    case readOnly(field: String)
    /// Password and file-selection fields, whose value is not to be stored or shown.
    case unsupported(field: String)
    case valueCount(field: String, given: Int)
    case notAnOption(field: String, value: String, options: [FormField.Option])
    /// Means more than one option: the label of one is the stored value of
    /// another, or two store the same value.
    case ambiguousOption(field: String, value: String, options: [FormField.Option])
    case tooLong(field: String, length: Int, limit: Int)
    /// A line break in a field of one line.
    case lineBreak(field: String)
    /// Characters no installed font has.
    case missingCharacters(field: String, characters: [String])
    /// The finished file does not read back as intended; `what` names the
    /// field or part of the document.
    case readBack(what: String)

    public var description: String {
        switch self {
        case .noFields(let path): return "the PDF has no form fields: \(path)"
        case .xfa(let path): return "the PDF is an XFA form, which is not supported: \(path)"
        case .encrypted(let path): return "the PDF is encrypted; remove the password or restrictions first: \(path)"
        case .signed(let path): return "the PDF is signed, and filling it would break the signature: \(path)"
        case .unknownField(let name): return "no field is named \(name)"
        case let .notFillable(field, kind): return "\(field) is a \(kind.rawValue) field, which holds no value to fill"
        case .readOnly(let field): return "\(field) is read-only"
        case .unsupported(let field): return "\(field) is a password or file field, which is not supported"
        case let .valueCount(field, given): return "\(field) does not take \(given) values"
        case let .notAnOption(field, value, options):
            return "\(field) has no option \(value); its options are \(options.map(\.description).joined(separator: ", "))"
        case let .ambiguousOption(field, value, options):
            return "\(value) means more than one option of \(field); its options are \(options.map(\.description).joined(separator: ", "))"
        case let .tooLong(field, length, limit): return "\(field) takes \(limit) characters, got \(length)"
        case .lineBreak(let field): return "\(field) takes one line"
        case let .missingCharacters(field, characters):
            return "no installed font has \(characters.joined(separator: " ")) for \(field)"
        case .readBack(let what): return "the filled file does not read back correctly at \(what); nothing was written"
        }
    }
}
