{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.yi.tailscale;
  isServer = cfg.routingMode == "server" || cfg.routingMode == "both";
in
{
  options.yi.tailscale = {
    routingMode = lib.mkOption {
      type = lib.types.enum [
        "client"
        "server"
        "both"
      ];
      default = "client";
      description = ''
        client: accept subnet routes and optional exit node.
        server: advertise routes as subnet router.
        both: subnet router + exit node.
      '';
    };

    advertiseRoutes = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Subnets to advertise via Tailscale (e.g. [\"10.42.0.0/24\"]).";
    };

    acceptRoutes = lib.mkOption {
      type = lib.types.bool;
      default = !isServer;
      description = "Whether to accept advertised Tailscale subnet routes (default: `client` mode only).";
    };

    acceptDns = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Whether tailscaled may point systemd-resolved at MagicDNS. A host that
        must keep exactly one resolver path turns this off, because
        `--accept-dns=true` adds a second `~.` link resolver alongside the one
        networkd declares.
      '';
    };

    exitNodeHost = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Tailscale IP of the exit node to use (client mode).";
    };

    ssh = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Enable Tailscale SSH.";
    };

    udpGroInterfaces = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Network interfaces to configure with `rx-udp-gro-forwarding on` and
        `rx-gro-list off` before `tailscaled` starts (recommended on Linux
        subnet routers and exit nodes).
      '';
    };
  };

  config = lib.mkIf config.services.tailscale.enable (
    let
      # Flags valid for both `tailscale up` and `tailscale set`. Emitting all
      # seven unconditionally makes every rebuild overwrite these prefs in
      # tailscaled.state, so a role or toggle change cannot leave a stale exit
      # node, route, or SSH setting behind; other prefs are left untouched.
      runtimeFlags = [
        "--accept-dns=${lib.boolToString cfg.acceptDns}"
        "--accept-routes=${lib.boolToString cfg.acceptRoutes}"
        "--advertise-routes=${lib.concatStringsSep "," cfg.advertiseRoutes}"
        "--advertise-exit-node=${lib.boolToString (cfg.routingMode == "both")}"
        # An empty value to `--exit-node` clears the pref, so a host that
        # previously had one assigned drops it on the next rebuild.
        "--exit-node=${if cfg.exitNodeHost != null then cfg.exitNodeHost else ""}"
        "--exit-node-allow-lan-access=${lib.boolToString (cfg.exitNodeHost != null)}"
        "--ssh=${lib.boolToString cfg.ssh}"
      ];
    in
    {
      assertions = [
        {
          # An exit node installs `default dev tailscale0` in route table 52, so
          # LAN replies leave via tailscale0 and on-LAN peers see 100% loss.
          assertion = !(isServer && cfg.exitNodeHost != null);
          message = "yi.tailscale: server/both routingMode must not set exitNodeHost";
        }
        {
          assertion = !(!isServer && cfg.advertiseRoutes != [ ]);
          message = "yi.tailscale: client routingMode must not set advertiseRoutes";
        }
      ];

      services.tailscale = {
        package = pkgs.tailscale;
        openFirewall = true;
        useRoutingFeatures = cfg.routingMode;
        extraUpFlags = runtimeFlags;
        extraSetFlags = runtimeFlags;
      };

      systemd.services = {
        # nixpkgs makes `tailscaled-set` a oneshot `wantedBy` the daemon, so it
        # runs only when `tailscaled` starts. That is why a deploy declaring
        # `--accept-dns=false` left the daemon holding `true`: the switch did not
        # restart `tailscaled`, so the setter never ran. A finished oneshot is
        # `inactive (dead)`, and `switch-to-configuration` walks only active
        # units, so it is invisible there too — a changed unit file cannot restart
        # it. `RemainAfterExit` keeps it `active (exited)`, which puts it back in
        # that walk: the start script embeds every flag, so a flag change alters
        # the unit file and the next switch re-runs `tailscale set`. The daemon is
        # never restarted.
        tailscaled-set.serviceConfig.RemainAfterExit = true;

        tailscale-udp-gro = lib.mkIf (cfg.udpGroInterfaces != [ ]) {
          description = "Enable UDP GRO forwarding for Tailscale";
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          before = [ "tailscaled.service" ];
          wantedBy = [
            "tailscaled.service"
            "multi-user.target"
          ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = lib.concatMapStringsSep "\n" (
            iface:
            "${lib.getExe pkgs.ethtool} -K ${lib.escapeShellArg iface} rx-udp-gro-forwarding on rx-gro-list off || true"
          ) cfg.udpGroInterfaces;
        };
      };

      # Clients no longer trust tailscale0 wholesale. Named ports are opened
      # by ssh, lan-mouse, and host networking files.
      networking.firewall.interfaces = lib.mkIf (!isServer && config.services.tailscale.enable) {
        ${config.services.tailscale.interfaceName}.allowedTCPPorts = config.services.openssh.ports;
      };

      environment.systemPackages = [
        (pkgs.writeShellApplication {
          name = "tailscale-up";
          text = ''
            exec ${lib.getExe config.services.tailscale.package} up --reset ${lib.escapeShellArgs runtimeFlags} "$@"
          '';
        })
      ];
    }
  );
}
