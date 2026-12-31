#!/usr/bin/env bash
set +x
set -euo pipefail
umask 077

die() {
  printf '%s\n' "$1" >&2
  exit 1
}

[[ $# == 1 ]] || die "Usage: mk-passwd {$PASSWORD_USAGE}"
((EUID == 0)) || die 'Run as root.'
# HOST overrides the detected name, the same hook sync-secrets.sh uses.
IFS= read -r host </proc/sys/kernel/hostname
host=${HOST:-$host}
case " $GANG_CIPHER_HOSTS " in
*" $host "*) file=secrets/secrets.yaml ;;
*)
  [[ $host == yixiaoqing ]] || die "No password store configured for $host."
  file=$LOCAL_CIPHER
  ;;
esac
[[ -f $file ]] || die "Missing $file. Run from the repository root."

target=''
read -r -a targets <<<"$PASSWORD_TARGETS"
for pair in "${targets[@]}"; do
  [[ ${pair%%=*} == "$1" ]] && target=${pair#*=}
done
[[ -n $target ]] || die "Unknown target $1."

printf 'Updating passwords/%s in %s\n' "$target" "$file" >&2
if [[ " $GENERATED_TARGETS " == *" $1 "* ]]; then
  # Presented by the ingress, never typed: mint once and keep it stable.
  value=$(openssl rand -base64 24 | tr -d '\n')
else
  IFS= read -rs -p 'New password: ' first </dev/tty
  printf '\n' >&2
  [[ -n $first ]] || die 'Empty password.'
  IFS= read -rs -p 'Confirm password: ' second </dev/tty
  printf '\n' >&2
  [[ $first == "$second" ]] || die 'Passwords differ.'
  value=$(printf '%s\n' "$first" | mkpasswd -m yescrypt -s)
  unset first second
  [[ $value == \$y\$* ]] || die 'Hashing failed.'
fi
printf '%s' "$value" | jq -Rs . | sops set --value-stdin "$file" "[\"passwords\"][\"$target\"]"
unset value
