#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: typst-render [OPTIONS] <input.md|input.typ|-> [output.pdf]

Render Markdown or Typst to a PDF using Maple Mono NF CN and the Yimoka palette.

Options:
  -o, --output <file>   Output PDF path (default: <input>.pdf, or output.pdf for stdin)
  -f, --from <md|typ>   Force input format (default: inferred from extension, or md for stdin)
      --paper <size>    Typst page size (default: a4)
  -h, --help            Show this help message
EOF
}

output=""
format=""
paper="a4"
positional=()

while [ "$#" -gt 0 ]; do
  case "$1" in
  -h | --help)
    usage
    exit 0
    ;;
  -o | --output)
    if [ "$#" -lt 2 ]; then
      echo "typst-render: missing argument for $1" >&2
      exit 2
    fi
    output="$2"
    shift 2
    ;;
  -f | --from)
    if [ "$#" -lt 2 ]; then
      echo "typst-render: missing argument for $1" >&2
      exit 2
    fi
    format="$2"
    shift 2
    ;;
  --paper)
    if [ "$#" -lt 2 ]; then
      echo "typst-render: missing argument for $1" >&2
      exit 2
    fi
    paper="$2"
    shift 2
    ;;
  --)
    shift
    while [ "$#" -gt 0 ]; do
      positional+=("$1")
      shift
    done
    ;;
  -*)
    if [ "$1" = "-" ]; then
      positional+=("-")
      shift
    else
      echo "typst-render: unknown option: $1" >&2
      usage >&2
      exit 2
    fi
    ;;
  *)
    positional+=("$1")
    shift
    ;;
  esac
done

if [ "${#positional[@]}" -lt 1 ] || [ "${#positional[@]}" -gt 2 ]; then
  usage >&2
  exit 2
fi

input="${positional[0]}"
if [ "${#positional[@]}" -eq 2 ]; then
  if [ "$output" != "" ]; then
    echo "typst-render: output specified both via flag and positional argument" >&2
    exit 2
  fi
  output="${positional[1]}"
fi

if [ "$input" = "-" ]; then
  root_dir="$PWD"
  if [ "$format" = "" ]; then
    format="md"
  fi
  if [ "$output" = "" ]; then
    output="output.pdf"
  fi
else
  if [ ! -r "$input" ]; then
    echo "typst-render: input file not readable: $input" >&2
    exit 1
  fi
  root_dir=$(dirname -- "$input")
  if [ "$format" = "" ]; then
    case "${input,,}" in
    *.md | *.markdown) format="md" ;;
    *.typ) format="typ" ;;
    *)
      echo "typst-render: cannot infer format from '$input' (use --from md|typ)" >&2
      exit 2
      ;;
    esac
  fi
  if [ "$output" = "" ]; then
    output="${input%.*}.pdf"
  fi
fi

export TYPST_FONT_PATHS="@fontPaths@"
export TYPST_PACKAGE_PATH="@packagePath@"

compile_stdin() {
  typst compile \
    --ignore-system-fonts \
    --root "$root_dir" \
    - "$output"
}

case "$format" in
md | markdown)
  pandoc "$input" \
    -f gfm+smart \
    -t typst \
    --template "@pandocTemplate@" \
    -V "paper=$paper" | compile_stdin
  ;;
typ | typst)
  if [ "$input" != "-" ] && grep -qE '^[[:space:]]*#(set[[:space:]]+page|import[[:space:]]+"@local/yimoka)' "$input"; then
    typst compile \
      --ignore-system-fonts \
      --root "$root_dir" \
      "$input" "$output"
  else
    {
      printf '#import "@local/yimoka:0.1.0": yimoka, divider\n'
      printf '#show: yimoka.with(paper: "%s")\n' "$paper"
      cat -- "$input"
    } | compile_stdin
  fi
  ;;
*)
  echo "typst-render: unsupported format: $format (expected md or typ)" >&2
  exit 2
  ;;
esac
