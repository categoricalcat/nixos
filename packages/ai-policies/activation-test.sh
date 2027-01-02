#!/usr/bin/env bash
set -euo pipefail
: "${NIX_BUILD_TOP:?sandbox only}" "${generation:?}" "${orchestratorGeneration:?}" "${legacyFiles:?}" "${activate:?}"

fresh_home() {
  HOME=$(mktemp -d "$NIX_BUILD_TOP/home.XXXXXX")
  export HOME
}

check_copies() {
  local gen=${1:-$generation} rel
  while IFS= read -r rel; do
    [[ ! -L $HOME/$rel && $(stat -c %a "$HOME/$rel") == 444 ]]
    cmp "$gen/home-files/$rel" "$HOME/$rel"
  done <"$gen/ai-policy-paths"
}

expect_conflict() {
  local message
  if message=$("$activate" "$@" 2>&1); then
    echo "unexpectedly replaced an unowned policy" >&2
    exit 1
  fi
  [[ $message == *'verify ownership'* ]]
}

fresh_home
DRY_RUN=1 "$activate" "$generation" >/dev/null
[[ ! -e $HOME/.cursor ]]
"$activate" "$generation"
check_copies
"$activate" "$generation" "$generation"
check_copies
rule=$HOME/.cursor/rules/etiquette.mdc
chmod u+w "$rule"
printf 'local edit' >"$rule"
chmod 0444 "$rule"
expect_conflict "$generation" "$generation"
[[ $(<"$rule") == 'local edit' && ! -e $rule.bkp ]]

fresh_home
mkdir -p "$HOME/.gemini"
printf 'user file' >"$HOME/.gemini/GEMINI.md"
expect_conflict "$generation"
[[ $(<"$HOME/.gemini/GEMINI.md") == 'user file' && ! -e $HOME/.cursor ]]

# Empty 0-byte runner placeholders (e.g. ~/.gemini/GEMINI.md) are replaced cleanly without backups.
fresh_home
mkdir -p "$HOME/.gemini"
: >"$HOME/.gemini/GEMINI.md"
DRY_RUN=1 "$activate" "$generation" >/dev/null
[[ -f $HOME/.gemini/GEMINI.md && ! -s $HOME/.gemini/GEMINI.md && ! -e $HOME/.cursor ]]
"$activate" "$generation"
check_copies
[[ ! -e $HOME/.gemini/GEMINI.md.bkp ]]

# Owned 0444 files already byte-identical to the target generation (e.g. left behind
# after a rollback to a pre-manifest generation) are adopted cleanly without backups.
fresh_home
install -Dm0444 "$generation/home-files/.gemini/GEMINI.md" "$HOME/.gemini/GEMINI.md"
install -Dm0444 "$generation/home-files/.grok/AGENTS.md" "$HOME/.grok/AGENTS.md"
DRY_RUN=1 "$activate" "$generation" >/dev/null
[[ ! -e $HOME/.cursor ]]
"$activate" "$generation"
check_copies
[[ ! -e $HOME/.gemini/GEMINI.md.bkp && ! -e $HOME/.grok/AGENTS.md.bkp ]]

fresh_home
ln -s "$NIX_BUILD_TOP" "$HOME/.cursor"
expect_conflict "$generation"
[[ -L $HOME/.cursor ]]

fresh_home
legacy=$NIX_BUILD_TOP/legacy
mkdir "$legacy"
ln -s "$legacyFiles" "$legacy/home-files"
shopt -s dotglob globstar
for file in "$legacyFiles"/**/*; do
  if [[ -f $file ]]; then
    install -Dm0444 "$file" "$HOME/${file#"$legacyFiles"/}"
  fi
