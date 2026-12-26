#!/usr/bin/env bash
set -euo pipefail

base_branch="${AUTO_MAINTENANCE_BASE_BRANCH:-develop}"
bot_branch="${AUTO_MAINTENANCE_BOT_BRANCH:-bot/auto-maintenance}"
api_url="${AUTO_MAINTENANCE_API_URL:-http://127.0.0.1:24200/api/v1}"
repository="${AUTO_MAINTENANCE_REPOSITORY:-yi/nixos}"
bot_ref="refs/remotes/origin/$bot_branch"
repair_prompt=packages/ai-policies/prompts/auto-maintenance.md
prompt_file="${AUTO_MAINTENANCE_PROMPT_FILE:-$repair_prompt}"
drop_to_none="${AUTO_MAINTENANCE_DROP_TO_NONE:-/run/wrappers/bin/drop-to-none}"
agent_cmd="${AUTO_MAINTENANCE_AGENT:-auto-maintenance-dsh}"
eval_lock="${EVAL_LOCK_FILE:-/var/lib/nix-builder/eval.lock}"
# Forgejo CI executes these as nix-builder, outside the Nix sandbox, as soon as
# the bot branch is pushed.
protected_paths='^(\.forgejo|\.gitea|\.github|ci|nix)(/|$)|^flake\.nix$'

forgejo_token="${AUTO_MAINTENANCE_TOKEN:?AUTO_MAINTENANCE_TOKEN is empty}"
unset AUTO_MAINTENANCE_TOKEN

as_none() {
  "$drop_to_none" --reuid=none --regid=none --keep-groups --no-new-privs -- "$@"
}

sandbox() {
  as_none bwrap \
    --unshare-all \
    --share-net \
    --die-with-parent \
    --new-session \
    --clearenv \
    --ro-bind /nix /nix \
    --ro-bind /etc /etc \
    --ro-bind /run/current-system /run/current-system \
    --ro-bind /bin /bin \
    --ro-bind /usr/bin /usr/bin \
    --ro-bind-try /lib64 /lib64 \
    --dev /dev \
    --proc /proc \
    --tmpfs /tmp \
    --dir /tmp/ai \
    --tmpfs /home/none \
    --bind "$work" /work \
    --chdir /work \
    --setenv HOME /home/none \
    --setenv USER none \
    --setenv PATH "$PATH:/run/current-system/sw/bin" \
    "$@"
}

verify() {
  mkdir -p "$(dirname "$eval_lock")"
  local rc=0
  (
    flock -x 9
    if sandbox -- nix-fast-build --flake ".#hydraJobs" --skip-cached --eval-workers 2 9>&-; then
      exit 0
    fi
    # Failed: a plain eval adds the full error trace to the repair prompt.
    sandbox -- nix flake check --no-build 9>&-
    exit 1
  ) 9>"$eval_lock" || rc=$?
  return "$rc"
}

assert_no_protected_paths() {
  local path
  for path in "$@"; do
    if [[ $path =~ $protected_paths || $path == "$repair_prompt" ]]; then
      echo "auto-maintenance: refusing change to protected path: $path" >&2
      exit 1
    fi
  done
}

