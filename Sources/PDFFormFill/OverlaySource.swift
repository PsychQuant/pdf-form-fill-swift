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
        guard !fields.isEmpty else { return [] }
        // Count all mentions once, then subtract the one in each definition.
        let text = code as NSString
        var uses: [String: Int] = [:]
        for match in commands(matching: #"\\(Field[A-Z]+)(?![A-Za-z])"#) {
            uses[text.substring(with: match.range(at: 1)), default: 0] += 1
        }
        var filled = Set<String>()
        for field in fields {
            uses[field.name, default: 0] -= 1
            if !field.value.allSatisfy(\.isWhitespace) { filled.insert(field.name) }
        }
        // Report each field in order of first definition, even when redefined.
        return fields.compactMap { field in
            guard uses[field.name] == 0, filled.remove(field.name) != nil else { return nil }
            return field.name
        }
    }

    private struct Definition {
        let name: String
        let value: String
    }

    /// `\newcommand`, `\renewcommand`, `\providecommand` and `\def` of the
    /// macros whose name matches `name`, in source order.
    private func definitions(of name: String) -> [Definition] {
        let macro = #"\\("# + name + ")"
        // LaTeX accepts an explicit [0] for a macro with no arguments.
        let latex = #"(?:(?:re)?new|provide)command\s*\*?\s*(?:\{\s*"# + macro + #"\s*\}|"# + macro
            + #")(?:\s*\[\s*0\s*\])?"#
        let head = #"\\(?:"# + latex + #"|[egx]?def\s*"# + macro + #")\s*(?=\{)"#
        let text = code as NSString
        return commands(matching: head).compactMap { match in
            guard let named = (1...3).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }),
                  let value = group(in: text, at: match.range.location + match.range.length) else { return nil }
            return Definition(name: text.substring(with: named), value: value)
        }
    }

    private func commands(matching pattern: String) -> [NSTextCheckingResult] {
        // The patterns are constants of this type.
        let expression = try! NSRegularExpression(pattern: pattern)
        let text = code as NSString
        return expression.matches(in: code, range: NSRange(location: 0, length: text.length)).filter { match in
            // TeX reads \\ as one command. In \\FieldA the name is literal
            // text, whereas \\\FieldA invokes the field after a line break.
            var start = match.range.location
            while start > 0, text.character(at: start - 1) == 0x5C { start -= 1 }
            return (match.range.location - start).isMultiple(of: 2)
        }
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
