@testable import PDFFormFill
import Testing

struct OverlaySourceTests {

    @Test("a field is used when any line outside a comment names it", arguments: [
        (#"\newcommand{\FieldA}{x}"#, ["FieldA"]),
        ("\\newcommand{\\FieldA}{x}\n% \\at{1}{2}{3}{\\FieldA};", ["FieldA"]),
        ("\\newcommand{\\FieldA}{x}\n\\at{1}{2}{3}{\\FieldA};", []),
        // \FieldAA is another macro.
        ("\\newcommand{\\FieldA}{x}\n\\at{1}{2}{3}{\\FieldAA};", ["FieldA"]),
        ("\\newcommand{\\FieldA}{}\n\\newcommand{\\FieldB}{ }", []),
        // The value can hold groups, escaped braces and an escaped percent sign.
        (#"\newcommand{\FieldA}{\textbf{50\% \}}}"#, ["FieldA"]),
        // A second definition is not a use.
        ("\\newcommand{\\FieldA}{}\n\\renewcommand{\\FieldA}{x}", ["FieldA"]),
        ("\\newcommand{\\FieldB}{x}\n\\newcommand{\\FieldA}{x}", ["FieldB", "FieldA"]),
        (#"\newcommand*{\FieldA}[0]{x} first\\FieldA"#, ["FieldA"]),
        (#"\newcommand\FieldA[0]{x} first\\\FieldA"#, []),
        (#"\newcommand{\FieldA}{x} first\\\\FieldA"#, ["FieldA"]),
        (#"\newcommand{\FieldA}{x} \FieldAbc"#, ["FieldA"]),
        (#"\newcommand\FieldB{}\newcommand\FieldA{y}\renewcommand\FieldB[0]{x}"#, ["FieldB", "FieldA"]),
    ] as [(String, [String])])
    func unusedFields(source: String, expected: [String]) {
        #expect(OverlaySource(source).unusedFields == expected)
    }

    @Test("the value of a definition may span lines and hold groups")
    func multiLineValue() {
        #expect(OverlaySource("\\def\\BlankForm{%\n  a{b}.pdf}").blankForms == ["a{b}.pdf"])
    }

    @Test("only real zero-argument definitions select the blank form", arguments: [
        (#"\\newcommand{\BlankForm}{a.pdf}"#, []),
        (#"\\\newcommand{\BlankForm}{a.pdf}"#, ["a.pdf"]),
        (#"\providecommand*{\BlankForm} [0] {表格.pdf}"#, ["表格.pdf"]),
        (#"\newcommand{\BlankForm}[1]{#1.pdf}"#, []),
    ] as [(String, [String])])
    func blankFormDefinitions(source: String, expected: [String]) {
        #expect(OverlaySource(source).blankForms == expected)
    }
}
