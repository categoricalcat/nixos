#!/usr/bin/env bash
# Provision Forgejo prerequisites for Auto-Maintenance via the loopback REST API:
#   1. Enable Pull Requests on yi/nixos
#   2. Create non-admin user `auto-maintenance` (idempotent)
#   3. Grant `auto-maintenance` Write collaborator access on yi/nixos
#   4. Mint a repo-scoped `write:repository` PAT and store it as repository
#      Actions secret `AUTO_MAINTENANCE_TOKEN` (unless already set; use --rotate)
#   5. Protect `develop` so only `yi` can push/merge with 1 approval + PR CI
#
# Never prints tokens or passwords, and never places credentials in argv or on disk.
#
# Usage (from repo root on yifuwuqi):
#   bash secrets/scripts/ci/ensure-auto-maintenance.sh [--rotate]
#   FORGEJO_ADMIN_TOKEN=... bash secrets/scripts/ci/ensure-auto-maintenance.sh
set -euo pipefail

api_url="${FORGEJO_API_URL:-http://127.0.0.1:24200/api/v1}"
owner="${FORGEJO_OWNER:-yi}"
repo="${FORGEJO_REPO:-nixos}"
base_branch="${AUTO_MAINTENANCE_BASE_BRANCH:-develop}"
bot_user="${AUTO_MAINTENANCE_BOT_USER:-auto-maintenance}"
bot_email="${AUTO_MAINTENANCE_BOT_EMAIL:-${bot_user}@noreply.forgejo.aset.love}"
token_name="auto-maintenance"
secret_name="AUTO_MAINTENANCE_TOKEN"

rotate=false
for arg in "$@"; do
  case "$arg" in
  --rotate) rotate=true ;;
  -h | --help)
    echo "Usage: $0 [--rotate]" >&2
    exit 0
    ;;
  *)
    echo "Unknown argument: $arg" >&2
    exit 2
    ;;
  esac
done

for bin in base64 curl jq openssl; do
  if ! command -v "$bin" >/dev/null 2>&1; then
    echo "-> missing required tool: $bin" >&2
    exit 1
  fi
done

admin_token="${FORGEJO_ADMIN_TOKEN:-}"
unset FORGEJO_ADMIN_TOKEN
if [ "$admin_token" = "" ]; then
  if ! [ -t 0 ]; then
    echo "-> refused: set FORGEJO_ADMIN_TOKEN (non-interactive stdin)" >&2
    exit 1
  fi
  read -rsp "Forgejo admin token (scopes: write:admin,write:repository,write:user): " admin_token
  echo >&2
fi
if [ "$admin_token" = "" ]; then
  echo "-> refused: empty Forgejo admin token" >&2
  exit 1
fi

admin_api() {
  curl --fail --silent --show-error \
    --header @<(printf 'Authorization: token %s\n' "$admin_token") \
    "$@"
}

admin_status() {
  curl --silent --output /dev/null --write-out '%{http_code}' \
    --header @<(printf 'Authorization: token %s\n' "$admin_token") \
    "$@"
}

bot_basic_api() {
  local basic
  basic=$(printf '%s:%s' "$bot_user" "$bot_pass" | base64 --wrap=0)
  curl --fail --silent --show-error \
    --header @<(printf 'Authorization: Basic %s\n' "$basic") \
    "$@"
}

# 0. Verify admin credentials.
caller_json=$(admin_api "$api_url/user")
if ! jq -e '.is_admin == true' <<<"$caller_json" >/dev/null; then
  echo "-> refused: provided token does not belong to a Forgejo admin" >&2
  exit 1
fi

# 1. Enable Pull Requests unit on owner/repo.
repo_json=$(admin_api "$api_url/repos/$owner/$repo")
if jq -e '.has_pull_requests == true' <<<"$repo_json" >/dev/null; then
  echo "-> $owner/$repo Pull Requests already enabled"
else
  jq -n '{has_pull_requests: true}' |
    admin_api --header 'Content-Type: application/json' --request PATCH --data-binary @- \
      "$api_url/repos/$owner/$repo" >/dev/null
  echo "-> enabled Pull Requests on $owner/$repo"
fi

# 2. Check existing bot user and Actions secret.
user_code=$(admin_status "$api_url/users/$bot_user")
secret_present=false
if admin_api "$api_url/repos/$owner/$repo/actions/secrets?limit=50" |
  jq -e --arg name "$secret_name" 'any(.[]?; .name == $name)' >/dev/null; then
  secret_present=true
fi

