{
  config,
  pkgs,
  allAddresses,
  lib,
  ...
}:

let
  services = allAddresses.hosts.yifuwuqi.services;
  keys = import ../../../secrets/keys.nix;
  remoteBuilderProbes = lib.concatStringsSep "," (
    lib.mapAttrsToList (_: host: "${host.network.vpn.ipv4.host}:${toString host.ssh.listenPort}") (
      lib.filterAttrs (
        name: host: name != "yifuwuqi" && host.nixBuild.enable && host.nixBuild.remoteBuilder
      ) allAddresses.hosts
    )
  );
  nftSet = values: lib.concatStringsSep ", " values;
  privateDestinationSubnets = nftSet allAddresses.privateDestinations.ipv4;
  privateDestinationSubnets6 = nftSet allAddresses.privateDestinations.ipv6;
  # Numeric: the build-time `nft --check` sandbox cannot resolve user/group names.
  noneUid = toString config.users.users.none.uid;
  nixbldGid = toString config.users.groups.nixbld.gid;
in
{
  options.yi.services.forgejoRunner.enable = lib.mkEnableOption "Forgejo Actions runner";

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = config.networking.hostName == "yifuwuqi";
          message = "modules/services/ci/forgejo-runner.nix: may only be imported on yifuwuqi";
        }
      ];
    }
    (lib.mkIf config.yi.services.forgejoRunner.enable {
      # nix-daemon trusts callers by real uid and nix-builder is a trusted-user, so
      # sandboxed jobs must really become `none`; a bwrap user namespace keeps the uid.
      security.wrappers.drop-to-none = {
        source = lib.getExe' pkgs.util-linux "setpriv";
        owner = "none";
        group = "none";
        setuid = true;
        setgid = true;
        permissions = "u+rx,g+x";
      };

      users.users.nix-builder.extraGroups = [ "none" ];

      # Confine both the auto-maintenance `none` user and `nixbld` fixed-output
      # derivation workers (which run in the host network namespace when `none`
      # submits an `outputHash` build to nix-daemon) away from loopback, LAN, and
      # tailnet endpoints while preserving local stub DNS resolution and letting
      # `none` (never `nixbld`) reach yifuwuqi's loopback llama-cpp router.
      networking.nftables.tables.sandbox-egress = {
        family = "inet";
        content = ''
          chain sandbox {
            ip daddr 127.0.0.0/8 meta l4proto { tcp, udp } th dport 53 accept
            ip6 daddr ::1 meta l4proto { tcp, udp } th dport 53 accept
            ip daddr { ${privateDestinationSubnets} } reject
            ip6 daddr { ${privateDestinationSubnets6} } reject
          }

          chain output {
            type filter hook output priority filter; policy accept;
            meta skuid ${noneUid} ip daddr 127.0.0.1 tcp dport ${toString services.llama-cpp.port} accept
            meta skuid ${noneUid} jump sandbox
            meta skgid ${nixbldGid} jump sandbox
          }
        '';
      };

      sops.secrets."tokens/forgejo-runner" = {
        owner = "nix-builder";
      };

      sops.secrets."keys/deploy" = {
        path = keys.paths.ciDeployKey;
        owner = "nix-builder";
        group = "nogroup";
        mode = "0400";
        # No restartUnits: ssh reads the key per connection, and restarting
        # the runner would kill an in-flight CD job mid-deploy of this very
        # host (restartIfChanged = false below covers config changes only).
      };

      systemd.tmpfiles.rules = [
        "d /var/lib/nix-builder/.ssh 0700 nix-builder nogroup -"
      ];

      services.forgejo-runner = {
        instances.yifuwuqi = {
          enable = true;
          hostPackages = [
            pkgs.bash
            pkgs.bubblewrap
            pkgs.coreutils
            pkgs.curl
            pkgs.findutils
            pkgs.gawk
            pkgs.git
            pkgs.gnugrep
            pkgs.gnused
            pkgs.gnutar
            pkgs.jq
            pkgs.nodejs_26
            pkgs.openssh
            pkgs.util-linux
            pkgs.dix
            pkgs.deploy-rs
            config.nix.package
            config.yi.services.nixCache.package
            # ci.yml's audit/eval/build jobs call these by name. The runner PATH is
            # hostPackages, not a nix shell, and flake-checker needs the real clock.
            pkgs.flake-checker
            pkgs.trivy
            pkgs.nix-eval-jobs
            pkgs.nix-fast-build
            # Headless dsh bound to yifuwuqi's local Qwen3.5 9B preset for ci/auto-maintenance.sh.
            # Outer drop-to-none + bwrap owns kernel isolation, so dsh skips nested bwrap.
            (pkgs.writeShellApplication {
              name = "auto-maintenance-dsh";
              runtimeInputs = [
                pkgs.fd
                pkgs.ripgrep
              ];
              text = ''
                export DSH_TELEMETRY_DISABLED=1
                export DSH_PERMISSION_MODE=danger-full-access
                export LLAMA_CPP_API_KEY=local
                exec ${lib.getExe pkgs.deepseek-harness} \
                  --profile headless \
                  --patch ${
                    import ../ai/dsh/patch.nix { inherit lib pkgs; } {
                      name = "auto-maintenance-dsh.patch.yml";
                      localOnly = true;
                      extraRows = [
                        # Throwaway tmpfs session: skip the auxiliary title request so
                        # llama-cpp's single `--parallel 1` slot serves only the repair turn.
                        {
                          id = "session-title-llm";
                          disabled = true;
                        }
                        {
                          id = "session-log-deepseek";
                          disabled = true;
                        }
                        # Nix evaluations and builds routinely exceed dsh's 60s default.
                        {
                          id = "bash-sandbox";
                          config = {
                            timeoutMs = 300000;
                            maxTimeoutMs = 1800000;
                          };
                        }
                      ];
                    }
                  } \
                  "$@"
              '';
            })
          ];
          settings = {
            # Runs audit, eval, split per-job build matrix (offloading via ssh-ng
            # to remote builders with 2-slot local fallback), publish, manual CD,
            # and auto-maintenance.
            runner = {
              capacity = 8;
              labels = [ "native:host" ];
              timeout = "12h";
            };
            server.connections.yifuwuqi = {
              # Loopback: the runner is on-host and its startup Declare is fatal,
              # so it must not depend on the proxy chain being up.
              url = "http://127.0.0.1:${toString services.forgejo.httpPort}";
              uuid = "e6b2db5f-d74b-41bc-866e-1f530f4a26c4";
            };
          };
          secrets = {
            server.connections.yifuwuqi = {
              token_url = config.sops.secrets."tokens/forgejo-runner".path;
            };
          };
        };
      };

      systemd.services."forgejo-runner-yifuwuqi" = {
        # CD deploying yifuwuqi would otherwise kill its own job mid-activation
        restartIfChanged = false;
        wants = [
          "network-online.target"
          "sops-nix.service"
        ];
        after = [
          "forgejo.service"
          "network-online.target"
          "sops-nix.service"
        ];
        # Nix builds need full system access — chroot, mount, /nix/store writes,
        # and process namespacing.
        environment = {
          # Harmonia binds loopback behind local ingress; the runner is on-host.
          NIX_CACHE_INTERNAL_URL = "http://127.0.0.1:${toString services.nix-cache.port}";
          REMOTE_BUILDER_PROBES = remoteBuilderProbes;
        };
        serviceConfig = {
          DynamicUser = lib.mkForce false;
          User = lib.mkForce "nix-builder";
          Group = lib.mkForce "nogroup";
          PrivateUsers = lib.mkForce false;
          ProtectSystem = lib.mkForce false;
          ProtectHome = lib.mkForce false;
          PrivateMounts = lib.mkForce false;
          MemoryDenyWriteExecute = lib.mkForce false;
          # Build jobs yield CPU and disk to interactive load under contention
          # (measured on this runner's host).
          CPUWeight = 50;
          IOWeight = 50;
        };
      };
    })
  ];
}
