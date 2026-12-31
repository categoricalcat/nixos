{
  pkgs,
  lib,
}:
# mk-passwd's target lookup and prompt/mint branches, exercised against stubs.
# The real script body runs with `sops`, `mkpasswd` and `openssl` replaced, so a
# formatting pass that rewrites the lookup loop (shfmt once turned the word-split
# into a one-element "${PASSWORD_TARGETS[@]}" array, silently breaking every
# target) fails here instead of on a host.
let
  passwords = import ../../../secrets/passwords.nix;
  # Strip the root guard and the launcher's baked env; the test supplies both.
  body = pkgs.runCommandLocal "mk-passwd-body" { } ''
    ${lib.getExe pkgs.gnused} -e '/EUID == 0/d' \
      ${../../../secrets/scripts/sops/mk-passwd.sh} >"$out"
  '';

  stub =
    name: text:
    pkgs.writeShellApplication {
      inherit name text;
      runtimeInputs = [ pkgs.coreutils ];
      inheritPath = false;
    };
  sopsStub = stub "sops" ''
    printf 'args:%s\n' "$*" >>"$SOPS_LOG"
    printf 'value:%s\n' "$(cat)" >>"$SOPS_LOG"
  '';
  # A yescrypt-shaped hash; the script only pattern-matches it. Built from
  # concatenation so shellcheck's SC2016 does not trip on a literal `$y$`.
  mkpasswdStub = stub "mkpasswd" ''
    printf '%s\\n' "\$""y\$j9T\$stub\$0123456789012345678901234567890123456789012"
  '';
  opensslStub = stub "openssl" ''
    printf 'minted-secret\n'
  '';
  # `script` gives the prompt branches a tty without an operator.
  pty = lib.getExe' pkgs.util-linux "script";

  env = {
    HOST = "yifuwuqi";
    GANG_CIPHER_HOSTS = "yifuwuqi";
    GENERATED_TARGETS = passwords.generatedTargets;
    PASSWORD_TARGETS = passwords.targetArgs;
    PASSWORD_USAGE = passwords.usage;
    LOCAL_CIPHER = "/nonexistent/secrets.yaml";
    SOPS_AGE_KEY_FILE = "/nonexistent/age-pq.key";
  };
  envFile = pkgs.writeText "mk-passwd-env" (
    lib.concatStrings (lib.mapAttrsToList (k: v: "${k}=${lib.escapeShellArg v}\n") env)
  );
  path = lib.makeBinPath [
    sopsStub
    mkpasswdStub
    opensslStub
    pkgs.jq
    pkgs.coreutils
    pkgs.bash
  ];

  # Runs one target; stdin feeds the pty for prompting branches.
  run = target: stdin: ''
    (
      set -a; . ${envFile}; set +a
      cd "$TMP/repo"
      PATH=${path}
      ${pty} -qec "${lib.getExe pkgs.bash} ${body} ${lib.escapeShellArg target}" /dev/null
    ) >"$TMP/${target}.out" 2>&1 <<'STDIN' || true
    ${stdin}
    STDIN
  '';
in
pkgs.runCommand "check-mk-passwd" { } ''
  set -eu
  TMP=$(mktemp -d)
  export TMP SOPS_LOG="$TMP/sops.log"
  : >"$SOPS_LOG"
  mkdir -p "$TMP/repo/secrets"
  : >"$TMP/repo/secrets/secrets.yaml"

  fail() {
    echo "mk-passwd: $1" >&2
    sed 's/^/  /' "$TMP"/*.out >&2 || true
    exit 1
  }

  # 1. Every login target reaches its own entry and prompts for a hash.
  ${lib.concatStrings (
    map (
      login:
      let
        expect = passwords.targets.${login};
      in
      ''
        ${run login "hunter2\nhunter2\n"}
        grep -qxF 'args:set --value-stdin secrets/secrets.yaml ["passwords"]["${expect}"]' "$SOPS_LOG" \
          || fail "${login} did not write passwords/${expect}"
        grep -qF 'value:"$y$' "$SOPS_LOG" || fail "${login} did not store a yescrypt hash"
      ''
    ) (builtins.attrNames passwords.logins)
  )}

  # 2. Every generated target mints a credential without prompting.
  : >"$SOPS_LOG"
  ${lib.concatStrings (
    map (
      name:
      let
        expect = passwords.targets.${name};
      in
      ''
        ${run name ""}
        grep -qxF 'args:set --value-stdin secrets/secrets.yaml ["passwords"]["${expect}"]' "$SOPS_LOG" \
          || fail "${name} did not write passwords/${expect}"
        grep -qxF 'value:"minted-secret"' "$SOPS_LOG" || fail "${name} did not mint"
        grep -q 'New password' "$TMP/${name}.out" && fail "${name} prompted"
      ''
    ) (builtins.attrNames passwords.generated)
  )}

  # 3. Rejections: unknown target, missing argument, mismatched confirmation.
  : >"$SOPS_LOG"
  ${run "bogus" ""}
  grep -q 'Unknown target bogus' "$TMP/bogus.out" || fail 'unknown target accepted'
  ${run "workd" "hunter2\nhunter3\n"}
  grep -q 'Passwords differ' "$TMP/workd.out" || fail 'mismatched confirmation accepted'
  test ! -s "$SOPS_LOG" || fail 'a rejected run still wrote sops'

  touch "$out"
''