done
backup=$HOME/.cursor/rules/etiquette.mdc.bkp
printf 'existing backup' >"$backup"
edited=$HOME/.agents/rules/code-quality.md
chmod u+w "$edited"
printf 'keep retired edit' >"$edited"
printf 'extra' >"$HOME/.opencode/skills/nixos/custom.md"
"$activate" "$generation" "$legacy"
check_copies
[[ $(<"$backup") == 'existing backup' && $(<"$edited") == 'keep retired edit' ]]
[[ $(<"$HOME/.opencode/skills/nixos/custom.md") == extra ]]
cmp "$legacyFiles/.opencode/skills/foreign/SKILL.md" "$HOME/.opencode/skills/foreign/SKILL.md"
for rel in .gemini/config/rules/etiquette.md .opencode/skills/nixos/SKILL.md .config/opencode/AGENTS.md .dsh/AGENTS.md; do
  [[ ! -e $HOME/$rel && ! -L $HOME/$rel ]]
done

# Manifest-based retirement (orchestrator -> client), preserving unrelated skills and foreign symlinks.
fresh_home
"$activate" "$orchestratorGeneration"
check_copies "$orchestratorGeneration"
mkdir -p "$HOME/.opencode/skills/custom-skill"
printf 'unrelated skill' >"$HOME/.opencode/skills/custom-skill/SKILL.md"
ln -sfn "$NIX_BUILD_TOP/outside-target" "$HOME/.dsh/AGENTS.md"
"$activate" "$generation" "$orchestratorGeneration"
check_copies "$generation"
[[ $(<"$HOME/.opencode/skills/custom-skill/SKILL.md") == 'unrelated skill' ]]
[[ -L $HOME/.dsh/AGENTS.md && $(readlink "$HOME/.dsh/AGENTS.md") == "$NIX_BUILD_TOP/outside-target" ]]
for rel in .config/opencode/AGENTS.md .opencode/skills/nixos/SKILL.md .opencode/skills/etiquette/SKILL.md; do
  [[ ! -e $HOME/$rel && ! -L $HOME/$rel ]]
done
# Aborted HM activation symlinks (live or GC'd, from an intermediate
# home-manager-files store path) recover cleanly without backups, while non-HM
# or wrong-path store links still fail ownership checks.
fresh_home
aborted_store_dir=$(dirname "$(realpath -e "$generation/home-files")")
live_aborted_hm_files=$(realpath -e "$orchestratorGeneration/home-files")
dangling_aborted_hm_files="$aborted_store_dir/00000000000000000000000000000000-home-manager-files"
mkdir -p "$HOME/.agents/skills/fp-check/references"
ln -sfn "$live_aborted_hm_files/.agents/skills/fp-check/references/category-theory.md" \
  "$HOME/.agents/skills/fp-check/references/category-theory.md"
ln -sfn "$dangling_aborted_hm_files/.agents/skills/fp-check/references/haskell.md" \
  "$HOME/.agents/skills/fp-check/references/haskell.md"
DRY_RUN=1 "$activate" "$generation" "$generation" >/dev/null
[[ -L $HOME/.agents/skills/fp-check/references/category-theory.md ]]
[[ -L $HOME/.agents/skills/fp-check/references/haskell.md ]]
"$activate" "$generation" "$generation"
check_copies
[[ ! -e $HOME/.agents/skills/fp-check/references/category-theory.md.bkp ]]
[[ ! -e $HOME/.agents/skills/fp-check/references/haskell.md.bkp ]]

fresh_home
mkdir -p "$HOME/.agents/skills/fp-check/references"
ln -sfn "$live_aborted_hm_files/.agents/skills/fp-check/references/haskell.md" \
  "$HOME/.agents/skills/fp-check/references/category-theory.md"
expect_conflict "$generation" "$generation"
[[ -L $HOME/.agents/skills/fp-check/references/category-theory.md ]]

fresh_home
mkdir -p "$HOME/.agents/skills/fp-check/references"
ln -sfn "$aborted_store_dir/00000000000000000000000000000000-other-derivation/.agents/skills/fp-check/references/category-theory.md" \
  "$HOME/.agents/skills/fp-check/references/category-theory.md"
expect_conflict "$generation" "$generation"
[[ -L $HOME/.agents/skills/fp-check/references/category-theory.md ]]

echo "Policy lifecycle: dry run, install, repeat, conflicts, legacy upgrade, manifest retirement, aborted-link recovery passed"
