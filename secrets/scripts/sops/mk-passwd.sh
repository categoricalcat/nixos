#!/usr/bin/env bash
set +x
set -euo pipefail
umask 077

die() {
  printf '%s\n' "$1" >&2
  exit 1
}

[[ $# == 1 && ($1 == yi || $1 == root) ]] || die 'Usage: mk-passwd {yi|root}'
((EUID == 0)) || die 'Run as root.'
IFS= read -r host </proc/sys/kernel/hostname
case " $GANG_CIPHER_HOSTS " in
*" $host "*) file=secrets/secrets.yaml ;;
*)
  [[ $host == yixiaoqing ]] || die "No password store configured for $host."
  file=$LOCAL_CIPHER
  ;;
esac
[[ -f $file ]] || die "Missing $file. Run from the repository root."

printf 'Updating passwords/%s in %s\n' "$1" "$file" >&2
IFS= read -rs -p 'New password: ' first </dev/tty
printf '\n' >&2
[[ -n $first ]] || die 'Empty password.'
IFS= read -rs -p 'Confirm password: ' second </dev/tty
printf '\n' >&2
[[ $first == "$second" ]] || die 'Passwords differ.'

hash=$(printf '%s\n' "$first" | mkpasswd -m yescrypt -s)
unset first second
[[ $hash == \$y\$* ]] || die 'Hashing failed.'
printf '%s' "$hash" | jq -Rs . | sops set --value-stdin "$file" "[\"passwords\"][\"$1\"]"
