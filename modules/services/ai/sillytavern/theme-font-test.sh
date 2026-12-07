#!/usr/bin/env bash
# Splice tests against the evaluated Nix CSS block.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  printf 'usage: %s <theme-font-bin> <block.css>\n' "$0" >&2
  exit 2
fi

bin="$1"
block="$2"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

css="${work_dir}/_css/user.css"
custom="${work_dir}/custom.css"
expected="${work_dir}/expected.css"
old_block="${work_dir}/old-block.css"

assert_rendered() {
  cat "$block" "$custom" >"$expected"
  diff -u "$expected" "$css"
}

printf '/* Put custom styles here. */\n' >"$custom"
"$bin" "$css" "$block"
[ "$(stat -c '%a' "${work_dir}/_css")" = "700" ]
[ "$(stat -c '%a' "$css")" = "600" ]
assert_rendered

awk '
  NR == 1 { print }
  { end = $0 }
  END { print "@font-face { font-family: \"Old\"; }"; print end }
' "$block" >"$old_block"
printf 'body { color: red; }\n\np { margin: 0; }\n' >>"$custom"
cat "$old_block" "$custom" "$block" "$old_block" >"$css"
"$bin" "$css" "$block"
assert_rendered

"$bin" "$css" "$block"
assert_rendered

{
  IFS= read -r start <"$block"
  printf '%s\n' "$start"
  cat "$custom"
} >"$expected"
cp "$expected" "$css"
if "$bin" "$css" "$block" 2>/dev/null; then
  printf 'FAIL: accepted an unterminated theme block\n' >&2
  exit 1
fi
diff -u "$expected" "$css"
