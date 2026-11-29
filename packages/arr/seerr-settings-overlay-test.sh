#!/usr/bin/env bash
# Smoke and fail-closed guard tests for seerr-settings-overlay.sh.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  printf 'usage: %s <seerr-overlay-bin> <seerr-targets.json>\n' "$0" >&2
  exit 2
fi

overlay_bin="$1"
targets_file="$2"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

creds="${work_dir}/creds"
bad_creds="${work_dir}/bad-creds"
settings="${work_dir}/settings.json"
mkdir "$creds" "$bad_creds"
printf 'radarr-key\n' >"${creds}/radarr"
printf 'sonarr-key' >"${creds}/sonarr"
printf 'sonarr-key' >"${bad_creds}/sonarr"

expect_fail() {
  if "$@" 2>/dev/null; then
    printf 'expected failure: %s\n' "$*" >&2
    return 1
  fi
}

# Missing target is a no-op; broken symlinks, non-object/multi-doc JSON, and
# missing/empty/multiline credentials fail closed without touching target.
"$overlay_bin" "$settings" "$targets_file" "$creds"
[ ! -e "$settings" ] && [ ! -L "$settings" ]

ln -s "${work_dir}/missing.json" "$settings"
expect_fail "$overlay_bin" "$settings" "$targets_file" "$creds"
[ -L "$settings" ] && [ ! -e "$settings" ]
rm -f "$settings"

for bad in '{broken' '' '[]' '{}{}'; do
  printf '%s' "$bad" >"$settings"
  expect_fail "$overlay_bin" "$settings" "$targets_file" "$creds"
  [ "$(<"$settings")" = "$bad" ]
done

printf '{"radarr":[{"id":0,"apiKey":"keep"}]}\n' >"$settings"
cp "$settings" "${work_dir}/sentinel.json"
expect_fail "$overlay_bin" "$settings" "$targets_file" "$bad_creds"
diff -u "${work_dir}/sentinel.json" "$settings"
for bad_val in '' $'\n' $'k1\nk2\n'; do
  printf '%s' "$bad_val" >"${bad_creds}/radarr"
  expect_fail "$overlay_bin" "$settings" "$targets_file" "$bad_creds"
  diff -u "${work_dir}/sentinel.json" "$settings"
done

# Rich multi-instance fixture: mode 0600, pinned endpoints/keys, preserved
# unpinned fields, and idempotence (f(f(S)) = f(S)).
cat >"$settings" <<'EOF'
{
  "main": { "apiKey": "seerr-own-key" },
  "jellyfin": { "ip": "jellyfin.aset.love", "port": 443, "useSsl": true, "urlBase": "/jf", "externalHostname": "https://jellyfin.aset.love", "apiKey": "jf-key" },
  "radarr": [
    { "id": 0, "hostname": "radarr.aset.love", "port": 443, "useSsl": true, "baseUrl": "/r", "apiKey": "stale", "activeProfileId": 7 },
    { "id": 1, "hostname": "radarr.aset.love", "port": 443, "useSsl": true, "baseUrl": "", "apiKey": "stale", "is4k": true }
  ],
  "sonarr": [{ "id": 0, "hostname": "sonarr.aset.love", "port": 443, "useSsl": true, "baseUrl": "/s", "apiKey": "stale" }],
  "notifications": { "email": { "enabled": false } }
}
EOF
"$overlay_bin" "$settings" "$targets_file" "$creds"
[ "$(stat -c '%a' "$settings")" = "600" ]
jq -e --slurpfile t "$targets_file" '
  ($t[0]) as $t
  | .main.apiKey == "seerr-own-key"
  and .notifications.email.enabled == false
  and .jellyfin == ($t.jellyfin + { externalHostname: "https://jellyfin.aset.love", apiKey: "jf-key" })
  and .radarr[0] == ($t.radarr + { id: 0, apiKey: "radarr-key", activeProfileId: 7 })
  and .radarr[1] == ($t.radarr + { id: 1, apiKey: "radarr-key", is4k: true })
  and .sonarr[0] == ($t.sonarr + { id: 0, apiKey: "sonarr-key" })
' "$settings" >/dev/null

cp "$settings" "${work_dir}/once.json"
"$overlay_bin" "$settings" "$targets_file" "$creds"
diff -u "${work_dir}/once.json" "$settings"

# Absent jellyfin stays absent.
printf '{"radarr":[{"id":0,"hostname":"radarr.aset.love"}]}\n' >"$settings"
"$overlay_bin" "$settings" "$targets_file" "$creds"
jq -e --slurpfile t "$targets_file" '
  (has("jellyfin") | not)
  and .radarr[0] == ($t[0].radarr + { id: 0, apiKey: "radarr-key" })
' "$settings" >/dev/null

# Omitted jellyfin target leaves existing jellyfin settings untouched.
no_jf_targets="${work_dir}/no-jf-targets.json"
jq 'del(.jellyfin)' "$targets_file" >"$no_jf_targets"
printf '{"jellyfin":{"ip":"jellyfin.aset.love","port":443},"radarr":[{"id":0,"hostname":"radarr.aset.love"}]}\n' >"$settings"
"$overlay_bin" "$settings" "$no_jf_targets" "$creds"
jq -e --slurpfile t "$no_jf_targets" '
  .jellyfin == { ip: "jellyfin.aset.love", port: 443 }
  and .radarr[0] == ($t[0].radarr + { id: 0, apiKey: "radarr-key" })
' "$settings" >/dev/null
