#!/usr/bin/env bash
# Pin Seerr's Radarr, Sonarr and Jellyfin servers to their local listeners and
# inject the sops API keys. The public hostnames sit behind the Authelia gate,
# which rejects API clients that carry no session.
set -euo pipefail

if [ "$#" -ne 3 ]; then
  printf 'usage: %s <settings.json> <targets.json> <credentials-dir>\n' "$0" >&2
  exit 2
fi

target="$1"
targets_file="$2"
cred_dir="$3"

if [ -L "$target" ] && [ ! -e "$target" ]; then
  printf 'seerr-settings-overlay: refusing broken symlink %s\n' "$target" >&2
  exit 1
fi

# Seerr's setup wizard creates settings.json; until then there is nothing to pin.
[ -e "$target" ] || exit 0

if [ ! -f "$target" ]; then
  printf 'seerr-settings-overlay: refusing non-regular target %s\n' "$target" >&2
  exit 1
fi

for svc in radarr sonarr; do
  if [ ! -f "$cred_dir/$svc" ] || [ ! -r "$cred_dir/$svc" ]; then
    printf 'seerr-settings-overlay: missing credential %s/%s\n' "$cred_dir" "$svc" >&2
    exit 1
  fi
done

tmp_file=""
cleanup() {
  if [ "$tmp_file" != "" ] && [ -e "$tmp_file" ]; then
    rm -f "$tmp_file"
  fi
}
trap cleanup EXIT

tmp_file="$(mktemp "$(dirname "$target")/.settings.json.XXXXXX")"
chmod 0600 "$tmp_file"

# Keys are read from credential files by jq, never passed via argv. One
# credential file per service, named like its targets.json key.
jq -n \
  --slurpfile targets "$targets_file" \
  --slurpfile settings "$target" \
  --rawfile radarr "$cred_dir/radarr" \
  --rawfile sonarr "$cred_dir/sonarr" '
  def trim_key($name; $raw):
    ($raw | rtrimstr("\n") | rtrimstr("\r")) as $k
    | if ($k | length) == 0 or ($k | contains("\n") or contains("\r")) then
        error("seerr-settings-overlay: invalid credential for \($name)")
      else
        $k
      end;
  def pin($svc; $t; $keys):
    if (.[$svc] | type) == "array" then
      .[$svc] |= map(if type == "object" then . + $t[$svc] + { apiKey: $keys[$svc] } else . end)
    else
      .
    end;
  if ($settings | length) != 1 or ($settings[0] | type) != "object" then
    error("seerr-settings-overlay: refusing to rewrite invalid JSON object")
  else
    ($targets[0]) as $t
    | {
        radarr: trim_key("radarr"; $radarr),
        sonarr: trim_key("sonarr"; $sonarr)
      } as $keys
    | $settings[0]
    | pin("radarr"; $t; $keys)
    | pin("sonarr"; $t; $keys)
    | if ($t.jellyfin | type) == "object" and (.jellyfin | type) == "object" and ((.jellyfin.ip | type) == "string") and (.jellyfin.ip != "") then
        .jellyfin += $t.jellyfin
      else
        .
      end
  end
' >"$tmp_file"

mv -f "$tmp_file" "$target"
tmp_file=""