bot_pass=""
need_token=false
if [ "$user_code" = "404" ]; then
  bot_pass=$(openssl rand -base64 24 | tr '+/' '-_' | tr -d '=\n')
  jq -n \
    --arg username "$bot_user" \
    --arg email "$bot_email" \
    --arg password "$bot_pass" \
    '{
      username: $username,
      email: $email,
      full_name: "Auto Maintenance",
      password: $password,
      must_change_password: false,
      send_notify: false,
      restricted: false,
      visibility: "public"
    }' |
    admin_api --header 'Content-Type: application/json' --request POST --data-binary @- \
      "$api_url/admin/users" >/dev/null
  echo "-> created non-admin user $bot_user"
  need_token=true
elif [ "$user_code" = "200" ]; then
  echo "-> user $bot_user already exists"
  if [ "$rotate" = "true" ] || [ "$secret_present" = "false" ]; then
    # POST /users/{username}/tokens requires Basic Auth as the target user.
    bot_pass=$(openssl rand -base64 24 | tr '+/' '-_' | tr -d '=\n')
    jq -n --arg password "$bot_pass" '{
      login_name: "",
      source_id: 0,
      password: $password,
      must_change_password: false
    }' |
      admin_api --header 'Content-Type: application/json' --request PATCH --data-binary @- \
        "$api_url/admin/users/$bot_user" >/dev/null
    need_token=true
  fi
else
  echo "-> unexpected HTTP $user_code checking user $bot_user" >&2
  exit 1
fi

# 3. Ensure Write collaborator access before minting a repo-scoped PAT.
jq -n '{permission: "write"}' |
  admin_api --header 'Content-Type: application/json' --request PUT --data-binary @- \
    "$api_url/repos/$owner/$repo/collaborators/$bot_user" >/dev/null
echo "-> ensured $bot_user has write collaborator access on $owner/$repo"

# 4. Mint repo-scoped write:repository PAT and store Actions secret.
if [ "$need_token" = "true" ]; then
  # Remove any previous token with the same name so POST never hits 422.
  existing_ids=$(
    bot_basic_api "$api_url/users/$bot_user/tokens?limit=50" |
      jq -r --arg name "$token_name" '.[] | select(.name == $name) | .id'
  )
  while IFS= read -r tid; do
    [ "$tid" = "" ] && continue
    bot_basic_api --request DELETE "$api_url/users/$bot_user/tokens/$tid" >/dev/null
  done <<<"$existing_ids"

  pat=$(
    jq -n \
      --arg name "$token_name" \
      --arg owner "$owner" \
      --arg repo "$repo" \
      '{
        name: $name,
        scopes: ["write:repository"],
        repositories: [{owner: $owner, name: $repo}]
      }' |
      bot_basic_api --header 'Content-Type: application/json' --request POST --data-binary @- \
        "$api_url/users/$bot_user/tokens" |
      jq -er '.sha1'
  )

  jq -n --arg data "$pat" '{data: $data}' |
    admin_api --header 'Content-Type: application/json' --request PUT --data-binary @- \
      "$api_url/repos/$owner/$repo/actions/secrets/$secret_name" >/dev/null
  unset pat bot_pass
  echo "-> updated Actions secret $secret_name on $owner/$repo (write:repository, scoped to $owner/$repo)"
else
  echo "-> Actions secret $secret_name already present (pass --rotate to regenerate)"
fi

# 5. Ensure branch protection on base_branch (only owner can push/merge; 1 approval + PR CI).
bp_body=$(
  jq -n --arg owner "$owner" '{
    apply_to_admins: false,
    enable_push: true,
    enable_push_whitelist: true,
    push_whitelist_usernames: [$owner],
    enable_merge_whitelist: true,
    merge_whitelist_usernames: [$owner],
    enable_approvals_whitelist: true,
    approvals_whitelist_username: [$owner],
    required_approvals: 1,
    dismiss_stale_approvals: true,
    enable_status_check: true,
    status_check_contexts: [
      "integrates / Audit (pull_request)",
      "integrates / PR Check (pull_request)"
    ]
  }'
)

bp_code=$(admin_status "$api_url/repos/$owner/$repo/branch_protections/$base_branch")
if [ "$bp_code" = "200" ]; then
  printf '%s\n' "$bp_body" |
    admin_api --header 'Content-Type: application/json' --request PATCH --data-binary @- \
      "$api_url/repos/$owner/$repo/branch_protections/$base_branch" >/dev/null
  echo "-> updated branch protection for $base_branch"
elif [ "$bp_code" = "404" ]; then
  jq --arg rule "$base_branch" '. + {rule_name: $rule}' <<<"$bp_body" |
    admin_api --header 'Content-Type: application/json' --request POST --data-binary @- \
      "$api_url/repos/$owner/$repo/branch_protections" >/dev/null
  echo "-> created branch protection for $base_branch"
else
  echo "-> unexpected HTTP $bp_code checking branch protection for $base_branch" >&2
  exit 1
fi

unset admin_token
echo "-> done"
