# Ingress composition: one nginx process per role. `yi.ingress.role` picks
# the profile a host assembles — "edge" (yirukou: ACME, browser TLS, the
# gated public vhosts) or "local" (yifuwuqi: the mTLS hop behind the edge) —
# and the two role files gate their definitions on it. Only settings
# identical in both roles live here; each role keeps its own TLS/listener
# profile in edge.nix and local-ingress.nix.
{
  config,
  lib,
  ...
}:

{
  # `config.yi.mtls` is read while the vhosts are built, so the module that
  # declares it must be in scope here rather than only via another import.
  imports = [
    ../mtls
    ./edge.nix
    ./local-ingress.nix
    ./contract.nix
  ];

  options.yi.ingress.role = lib.mkOption {
    type = lib.types.enum [
      "edge"
      "local"
    ];
    description = "Ingress profile this host assembles.";
  };

  config = lib.mkIf config.services.nginx.enable {
    services.nginx = {
      serverTokens = false;
      sslProtocols = "TLSv1.3";
      # Both roles emit Groups/Ciphersuites/session via yi.mtls.tls.*HttpConfig;
      # keeping recommendedTlsSettings off prevents nixpkgs from emitting a
      # competing ssl_conf_command Groups line (which prefers X25519MLKEM768).
      recommendedTlsSettings = false;
    };

    # The listener binds a real interface address, which may not exist until
    # the link is up; the module default only orders after network.target.
    systemd.services.nginx = {
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      confinement.enable = true;
      serviceConfig.BindReadOnlyPaths = [
        "/etc/passwd"
        "/etc/group"
        "/etc/nsswitch.conf"
        "-/etc/resolv.conf"
        "/etc/hosts"
        "-/etc/localtime"
      ]
      ++ lib.optionals config.yi.mtls.enable [ "/persist/keys/mtls" ];
    };
  };
}
