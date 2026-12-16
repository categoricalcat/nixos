#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 6 ]]; then
  printf 'usage: %s <projection.jq> <upstream-preset> <upstream-bias> <overlay> <presets> <nix-presets>\n' "$0" >&2
  exit 2
fi

filter=$1
base=$2
bias=$3
overlay=$4
presets=$5
nix_presets=$6

jq -e --slurpfile base "$base" --slurpfile bias "$bias" '
  $base[0] as $source
  | .oai_settings as $settings
  | $settings.prompts == $source.prompts and ($settings.prompts | length) == 80
    and $settings.prompt_order == $source.prompt_order
    and $settings.extensions == $source.extensions
    and $settings.names_behavior == $source.names_behavior
    and $settings.bias_preset_selected == $source.bias_preset_selected
    and $settings.bias_presets[$source.bias_preset_selected] == $bias[0]
    and ($bias[0] | length) == 145
' "$overlay" >/dev/null

jq -e --slurpfile baseline "$nix_presets" '
  keys == ($baseline[0] | keys)
  and length == 7
  and .["Nix - cyrogen-vesper-31b-uncensored"] == .["Nix - paintedfantasy-v3-24b-uncensored"]
  and .["Nix - qwen3.5-9b"] == .["Nix - ornith-1.5-9b-uncensored"]
  and .["Nix - qwen4-35b-a3b"] == .["Nix - smaug-27b-uncensored"]
' "$presets" >/dev/null

names=$(jq -er 'keys[]' "$presets")
while IFS= read -r name; do
  actual=$(jq -er --arg name "$name" '.[$name]' "$presets")
  original=$(jq -er --arg name "$name" '.[$name]' "$nix_presets")
  jq -e --slurpfile base "$base" --slurpfile bias "$bias" --slurpfile original "$original" '
    $base[0] as $source
    | . as $merged
    | .prompts == $source.prompts and .prompt_order == $source.prompt_order
      and .extensions == $source.extensions
      and .bias_preset_selected == $source.bias_preset_selected
      and .bias_presets[$source.bias_preset_selected] == $bias[0]
      and ($original[0] | to_entries | all(.[]; $merged[.key] == .value))
      and ($original[0] | has("prompts") or has("prompt_order") or has("bias_presets") | not)
  ' "$actual" >/dev/null
done <<<"$names"

project() {
  jq -e --slurpfile base "$1" --slurpfile bias "$2" --argjson hasBias "$3" -f "$filter"
}

preset='{"prompts":[],"prompt_order":[],"bias_preset_selected":"Community","custom_exclude_body":"[max_tokens]","custom_url":"https://example.invalid","temperature":7,"names_behavior":-1}'
entries='[{"id":"one","text":"example","value":-100}]'
printf '%s\n' '{"oai_settings":{"names_behavior":1,"bias_preset_selected":"Local","bias_presets":{"Local":[],"Community":[{"text":"override","value":1}]}}}' |
  project <(printf '%s\n' "$preset") <(printf '%s\n' "$entries") true |
  jq -e '.preset == {prompts: [],prompt_order: [],bias_preset_selected: "Local",names_behavior: 1}
    and .biasSettings.bias_presets == {Local: [],Community: [{text: "override",value: 1}]}' >/dev/null

printf '{}\n' | project <(printf '%s\n' "$preset") /dev/null false |
  jq -e '.preset.bias_preset_selected == "Default (none)" and .biasSettings == {}' >/dev/null

for invalid in '' 'null' '[]' '{}' '{"prompts":[],"prompt_order":{}}' "$preset"$'\n{}'; do
  if printf '{}\n' | project <(printf '%s\n' "$invalid") /dev/null false >/dev/null 2>&1; then
    printf 'Accepted invalid community preset: %s\n' "$invalid" >&2
    exit 1
  fi
done

for invalid in '' 'null' '{}' '[{}]' '[{"text":"example","value":101}]' "$entries"$'\n[]'; do
  if printf '{}\n' | project <(printf '%s\n' "$preset") <(printf '%s\n' "$invalid") true >/dev/null 2>&1; then
    printf 'Accepted invalid community bias: %s\n' "$invalid" >&2
    exit 1
  fi
done
if printf '{}\n' | project <(printf '%s\n' '{"prompts":[],"prompt_order":[]}') <(printf '%s\n' "$entries") true >/dev/null 2>&1; then
  printf 'Accepted community bias without a selection name\n' >&2
  exit 1
fi
