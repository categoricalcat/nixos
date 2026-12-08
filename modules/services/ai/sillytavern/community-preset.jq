def single($documents; $expected; $label):
  if (($documents | length) != 1) or (($documents[0] | type) != $expected)
  then error($label + " must contain exactly one JSON " + $expected)
  else $documents[0]
  end;

def nonempty_string:
  type == "string" and length > 0;

# These are the community-owned keys supported by both SillyTavern's
# settings loader and preset application. Model tuning and transport stay Nix-owned.
def project:
  [
    "assistant_impersonation", "assistant_prefill", "continue_nudge_prompt",
    "continue_postfix", "continue_prefill", "enable_web_search", "extensions",
    "function_calling", "group_nudge_prompt", "impersonation_prompt",
    "inline_image_quality", "n", "names_behavior", "new_chat_prompt",
    "new_example_chat_prompt", "new_group_chat_prompt", "personality_format",
    "prompt_order", "prompts", "request_image_aspect_ratio", "request_image_resolution",
    "request_images", "scenario_format", "seed", "send_if_empty",
    "squash_system_messages", "use_sysprompt", "verbosity", "wi_format"
  ] as $keys
  | with_entries(select(.key as $key | ($keys | index($key)) != null and .value != null));

def built_in_bias:
  . == "Default (none)" or . == "Anti-bond";

def valid_bias_entry:
  type == "object"
    and (.text | nonempty_string)
    and (.value | type == "number" and . >= -100 and . <= 100)
    and (.id == null or (.id | nonempty_string));

single($base; "object"; "community preset") as $preset
| if ($preset.prompts | type) != "array" or ($preset.prompt_order | type) != "array"
  then error("community preset must provide prompts and prompt_order arrays")
  else .
  end
| ($preset.bias_preset_selected // "") as $name
| (.oai_settings // {}) as $nix
| (if $hasBias then single($bias; "array"; "community bias") else [] end) as $entries
| ((
    if $hasBias then
      if ($name | nonempty_string | not) or ($name | built_in_bias) then
        error("community bias requires a nonempty, non-builtin bias_preset_selected")
      elif all($entries[]; valid_bias_entry) | not then
        error("invalid community bias entry")
      else
        {($name): $entries}
      end
    else {}
    end
  ) + ($nix.bias_presets // {})) as $presets
| def selectable($key):
    ($key | nonempty_string) and (($key | built_in_bias) or ($presets[$key] | type == "array"));
  ($nix.bias_preset_selected // (if selectable($name) then $name else "Default (none)" end)) as $selected
| if selectable($selected) | not then
    error("Nix bias_preset_selected has no declared or built-in bias preset")
  else
    {
      preset: (($preset | project) + ($nix | project) + {bias_preset_selected: $selected}),
      biasSettings: (if $hasBias or ($nix | has("bias_presets")) then {bias_presets: $presets} else {} end)
    }
  end
