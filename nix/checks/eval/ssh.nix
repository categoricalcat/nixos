{
  self,
  lib,
  addresses,
  contract,
  contractIssues,
  lines,
  ...
}:
let
  # Lines of the `Match User <user>` sshd_config block until the next Match (or EOF).
  matchBlock =
    user: text:
    (lib.foldl'
      (
        acc: l:
        if acc.state == "done" then
          acc
        else if acc.state == "in" then
          if lib.hasPrefix "Match " l then
            acc // { state = "done"; }
          else
            acc // { result = acc.result ++ [ l ]; }
        else if l == "Match User ${user}" then
          {
            state = "in";
            result = [ l ];
          }
        else
          acc
      )
      {
        state = "before";
        result = [ ];
      }
      (lines text)
    ).result;

  # LAN `Match Address` password block is policy, not drift.
  gateHosts = lib.filter (
    n: lib.hasInfix "Match User ai" self.nixosConfigurations.${n}.config.services.openssh.extraConfig
  ) (lib.attrNames self.nixosConfigurations);

  authOff = [
    "AuthenticationMethods publickey"
    "PasswordAuthentication no"
    "KbdInteractiveAuthentication no"
    "X11Forwarding no"
    "AllowTcpForwarding no"
    "AllowAgentForwarding no"
    "AllowStreamLocalForwarding no"
    "PermitTTY no"
  ];
in
{
  hardening = lib.map (
    name:
    let
      cfg = self.nixosConfigurations.${name}.config.services.openssh;
      pamSshd = self.nixosConfigurations.${name}.config.security.pam.services.sshd;
      ai = matchBlock "ai" cfg.extraConfig;
      nb = matchBlock "nix-builder" cfg.extraConfig;
      issues =
        lib.optional (
          cfg.settings.PasswordAuthentication || cfg.settings.KbdInteractiveAuthentication
        ) "default settings must keep both password paths off"
        ++
          lib.optional
            (pamSshd.googleAuthenticator.enable && !lib.hasInfix "pam_google_authenticator.so" pamSshd.text)
            "googleAuthenticator enabled but pam_google_authenticator.so omitted from /etc/pam.d/sshd (check unixAuth)"
        ++
          lib.optional
            (
              name == "yirukou"
              && !lib.hasInfix "secret=\${HOME}/.config/google-authenticator/secret" pamSshd.text
            )
            "yirukou sshd PAM must point google_authenticator at persisted ~/.config/google-authenticator/secret"
        ++ lib.optional (ai == [ ]) "Match User ai block missing"
        ++ lib.optional (
          ai != [ ] && !lib.all (l: lib.elem l ai) authOff
        ) "ai block missing hardening lines"
        ++ lib.optional (
          ai != [ ] && !lib.any (l: lib.match "ForceCommand /nix/store/[a-z0-9]+-ai-gate" l != null) ai
        ) "ai block must ForceCommand the ai-gate wrapper"
        ++ lib.optional (nb == [ ]) "Match User nix-builder block missing"
        ++ lib.optional (
          nb != [ ] && !lib.all (l: lib.elem l nb) (authOff ++ [ "PermitOpen none" ])
        ) "nix-builder block missing hardening lines"
        ++ lib.optional (
          nb != [ ] && !lib.elem "ForceCommand nix-daemon --stdio" nb
        ) "nix-builder must ForceCommand nix-daemon --stdio";
    in
    contractIssues "sshd-hardening" name issues
  ) gateHosts;

  # Every registry host runs the gate; yichuang is unregistered and carries none.
  gateCoverage =
    let
      expected = lib.attrNames addresses.hosts;
    in
    contract "sshd-gate-coverage" "gang" (
      gateHosts == expected
    ) "hosts running the ai gate ${toString gateHosts} != registry hosts ${toString expected}";
}