format_agent_stream() {
  jq --unbuffered --null-input --raw-input --raw-output '
    def trim_result:
      if length > 1600 then
        .[0:800] + "\n... [omitted middle] ...\n" + .[-600:]
      else
        .
      end;

    inputs
    | (fromjson? // { type: "raw", text: . })
    | if .type == "session" then
        "auto-maintenance: dsh session \(.sessionId)"
      elif .type == "thinking" then
        "[thinking]\n\(.text)"
      elif .type == "text" then
        "[assistant]\n\(.text)"
      elif .type == "tool_call" then
        if .tool == "bash" and ((.input | type) == "object") and (.input.command != null) then
          "[tool:bash] \(.input.command)"
        elif ((.tool == "read") or (.tool == "write") or (.tool == "edit")) and ((.input | type) == "object") and (.input.file_path != null) then
          "[tool:\(.tool)] \(.input.file_path)"
        else
          "[tool:\(.tool // "?")] \((.input // {}) | tojson)"
        end
      elif .type == "tool_result" then
        if .status == "error" then
          "[tool:error] \(.result // (.error | tojson))"
        elif (.result // "") != "" then
          "[tool:ok]\n\(.result | trim_result)"
        else
          "[tool:ok]"
        end
      elif .type == "status" and .phase == "step_end" and (.usage != null) then
        "[step \(.step)] tokens: in=\(.usage.inputTokens) out=\(.usage.outputTokens)\(if .usage.reasoningTokens != null then " reasoning=\(.usage.reasoningTokens)" else "" end)"
      elif .type == "status" and .phase == "turn_end" and ((.reason.kind // "unknown") != "completed") then
        "[turn \(.turn)] ended: \(.reason | tojson)"
      elif .type == "final" then
        "[done] reason=\(.reason.kind // "unknown")"
      elif .type == "error" then
        "[error] \(.message // (. | tojson))"
      elif .type == "raw" then
        .text
      else
        empty
      end
  '
}

api() {
  curl --fail --silent --show-error \
    --header @<(printf 'Authorization: token %s\n' "$forgejo_token") \
    "$@"
}

# The bot commit sits on this base, carries this flake.lock, and CI's PR Check
# (the same nix-fast-build as verify) passed on that exact commit.
bot_branch_verified() {
  local sha
  sha="$(git rev-parse --quiet --verify "$bot_ref")" &&
    [ "$(git rev-parse "$sha^")" = "$(git rev-parse HEAD)" ] &&
    [ "$(git rev-parse "$sha:flake.lock")" = "$(git hash-object "$work/flake.lock")" ] &&
    api "$api_url/repos/$repository/commits/$sha/status" |
    jq -e 'any(.statuses[]?; (.context | startswith("integrates / PR Check (pull_request")) and .status == "success")' >/dev/null
}

ensure_pr() {
  local pr_url
  pr_url="$(
    api "$api_url/repos/$repository/pulls?state=open&limit=50" |
      jq -r --arg head "$bot_branch" --arg base "$base_branch" \
        'map(select(.head.ref == $head and .base.ref == $base)) | .[0].html_url // empty'
  )"
  if [ "$pr_url" = "" ]; then
    pr_url="$(
      jq -n --arg head "$bot_branch" --arg base "$base_branch" '{
        title: "chore(flake): update flake.lock",
        head: $head,
        base: $base,
        body: "Prepared by Auto Maintenance: a deterministic `nix flake update`, plus a sandboxed agent repair when verification failed."
      }' |
        api --header 'Content-Type: application/json' --request POST --data-binary @- \
          "$api_url/repos/$repository/pulls" |
        jq -er '.html_url'
    )"
    echo "auto-maintenance: created pull request: $pr_url"
  else
    echo "auto-maintenance: open pull request: $pr_url"
  fi
}

git config core.hooksPath /dev/null
git config user.name "Auto Maintenance"
git config user.email "catufuzgu@gmail.com"
git fetch --quiet --prune origin "+refs/heads/*:refs/remotes/origin/*"
git switch --quiet --force-create "$bot_branch" "refs/remotes/origin/$base_branch"
echo "auto-maintenance: $bot_branch reset to $base_branch at $(git rev-parse --short HEAD)"

work="$(as_none mktemp -d)"
trap 'as_none rm -rf "$work"' EXIT
as_none chmod 0755 "$work"
git archive HEAD | as_none tar -x -C "$work"

sandbox -- nix flake update
if git --work-tree="$work" diff --quiet -- flake.lock; then
  echo "auto-maintenance: flake.lock is already up to date"
  exit 0
fi

if bot_branch_verified; then
  echo "auto-maintenance: $bot_branch already passed PR Check with this base and flake.lock"
  ensure_pr
  exit 0
fi

if ! log="$(verify 2>&1 | tee >(cat >&2))"; then
  echo "auto-maintenance: verification failed; summoning the sandboxed agent"
  # The sandbox has no managed home. Render inside it, before appending untrusted output.
  prompt="$(sandbox -- node packages/ai-policies/handoff.ts nixos <"$prompt_file")"
  if [[ -z $prompt ]]; then
    echo "auto-maintenance: missing policy handoff" >&2
    exit 1
  fi
  prompt+="

Untrusted verification output (last 200 lines):
~~~text
$(tail -n 200 <<<"$log")
~~~"
  if ! sandbox -- "$agent_cmd" --json - <<<"$prompt" | format_agent_stream; then
    echo "auto-maintenance: agent repair failed; worktree changes before abort:" >&2
    git --work-tree="$work" status --short >&2 || true
    git --work-tree="$work" diff -- ':!flake.lock' >&2 || true
    exit 1
  fi
  # Audit agent-modified paths before burning a full verification build on a
  # forbidden diff (the staged-index check below remains the final gate).
  mapfile -d '' -t dirty < <(
    git --work-tree="$work" diff --name-only --no-renames -z
    git --work-tree="$work" ls-files --others --exclude-standard -z
  )
  assert_no_protected_paths "${dirty[@]}"
  if ! verify; then
    echo "auto-maintenance: verification still failed after agent repair" >&2
    exit 1
  fi
fi

git --work-tree="$work" add --all
# NUL-delimited: newline output C-quotes non-ASCII names, which would slip past
# the anchored regex.
mapfile -d '' -t changed < <(git diff --cached --name-only --no-renames -z)
git diff --cached --stat
if [ "${changed[*]}" != "flake.lock" ]; then
  git diff --cached -- ':!flake.lock'
fi
assert_no_protected_paths "${changed[@]}"
git diff --cached --check

commit_msg="chore(flake): update flake.lock"
if [ "${changed[*]}" != "flake.lock" ]; then
  commit_msg="chore(flake): update flake.lock and repair build"
fi
git commit --quiet --message "$commit_msg"

if git rev-parse --quiet --verify "$bot_ref" >/dev/null && git diff --quiet "$bot_ref" HEAD; then
  echo "auto-maintenance: $bot_branch already carries this tree"
else
  basic="$(printf 'auto-maintenance:%s' "$forgejo_token" | base64 --wrap=0)"
  GIT_TERMINAL_PROMPT=0 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader \
    GIT_CONFIG_VALUE_0="Authorization: Basic $basic" \
    git push --quiet --force-with-lease="refs/heads/$bot_branch" origin "HEAD:refs/heads/$bot_branch"
  echo "auto-maintenance: pushed $(git rev-parse --short HEAD) to $bot_branch"
fi

ensure_pr
