# Hermes Agent gateway. The client is `hermes --tui`, which starts its own
# gateway as the invoking user and shares HERMES_HOME with this service.
# There is no dashboard and no public vhost.
#
# The gateway runs arbitrary shell commands as its own user, so its unit
# carries the shared hardening baseline minus the agent exceptions in
# modules/hardening.nix, `/home` stays out of its mount namespace, and an
# nftables output filter confines that uid to its model endpoint and the
# public internet (no LAN, tailnet, or other loopback services).

{
  config,
  inputs,
  lib,
  pkgs,
  systemdHardening,
  allAddresses,
  ...
}:

let
  # Upstream's pm-packages patches `pkgs.patchelf` for patchelf 0.19.2, but
  # nixpkgs' `patchelf` is 0.15.2 (the patch fails to apply). `patchelfUnstable`
  # is 0.19.2 and already contains that fix, so it stands in unpatched.
  patchelfFixed = pkgs.patchelfUnstable // {
    overrideAttrs = _: pkgs.patchelfUnstable;
  };
  hermesPackage = inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.default.override {
    pmPackages = lib.filterAttrs (_: lib.isDerivation) (
      pkgs.callPackage "${inputs.hermes-agent}/nix/pm-packages.nix" { patchelf = patchelfFixed; }
    );
  };

  ai = import ./models.nix { inherit lib; };
  model = ai.defaultModels.hermes;
  modelIsLocal = model.targetHost == config.networking.hostName;
  llamaHost = if modelIsLocal then "127.0.0.1" else modelAddress;
  modelAddress = allAddresses.hosts.${model.targetHost}.network.vpn.ipv4.host;
  llamaPort = allAddresses.hosts.${model.targetHost}.services.llama-cpp.port;

  # Pinned so the nftables rule below can match the uid by number (the
  # build-time `nft --check` sandbox cannot resolve user names); 348 continues
  # the 330-399 account block (nix/checks.nix).
  hermesId = 348;
  hermesUser = config.services.hermes-agent.user;
  hermesGroup = config.services.hermes-agent.group;

  nftSet = values: lib.concatStringsSep ", " values;

  # The agent's job is running arbitrary commands: no ProtectHome (it would
  # hide /run/user, which cron's `systemd-run --user` needs), so /home is
  # masked directly. The other dropped baseline keys are in modules/hardening.nix.
  sandbox =
    removeAttrs systemdHardening [
      "MemoryDenyWriteExecute"
      "PrivateDevices"
      "ProtectHome"
      "RestrictNamespaces"
      "SystemCallFilter"
    ]
    // {
      InaccessiblePaths = [
        "-/home"
        "-/mnt"
        "-/root"
      ];
    };
in
{
  sops = {
    secrets."tokens/deepseek" = { };
    templates."hermes.env".content = ''
      DEEPSEEK_API_KEY=${config.sops.placeholder."tokens/deepseek"}
    '';
  };

  services.hermes-agent = {
    enable = true;
    package = hermesPackage;
    addToSystemPackages = true;
    environmentFiles = [ config.sops.templates."hermes.env".path ];
    settings = {
      model = {
        provider = "custom";
        default = model.name;
        base_url = "http://${llamaHost}:${toString llamaPort}/v1";
        context_length = model.contextLength;
      };
      fallback_providers = [
        {
          provider = "deepseek";
          model = "deepseek-flash";
        }
      ];
    };
  };

  users = {
    users = {
      ${hermesUser}.uid = hermesId;
      # Native mode joins host users to the group only in container mode; the
      # shared HERMES_HOME is 2770 with UMask 0007, so membership is enough.
      yi.extraGroups = [ hermesGroup ];
    };
    groups.${hermesGroup}.gid = hermesId;
  };

  systemd.services = {
    hermes-agent = {
      after = [ "llama-cpp.service" ];
      wants = [ "llama-cpp.service" ];
      serviceConfig = sandbox;
    };
  };

  networking.nftables.tables.hermes-egress = {
    family = "inet";
    content = ''
      chain output {
        type filter hook output priority filter; policy accept;
        meta skuid ${toString hermesId} ip daddr 127.0.0.1 meta l4proto { tcp, udp } th dport 53 accept
        meta skuid ${toString hermesId} ip6 daddr ::1 meta l4proto { tcp, udp } th dport 53 accept
        meta skuid ${toString hermesId} ${
          if modelIsLocal then "ip daddr 127.0.0.1" else "ip daddr ${modelAddress}"
        } tcp dport ${toString llamaPort} accept
        meta skuid ${toString hermesId} ip daddr { ${nftSet allAddresses.privateDestinations.ipv4} } reject
        meta skuid ${toString hermesId} ip6 daddr { ${nftSet allAddresses.privateDestinations.ipv6} } reject
      }
    '';
  };
}
