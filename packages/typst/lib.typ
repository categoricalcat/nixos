#import "colors.typ": *

#let divider() = block(
  above: 1.2em,
  below: 1.2em,
  width: 100%,
  line(length: 100%, stroke: 0.75pt + base03),
)

#let content-to-string(content) = {
  if type(content) == str {
    content
  } else if content.has("text") {
    content.text
  } else if content.has("children") {
    content.children.map(content-to-string).join("")
  } else if content.has("body") {
    content-to-string(content.body)
  } else if content == [ ] {
    " "
  } else {
    ""
  }
}

#let yimoka(
  title: none,
  subtitle: none,
  authors: (),
  date: none,
  paper: "a4",
  lang: "pt",
  region: "BR",
  body,
) = {
  if title != none {
    set document(title: content-to-string(title))
  }
  if authors != none and authors != () {
    set document(
      author: authors.map(a => content-to-string(a)).join(", "),
    )
  }

  set page(
    paper: paper,
    margin: (x: 60pt, y: 60pt),
    fill: base00,
    footer: context [
      #set text(size: 8.5pt, fill: base04)
      #h(1fr)
      #counter(page).display("1 / 1", both: true)
    ],
  )

  set text(
    font: (
      "Maple Mono NF",
      "Noto Sans",
      "Noto Sans CJK SC",
      "Noto Color Emoji",
    ),
    size: 10pt,
    fill: base05,
    lang: lang,
    region: region,
  )

  // Force color emoji rendering for variation-selector glyphs that text fonts claim.
  show "⚠️": set text(font: "Noto Color Emoji")

  set par(leading: 0.65em)
  set terms(hanging-indent: 1.5em)

  set list(marker: text(fill: base08)[•])
  set enum(numbering: n => text(fill: base09, weight: "bold")[#n.])

  show heading: set block(sticky: true)
  show heading.where(level: 1): set text(
    fill: base0D,
    size: 1.45em,
    weight: "bold",
  )
  show heading.where(level: 2): set text(
    fill: base0E,
    size: 1.2em,
    weight: "bold",
  )
  show heading.where(level: 3): set text(
    fill: base06,
    size: 1.05em,
    weight: "bold",
  )
  show heading.where(level: 4): set text(
    fill: base09,
    size: 1em,
    weight: "bold",
  )

  show strong: set text(fill: base0A)
  show emph: set text(fill: base0E)

  show link: it => {
    set text(fill: base0C)
    if type(it.dest) == str and it.body == [#it.dest] {
      let wrapped = it.dest.replace(
        regex("([^/:])([/-])"),
        m => m.captures.at(0) + m.captures.at(1) + "\u{200B}",
      )
      if wrapped != it.dest {
        link(it.dest, wrapped)
      } else {
        it
      }
    } else {
      it
    }
  }

  show raw.where(block: false): it => box(
    fill: base02,
    inset: (x: 3pt, y: 1.5pt),
    outset: (y: 1pt),
    radius: 2pt,
    text(fill: base0B, it),
  )
  show raw.where(block: true): it => block(
    above: 1.2em,
    below: 1.2em,
    width: 100%,
    fill: base01,
    stroke: 0.5pt + base03,
    inset: 10pt,
    radius: 3pt,
    text(fill: base0B, it),
  )

  show quote.where(block: true): it => block(
    above: 1.2em,
    below: 1.2em,
    width: 100%,
    fill: base01,
    stroke: (left: 2.5pt + base0C),
    inset: (x: 12pt, y: 9pt),
    radius: (right: 3pt),
    it.body,
  )

  show figure.where(kind: table): set block(breakable: true)
  show figure.where(kind: table): set figure.caption(position: top)
  show figure.where(kind: table): set align(left)
  show figure.where(kind: image): set figure.caption(position: bottom)

  set table(
    align: left,
    inset: 6pt,
    stroke: 0.5pt + base03,
    fill: (_, y) => if y == 0 { base01 } else if calc.even(y) { base00 } else {
      base01
    },
  )
  show table: set text(size: 9pt)
  show table.cell: set align(left)
  show table.cell: it => block(breakable: false, it)
  show table.cell.where(y: 0): set text(fill: base0D, weight: "bold")

  if title != none {
    block(width: 100%, below: 1.2em)[
      #text(fill: base0D, size: 1.7em, weight: "bold")[#title]
      #if subtitle != none {
        linebreak()
        text(fill: base0E, size: 1.15em, weight: "bold")[#subtitle]
      }
      #if authors != none and authors != () {
        linebreak()
        text(fill: base06, size: 0.95em)[#authors.join(", ")]
      }
      #if date != none {
        if authors != none and authors != () { [ · ] } else { linebreak() }
        text(fill: base09, size: 0.95em)[#date]
      }
      #divider()
    ]
  }

  body
}
