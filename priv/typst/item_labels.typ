// Item labels, drawn by App.Operation.DrawLabels (#1224): a Letter sheet of 1 × 2⅝ in
// labels, three across and ten down, where Avery 5160 and 5520 put them: 0.5 in top and
// bottom, 3/16 in at the sides, 1/8 in between the columns. Each label's QR code is
// qr-N.svg, N counting labels from 0.
//
// `data` is the dictionary DrawStickers.draw/4 writes as data.json.

#let ink = rgb(17, 24, 39)
#let quiet = rgb(75, 85, 99)

// A longer code steps down a size, so 14 characters still fit beside the QR code.
#let code-size(code) = if code.len() <= 8 { 16pt } else if code.len() <= 11 { 12pt } else { 9.5pt }

#let item-label(label, n, team) = box(
  width: 2.625in,
  height: 1in,
  inset: (x: 0.12in, y: 0.1in),
  grid(
    columns: (0.8in, 1fr),
    column-gutter: 0.1in,
    align: horizon,
    image("qr-" + str(n) + ".svg", width: 0.8in),
    {
      set par(leading: 0.35em, spacing: 0.5em)
      text(size: code-size(label.code), weight: "bold", fill: ink, label.code)
      parbreak()
      text(size: 7pt, fill: quiet, team)
    },
  ),
)

#let labels(data) = {
  set page(paper: "us-letter", margin: (top: 0.5in, bottom: 0.5in, x: 3in / 16))
  set text(font: "Arimo")
  let cells = data.labels.enumerate().map(((n, label)) => item-label(label, n, data.team))
  grid(columns: (2.625in,) * 3, column-gutter: 1in / 8, row-gutter: 0pt, ..cells)
}
