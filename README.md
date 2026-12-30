# pdf-form-fill-swift

Fill a blank PDF form without touching it, and prove it.

A form without fields is typed on through a TeX overlay, described first; one that
brings its own fields is [filled by field name](#forms-with-their-own-fields).

Only the typed text is typeset — in TeX, on a page of the output's size, with
positions in bp measured from the page's top-left corner. The compiled overlay is stamped 1:1
onto the original page at the PDF object level (no scaling, nothing redrawn), and
the result is compared pixel by pixel against the original with
[pdf-visual-diff-swift](https://github.com/PsychQuant/pdf-visual-diff-swift).
Part of the macdoc toolchain ([PsychQuant/macdoc#240](https://github.com/PsychQuant/macdoc/issues/240)).

## Why not put the form inside TeX?

Placing the blank PDF under a TeX overlay (for example with pdfpages) rescales
it slightly and rounds its position, so every printed line moves by a fraction
of a pixel. Keeping the original out of TeX is the only way the result can
match the original pixel for pixel outside the typed text.

## Usage

```swift
import PDFFormFill

// 1. A skeleton with one empty field macro and one commented \at line per printed label.
let skeleton = try FormSkeleton.generate(blankForm: blank, reference: "blank.pdf")

// 2. After editing the skeleton: compile, stamp, verify.
let result = try FormFiller.fill(tex: filledTex, output: filledPDF, pageMode: .a4, diffDirectory: diffDir)
print(result.passed, result.report.checks)
```

`FormFiller.fill` reads the blank form from `\newcommand{\BlankForm}{…}` (or
`\def\BlankForm{…}`) in the .tex; a relative path is resolved against the
.tex file's directory. The output is written even when a check fails, so it
can be inspected. The output may not be the blank form, the .tex or a link to
either, and when it exists it must be a regular file, never a directory or a
symbolic link; such a path is refused before anything is written. The output
is moved into place with one `rename`, which can never replace a directory,
and keeps the permissions of an output it replaces.
With a diff directory, none of the four artifacts may name the output, the
blank form or the .tex. A .tex reached through a symbolic link behaves like the
file itself.

Definitions of `\BlankForm` with different values are refused, with the values
listed, whether they use `\newcommand`, `\renewcommand`, `\providecommand` or
`\def`. The LaTeX commands can give the argument count explicitly as `[0]`.
A definition inside `\iffalse … \fi` counts too. A commented definition is ignored.
`result.unusedFields` names the skeleton's field macros that hold text but are
never referenced outside their definitions and comments. For example,
`\\FieldA` is a line break followed by the literal text “FieldA”. Only
`\\\FieldA` invokes the field after the break. The pixel checks compare against
the overlay, so they cannot detect text that never reached it.

`\at{x}{y}{size}{text}` places one line with the left end of its baseline at
(x, y). `\atbox{x}{y}{width}{size}{text}` does the same for a field of several
lines, wrapping within `width` bp. The skeleton refuses a blank-form path
containing `\ { } % # ^`, a control character or a line or paragraph separator, which TeX would misread.

### Characters TeX changes

TeX prints some characters differently from what was typed, without an error or
a line in its log:

| Typed | Printed | To print it as typed |
|---|---|---|
| `~` | a space | `\textasciitilde{}`, or the full-width `～` |
| `--`, `---` | – , — | `-{}-`, `-{}-{}-` |
| `"`, `'`, `` ` `` | ” , ’ , ‘ | `\textquotedbl{}`, `\textquotesingle{}`, `\textasciigrave{}` |
| several spaces | one space | `\ ` for each space |
| a space between CJK characters | nothing | `\ ` |
| `%` | nothing, and the rest of the line is a comment | `\%` |

`# $ & _ { }` need a backslash too, and `^` and `\` are `\textasciicircum{}` and
`\textbackslash{}`; typed bare, most of them stop the compile with an error.

## Forms with their own fields

A form that brings fields (an AcroForm) is filled by field name, without TeX:

```swift
for field in try FormFields.list(in: form) { print(field.name, field.kind, field.value, field.options) }
let result = try FormFields.fill(["person.name": ["王小明"], "agree": ["Yes"]], in: form, output: filledPDF)
print(result.clippedFields)
```

A value is a list of strings: one for most fields, several for a list that allows
it, none to clear a list. Checkboxes, radio buttons, dropdowns and lists take an
option's stored value or its label (refused when that means two different options), and `Off` unticks a checkbox or radio button.

Every object of the form is copied as described under [Page size](#page-size);
only the named fields change. Each gets its value and an appearance drawn with the
font, size, colour, alignment, border and background the form sets, and with a
font of this Mac for characters that font lacks, embedded in the file. The result
is read back before it is written: the named fields must hold the new values
and have an appearance, and everything else must be the same, object by object.

Refused, with nothing written: a name the form does not have, a value the field
does not take (not an option, too long, several lines in a field of one line), a
read-only, password, file or signature field or a push button, a character no
installed font has, an XFA form, an encrypted PDF and a signed one. Text that does
not fit its box is stored in full and reported in `clippedFields`.

In our macOS tests PDFKit drew text fields differently from the appearance stored in
the file: without the turn the form sets, and in another size when the form leaves the
size open. Other readers may show the same field differently; Preview was not checked.

The form's scripts are not run: totals are not recalculated and values are not
reformatted. Rich-text formatting of a filled field is dropped.

## What is checked

The five overlay checks of pdf-visual-diff-swift: nothing outside the typed
text changed, nothing of the original got lighter, typed text does not touch
printed ink, nothing printed was cropped, and all typed text reached the
output. Before stamping, originals that cannot be carried over faithfully are
refused: more than one page, a rotated page, or annotations (links, form
fields, comments), whose appearances stamping does not copy and a render of the
original does not show. After compiling, an overlay that draws outside its page
is refused, because no render shows that part. Two checks share the work:
ink up to one page beyond each edge is found pixel by pixel, and drawing
farther out is found by reading the overlay's content stream. The stream
check places every glyph by following the font's widths and the text state
(`Tc`, `Tw`, `Tz`, `Ts`, `TJ` displacements, fonts set by `Tf` or by an
ExtGState through `gs`, `q`/`Q`, form XObjects), and reports a box around a
glyph (the font's `/FontBBox`, or a box from one em before the pen to two after
it when the font gives none), a point of a painted path, an image corner or the
bounding box of a shading that lies more than 0.9 of a page beyond the page,
unless a clip keeps it within that reach. It is conservative: curve control
points count, and a clip is taken as its bounding box. An overlay whose drawing
cannot be placed, outside a clip within that reach, is refused as
unverifiable: text in a font without width data (only `/Widths` fonts and
Identity-H/V CID fonts are read; Type3 glyphs may draw anywhere and are never
placed), a shading without a bounding box, a form XObject that
cannot be read to the end (a cycle, nesting deeper than 16, more than 2000
distinct forms or 100000 form invocations), a resource name that does not
resolve, an operator whose operands cannot be read, or a content stream that
fails to parse. An overlay with
annotations (links, form fields) is refused too, since stamping drops them.

A character the overlay's fonts lack is refused too: the engine leaves it out
of the PDF with only a line in its log, where no pixel check can see it.

## Page size

- `.a4` (default): a near-A4 original (within 1.5 bp, for example a page
  whose producer rounded its size to a device grid) becomes exact
  A4 (210 × 297 mm) by keeping its top-left corner. Nothing is scaled; if the
  strip that would be removed contains ink, stamping is refused.
- `.original`: the original page size is kept.

The overlay page must have the output's size: A4 in page mode `.a4`, the
original's size in page mode `.original`. `FormSkeleton.generate` writes
`a4paper` for a near-A4 form and the form's own size otherwise.

Nothing is redrawn. The output page holds the original page's content streams
and resources byte for byte (decoded and deflated again; JPEG and JPEG 2000
data kept as it is), clipped to the original's crop box, followed by the
overlay as a form XObject. In page mode `.a4` only the page box changes,
keeping the original's top-left corner, so the original renders with exactly
the transform it had. A redraw through a CoreGraphics PDF context would
rewrite every coordinate, rounded, and change how fine lines and curves
render, which the threshold-free checks would rightly report.

## Requirements

- macOS 14 or later.
- A TeX engine for compiling overlays (default `xelatex`, looked up on PATH
  and in `/Library/TeX/texbin`). The skeleton uses `xeCJK` with `PingFang TC`,
  or `Heiti TC` on a Mac that has not downloaded PingFang; its comment shows how
  to name another installed font. A font that is not installed is reported by
  name (`FormFillError.fontNotFound`).

## Compiling overlays

The .tex is trusted input: TeX can read any file the user can, so fill only
overlays you wrote or reviewed. The engine runs with `-no-shell-escape`, gets
the source under a fixed name in a fresh temporary directory, and is stopped
after 120 seconds (`timeout:`, a positive number of seconds), together with
its process group and the descendants still attached to it. The temporary directory, which holds the typed text,
is readable by its owner only and is removed when `fill` returns; on a compile
error the end of the log is carried in the error instead.
`OverlayCompiler.discard(_:)` removes only a directory the compiler created in
the same process.

## Known limitations

- **Merged labels.** Labels are read with PDFKit. Labels printed on one baseline
  without a space between them are merged by PDFKit, which spreads their
  positions evenly; treat those skeleton positions as hints.
- **No overall time limit.** The compile has one, but reading the overlay's
  content stream and rendering the pages do not. The form budget bounds nesting
  and invocations, not the length of a content stream or the number of glyphs.
- **The 256 MB limit is not a memory limit.** It bounds the bodies written to the
  output. A stream is decoded completely before its size is checked, and the
  overlay's content is joined outside the limit, so memory use can peak higher.
- **Fonts without a usable `/FontBBox`.** A font that has none, and all vertical
  writing, gets a box based on the em; a `/FontBBox` that is present but too
  small is believed. A glyph drawing far outside that box is not noticed when it
  also lies more than a page beyond the page, where no render reaches.
- **A page barely larger than A4.** In page mode `.a4`, a page up to 0.01 bp larger
  than A4 loses a strip too narrow to change a pixel at the resolution the strip
  is checked at. Ink there is refused as a difference outside the overlay, not
  as ink in the removed strip.
- **Unbalanced `Q`.** An original with more `Q` than `q` is given the missing `q` in
  front. A viewer that ignores a surplus `Q` in the blank form would keep a
  transform that the filled form restores.
- **Unusual page trees.** `/Parent` entries are left out wherever they occur, not
  only in pages, and resources inherited over more than 64 levels are not found.
  The original page's transparency `/Group` also applies to the overlay; group
  colour spaces other than CMYK and `/K` groups are untested.
- **Missing characters are read from the engine's log.** Only one-line messages in
  the engine's English wording are recognized, and an unreadable log counts as
  no message.

## License

MIT
