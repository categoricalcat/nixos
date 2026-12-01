#!/usr/bin/env bash
set -euo pipefail

render_bin="$1"
workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT

assert_pdf() {
  local pdf="$1"
  local text_file="${pdf%.pdf}.txt"
  local font_lines
  shift

  test -s "$pdf"
  font_lines=$(pdffonts "$pdf" | grep -E '^[A-Z]{6}\+')
  if grep -Fvq '+MapleMono-NF-CN-' <<<"$font_lines"; then
    printf 'unexpected non-Maple font in %s:\n%s\n' "$pdf" "$font_lines" >&2
    return 1
  fi
  pdftotext "$pdf" "$text_file"
  for expected in "$@"; do
    grep -Fq "$expected" "$text_file"
  done
}

cat >"$workdir/receita.md" <<'EOF'
---
title: Sopa de Macarrão de Carne de Sichuan (四川)
subtitle: Niurou mian (牛肉面) — estilo mala (麻辣)
date: 29/11/2026
---

1. [Sobre o prato](#1-sobre-o-prato)
2. [Anexo B](#8-anexo-b-fontes-consultadas)

# Receita Yimoka

## 1. Sobre o prato

O *niurou mian* (牛肉面, *niúròu miàn*) combina **má** (麻), **là** (辣), [Yimoka](https://example.com) e `Zanthoxylum`.

- Marcador primário
- Superfície secundária

> Para **4–6 porções**. O líquido do brasier vira o caldo.

```typst
#let caldo = "mala"
```

---

### 2. Base aromática

#### 3. Cozimento

##### 4. Montagem

###### 5. Serviço

## 8. Anexo B: Fontes consultadas

| # | Afirmação | Veredito | Fonte |
|---|-----------|----------|-------|
| 1 | Perna bovina com osso | ✅ Confirmado | https://blog.themalamarket.com/sichuan-red-braised-beef-noodle-soup-hong-shao-niu-rou-mian-using-the-instant-pot-or-not/ |
| 2 | Pimenta de Sichuan | ⚠️ Corrigido | `Zanthoxylum` |
| 3 | Cachaça | ➖ Matiz | — |
EOF

"$render_bin" "$workdir/receita.md"
assert_pdf \
  "$workdir/receita.pdf" \
  "Sopa de Macarrão de Carne de Sichuan" \
  "牛肉面" \
  "5. Serviço" \
  "caldo" \
  "Confirmado"

cat >"$workdir/receita.typ" <<'EOF'
= SOPA DE MACARRÃO DE CARNE DE SICHUAN (四川, #emph[Sìchuān])
#divider()
#quote(block: true)[
  Para #strong[4--6 porções]. (#emph[hóngshāo]\; \"brasier vermelho\")
]
#figure(
  align(center)[#table(
    columns: 3,
    table.header([\#], [Veredito], [URL],),
    table.hline(),
    [1], [✅ Confirmado], [#link("https://en.wikipedia.org/wiki/Lanzhou_beef_noodles")],
  )],
  kind: table,
)
#pagebreak()
== SEGUNDA PÁGINA
Rodapé multipágina.
EOF

"$render_bin" "$workdir/receita.typ" -o "$workdir/custom.pdf"
assert_pdf \
  "$workdir/custom.pdf" \
  "SOPA DE MACARRÃO" \
  "Confirmado" \
  "SEGUNDA PÁGINA" \
  "1 / 2" \
  "2 / 2"

printf '# Stdin test\n\nOlá mundo 世界\n' | "$render_bin" - -o "$workdir/stdin.pdf"
assert_pdf "$workdir/stdin.pdf" "Olá mundo 世界"

echo "All typst-render checks passed."
