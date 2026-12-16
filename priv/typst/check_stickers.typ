// Checklist stickers, drawn by App.Operation.DrawStickers (#407): Letter sheets of 2 × 4 in
// labels, two across and five down, where Avery 5163 puts them: 0.5 in top and bottom,
// 5/32 in at the sides, 3/16 in between the columns. Each label's QR code is qr-N.svg,
// N counting labels from 0 across every sheet.
//
// `data` is the dictionary DrawStickers.draw/4 writes as data.json.

#let ink = rgb(17, 24, 39)
#let quiet = rgb(75, 85, 99)

#let sticker(label, n, team) = box(
  width: 4in,
  height: 2in,
  inset: (x: 0.2in, y: 0.2in),
  grid(
    columns: (1.6in, 1fr),
    column-gutter: 0.18in,
    align: horizon,
    image("qr-" + str(n) + ".svg", width: 1.6in),
    {
      set par(leading: 0.4em, spacing: 0.6em)
      text(size: 15pt, weight: "bold", fill: ink, label.name)
      parbreak()
      text(size: 10pt, fill: ink, "Scan to check it")
      parbreak()
      text(size: 7.5pt, fill: quiet, team)
    },
  ),
)

#let sheets(data) = {
  set page(paper: "us-letter", margin: (top: 0.5in, bottom: 0.5in, x: 5in / 32))
  set text(font: "Arimo")
  // "SAR Duty" never breaks, so "Duty" never sits alone.
  show "SAR Duty": box
  let n = 0
  for (i, sheet) in data.sheets.enumerate() {
    if i > 0 { pagebreak() }
    let cells = ()
    for label in sheet {
      cells.push(sticker(label, n, data.team))
      n += 1
    }
    grid(columns: (4in, 4in), column-gutter: 3in / 16, row-gutter: 0pt, ..cells)
  }
}
