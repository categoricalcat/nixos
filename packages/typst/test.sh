#!/usr/bin/env bash
set -euo pipefail

render_bin="$1"
workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT

# Noto Color Emoji is embedded as a Type 3 face named NotoColorEmoji, with no
# subset prefix. Maple faces keep the ABCDEF+MapleMono-NF-CN- form.
font_names() {
  local pdf="$1" line header=1
  while IFS= read -r line; do
    if [[ $header -eq 1 ]]; then
      if [[ $line == --* ]]; then
        header=0
      fi
      continue
    fi
    [[ -n $line ]] || continue
    printf '%s\n' "${line%%[[:space:]]*}"
  done < <(pdffonts "$pdf")
}

assert_allowed_fonts() {
  local pdf="$1" names name
  names=$(font_names "$pdf")
  if [[ -z $names ]]; then
    printf 'no embedded fonts in %s\n' "$pdf" >&2
    return 1
  fi
  while IFS= read -r name; do
    case "$name" in
    *MapleMono-NF-CN-* | *NotoColorEmoji*) ;;
    *)
      printf 'unexpected font %s in %s:\n%s\n' "$name" "$pdf" "$names" >&2
      return 1
      ;;
    esac
  done <<<"$names"
}

require_font() {
  local pdf="$1" needle="$2" names
  names=$(font_names "$pdf")
  if ! grep -Fq -- "$needle" <<<"$names"; then
    printf 'missing font %s in %s:\n%s\n' "$needle" "$pdf" "$names" >&2
    return 1
  fi
}

assert_pdf() {
  local pdf="$1"
  local text_file="${pdf%.pdf}.txt"
  shift

  test -s "$pdf"
  assert_allowed_fonts "$pdf"
  require_font "$pdf" "MapleMono-NF-CN"
  pdftotext -enc UTF-8 "$pdf" "$text_file"
  local expected
  for expected in "$@"; do
    grep -Fq -- "$expected" "$text_file"
  done
}

assert_emoji() {
  local pdf="$1"
  local text_file="${pdf%.pdf}.txt"
  shift
  local expected missing=()
  require_font "$pdf" "NotoColorEmoji"
  for expected in "$@"; do
    if ! grep -Fq -- "$expected" "$text_file"; then
      missing+=("$expected")
    fi
  done
  if [[ ${#missing[@]} -eq 0 ]]; then
    return 0
  fi
  printf 'pdftotext missed emoji in %s:' "$pdf" >&2
  printf ' %s' "${missing[@]}" >&2
  printf '\n' >&2
  return 1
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

Sinal 🅰️ e `🅰️`.
EOF

"$render_bin" "$workdir/receita.md"
assert_pdf \
  "$workdir/receita.pdf" \
  "Sopa de Macarrão de Carne de Sichuan" \
  "牛肉面" \
  "5. Serviço" \
  "caldo" \
  "Confirmado"
assert_emoji \
  "$workdir/receita.pdf" \
  "✅" \
  "➖" \
  "🅰️"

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
assert_emoji "$workdir/custom.pdf" "✅"

printf '# Stdin test\n\nOlá mundo 世界\n' | "$render_bin" - -o "$workdir/stdin.pdf"
assert_pdf "$workdir/stdin.pdf" "Olá mundo 世界"

cat >"$workdir/foreign.typ" <<'EOF'
#set text(font: "Libertinus Serif", fallback: false)
Foreign face.
EOF
"$render_bin" "$workdir/foreign.typ" -o "$workdir/foreign.pdf"
if assert_allowed_fonts "$workdir/foreign.pdf"; then
  printf 'non-allowed face was accepted in %s\n' "$workdir/foreign.pdf" >&2
  exit 1
fi

echo "All typst-render checks passed."
