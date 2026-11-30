#import "colors.typ": *

#let divider() = block(
  above: 1.5em,
  below: 1.5em,
  width: 100%,
  line(length: 100%, stroke: 0.25em + base03),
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

  // Body size is the rem that heading, code, and block metrics scale from.
  let body-size = 10pt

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
    size: body-size,
    fill: base05,
    // 0.8em above the baseline and 0.2em below, plus leading, is the baseline pitch.
    top-edge: 0.8em,
    bottom-edge: -0.2em,
    lang: lang,
    region: region,
  )

  // Force color emoji rendering for variation-selector glyphs that text fonts claim.
  show "⚠️": set text(font: "Noto Color Emoji")

  // Line box is 1em, leading 0.5em → line-height 1.5.
  // Paragraph spacing replaces leading, so 1.5em leaves the 1em Markdown margin.
  set par(leading: 0.5em, spacing: 1.5em)
  set block(spacing: 1.5em)
  set terms(spacing: 0pt)

  // Text starts at 2em. Item spacing keeps line-height and adds the 0.25em Markdown gap.
  set list(
    indent: 1em,
    body-indent: 0.5em,
    spacing: 0.75em,
    marker: text(fill: base08)[•],
  )
  set enum(
    indent: 1em,
    body-indent: 0.5em,
    spacing: 0.75em,
    numbering: n => text(fill: base09, weight: "bold")[#n.],
  )
  show terms.item: it => block(above: 1.5em, below: 1.5em)[
    #text(weight: "bold", style: "italic", it.term)
    #block(inset: (x: 1em), above: 0.25em, below: 0pt, it.description)
  ]

  // Scale 2 / 1.5 / 1.25 / 1 / 0.875 / 0.85, line-height 1.25.
  // Above is 2em so it wins collapse against the 1.5em paragraph spacing and
  // leaves Markdown's 1.5em heading margin. Below is the 1em heading margin.
  // h1 and h2 get 0.3em of padding and a 1px bottom rule.
  show heading: it => {
    let scale = (2.0, 1.5, 1.25, 1.0, 0.875, 0.85).at(calc.min(it.level, 6) - 1)
    let fill = (base0D, base0E, base06, base09, base06, base04).at(
      calc.min(it.level, 6) - 1,
    )
    let size = body-size * scale
    set text(size: size, fill: fill, weight: "bold")
    set par(leading: 0.25 * size)
    block(
      above: 2 * body-size,
      below: body-size,
      sticky: true,
      width: 100%,
      inset: (bottom: if it.level <= 2 { 0.3 * size } else { 0pt }),
      stroke: if it.level <= 2 { (bottom: 0.75pt + base03) } else { none },
      {
        if it.numbering != none {
          context counter(heading).display(it.numbering)
          h(0.3em)
        }
        it.body
      },
    )
  }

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

  // 0.4em × 0.2em of the 85% code size. Radius is GitHub's 6px.
  show raw.where(block: false): it => box(
    fill: base02,
    inset: (x: 0.34em, y: 0.17em),
    radius: 0.375em,
    text(size: 0.85em, fill: base0B, it),
  )
  show raw.where(block: true): it => block(
    above: 1.5em,
    below: 1.5em,
    width: 100%,
    fill: base01,
    stroke: 0.5pt + base03,
    inset: 1em,
    radius: 0.375em,
  )[
    #set text(size: 0.85em, fill: base0B)
    // Raw lines advance by their frame height. 1.45em is the Markdown code line-height.
    #show raw.line: line => box(
      height: 1.45em,
      align(horizon + left, line.body),
    )
    #it
  ]

  show quote.where(block: true): it => block(
    above: 1.5em,
    below: 1.5em,
    width: 100%,
    fill: base01,
    stroke: (left: 0.25em + base0C),
    inset: (x: 1em, y: 0pt),
    radius: (right: 3pt),
    it.body,
  )

  show figure.where(kind: table): set block(breakable: true)
  show figure.where(kind: table): set figure.caption(position: top)
  show figure.where(kind: table): set align(left)
  show figure.where(kind: image): set figure.caption(position: bottom)

  set table(
    align: left,
    // GitHub cells are 13px × 6px; the rule is 1px.
    inset: (x: 0.8125em, y: 0.375em),
    stroke: 0.75pt + base03,
    fill: (_, y) => if y == 0 { base01 } else if calc.even(y) { base00 } else {
      base01
    },
  )
  show table.cell: set align(left)
  show table.cell: it => block(breakable: false, it)
  show table.cell.where(y: 0): set text(fill: base0D, weight: "bold")

  if title != none {
    let meta = if authors != none and authors != () {
      if date != none {
        text(fill: base06)[#authors.join(", ") · #text(fill: base09)[#date]]
      } else {
        text(fill: base06)[#authors.join(", ")]
      }
    } else if date != none {
      text(fill: base09, date)
    } else {
      none
    }
    block(
      width: 100%,
      below: 1.5 * body-size,
      inset: (bottom: 0.6 * body-size),
      stroke: (bottom: 0.75pt + base03),
      stack(
        spacing: 1.4 * body-size,
        text(fill: base0D, size: 2 * body-size, weight: "bold", title),
        ..if subtitle != none {
          (
            text(
              fill: base0E,
              size: 1.25 * body-size,
              weight: "bold",
              subtitle,
            ),
          )
        } else { () },
        ..if meta != none { (meta,) } else { () },
      ),
    )
  }

  body
}
