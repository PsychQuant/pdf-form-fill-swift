import Foundation

/// What `FormFiller` reads from an overlay's .tex without running TeX. The
/// reading is textual: comments are left out, but conditionals such as
/// `\iffalse … \fi` are not evaluated.
struct OverlaySource {
    /// The source without its comments.
    private let code: String

    init(contentsOf tex: URL) throws {
        guard let source = try? String(contentsOf: tex, encoding: .utf8) else {
            throw FormFillError.unreadableSource(tex.path)
        }
        self.init(source)
    }

    init(_ source: String) {
        code = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map(Self.withoutComment).joined(separator: "\n")
    }

    /// The distinct values given to `\BlankForm`, in order.
    var blankForms: [String] {
        var values: [String] = []
        for definition in definitions(of: "BlankForm") {
            let value = definition.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !values.contains(value) { values.append(value) }
        }
        return values
    }

    /// The skeleton's field macros that are given text and never used.
    var unusedFields: [String] {
        let fields = definitions(of: "Field[A-Z]+")
        var names: [String] = []
        for field in fields where !names.contains(field.name) {
            let own = fields.filter { $0.name == field.name }
            guard own.contains(where: { !$0.value.allSatisfy(\.isWhitespace) }) else { continue }
            // Every definition names the macro once itself.
            if matches(#"\\"# + field.name + "(?![A-Za-z])").count == own.count { names.append(field.name) }
        }
        return names
    }

    private struct Definition {
        let name: String
        let value: String
    }

    /// `\newcommand`, `\renewcommand`, `\providecommand` and `\def` of the
    /// macros whose name matches `name`, in source order.
    private func definitions(of name: String) -> [Definition] {
        let macro = #"\\("# + name + ")"
        let head = #"\\(?:(?:(?:re)?new|provide)command\*?\s*(?:\{\s*"# + macro + #"\s*\}|"# + macro + #")|[egx]?def\s*"#
            + macro + #")\s*(?=\{)"#
        let text = code as NSString
        return matches(head).compactMap { match in
            guard let named = (1...3).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }),
                  let value = group(in: text, at: match.range.location + match.range.length) else { return nil }
            return Definition(name: text.substring(with: named), value: value)
        }
    }

    private func matches(_ pattern: String) -> [NSTextCheckingResult] {
        // The patterns are constants of this type.
        let expression = try! NSRegularExpression(pattern: pattern)
        return expression.matches(in: code, range: NSRange(location: 0, length: (code as NSString).length))
    }

    /// The text between the brace at `start` and the one that closes it, or
    /// nil when nothing closes it.
    private func group(in text: NSString, at start: Int) -> String? {
        var depth = 0, index = start
        while index < text.length {
            switch text.character(at: index) {
            case 0x5C: index += 1 // \ takes the next character with it
            case 0x7B: depth += 1
            case 0x7D:
                depth -= 1
                if depth == 0 { return text.substring(with: NSRange(location: start + 1, length: index - start - 1)) }
            default: break
            }
            index += 1
        }
        return nil
    }

    /// `line` up to the first `%` that is not written `\%`.
    private static func withoutComment(_ line: Substring) -> Substring {
        var index = line.startIndex
        while index < line.endIndex, line[index] != "%" {
            let next = line.index(after: index)
            index = line[index] == "\\" && next < line.endIndex ? line.index(after: next) : next
        }
        return line[..<index]
    }
}
