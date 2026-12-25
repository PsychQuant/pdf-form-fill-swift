import CoreGraphics
import Foundation

/// One field of a PDF's own form (AcroForm).
public struct FormField: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case text, checkbox, radio, dropdown, list, button, signature
    }

    /// A value a checkbox, radio button, dropdown or list can take.
    public struct Option: Codable, Equatable, Sendable, CustomStringConvertible {
        /// What is stored in the file.
        public let value: String
        /// What the reader sees.
        public let label: String

        public var description: String { value == label ? value : "\(value) (\(label))" }
    }

    /// Where the field is drawn, in bp from the top-left corner of the page's
    /// crop box, before any page rotation.
    public struct Place: Codable, Equatable, Sendable {
        /// 1-based; nil when no page shows this part of the field.
        public let page: Int?
        public let left: Double
        public let top: Double
        public let right: Double
        public let bottom: Double
    }

    /// The full name, with the names of the groups it is in: `group.field`.
    public let name: String
    public let kind: Kind
    /// The current value; empty when there is none or the box is not ticked.
    public var value: [String]
    public let options: [Option]
    public let places: [Place]
    public let isReadOnly: Bool
    public let isRequired: Bool
    /// A text field that wraps and takes line breaks.
    public let isMultiline: Bool
    /// Whether a value outside `options` is accepted (dropdowns only).
    public let acceptsOtherValues: Bool
    public let maximumLength: Int?

    /// The value that unticks a checkbox or radio button.
    public static let off = "Off"
}
