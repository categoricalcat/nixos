#!/usr/bin/env bash
set -euo pipefail

render_bin="$1"
workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT

cat >"$workdir/receita.md" <<'EOF'
---
title: Sopa de Macarrão de Carne de Sichuan (四川)
subtitle: Niurou mian (牛肉面) — estilo mala (麻辣)
date: 29/11/2026
---

1. [Sobre o prato](#1-sobre-o-prato)
2. [Anexo B](#8-anexo-b-fontes-consultadas)

## 1. Sobre o prato

O *niurou mian* (牛肉面, *niúròu miàn*) combina **má** (麻) e **là** (辣).

> Para **4–6 porções**. O líquido do brasier vira o caldo.

---

## 8. Anexo B: Fontes consultadas

| # | Afirmação | Veredito | Fonte |
|---|-----------|----------|-------|
| 1 | Perna bovina com osso | ✅ Confirmado | https://blog.themalamarket.com/sichuan-red-braised-beef-noodle-soup-hong-shao-niu-rou-mian-using-the-instant-pot-or-not/ |
| 2 | Pimenta de Sichuan | ⚠️ Corrigido | `Zanthoxylum` |
| 3 | Cachaça | ➖ Matiz | — |
EOF

"$render_bin" "$workdir/receita.md"
test -s "$workdir/receita.pdf"
pdftotext "$workdir/receita.pdf" "$workdir/md.txt"
grep -q "Sopa de Macarrão de Carne de Sichuan" "$workdir/md.txt"
grep -q "牛肉面" "$workdir/md.txt"
grep -q "Confirmado" "$workdir/md.txt"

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
EOF

"$render_bin" "$workdir/receita.typ" -o "$workdir/custom.pdf"
test -s "$workdir/custom.pdf"
pdftotext "$workdir/custom.pdf" "$workdir/typ.txt"
grep -q "SOPA DE MACARRÃO" "$workdir/typ.txt"
grep -q "Confirmado" "$workdir/typ.txt"

printf '# Stdin test\n\nOlá mundo 世界\n' | "$render_bin" - -o "$workdir/stdin.pdf"
test -s "$workdir/stdin.pdf"
pdftotext "$workdir/stdin.pdf" "$workdir/stdin.txt"
grep -q "Olá mundo 世界" "$workdir/stdin.txt"

echo "All typst-render checks passed."
