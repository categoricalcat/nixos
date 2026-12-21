{
  self,
  inputs,
  lib,
  ...
}:
{
  perSystem =
    { config, pkgs, ... }:
    {
      checks = {
        # Pinned nixos/tests/hydra (Phase 2 steps 1–3 + Phase 3.2).
        hydra-ci = pkgs.testers.runNixOSTest (
          import ./hydra-ci-test.nix {
            inherit (inputs) nixpkgs;
            hydraBridge = config.packages.hydra-bridge;
          }
        );

        # Isolated Harmonia signed cache qualification (Phase 3.3).
        hydra-cache = pkgs.testers.runNixOSTest (
          import ./hydra-cache-test.nix {
            inherit (inputs) nixpkgs;
            hydraBridge = config.packages.hydra-bridge;
          }
        );

        # Manual CD with Hydra gate, deploy-rs, boot/rollback, and zero builds (Phase 4.2).
        hydra-cd = pkgs.testers.runNixOSTest (
          import ./hydra-cd-test.nix {
            inherit (inputs) nixpkgs;
            hydraBridge = config.packages.hydra-bridge;
          }
        );

        nginx-confinement = pkgs.testers.runNixOSTest (
          import ../../modules/services/nginx/confinement-test.nix {
            sopsNix = inputs.sops-nix;
          }
        );

        service-confinement = pkgs.testers.runNixOSTest (
          import ./service-confinement-test.nix {
            sopsNix = inputs.sops-nix;
          }
        );

        gateway-failover = pkgs.testers.runNixOSTest ../../modules/gateway-failover/test.nix;
        dr-recovery = pkgs.testers.runNixOSTest (
          import ../../secrets/test.nix { sopsNix = inputs.sops-nix; }
        );
        arr-vm = pkgs.testers.runNixOSTest (
          import ../../modules/arr/test.nix {
            sopsNix = inputs.sops-nix;
            arrPackage = config.packages.arr;
            torrentIndexerPackage = config.packages.torrent-indexer;
          }
        );

        # Runs hosts/yirukou/networking/dns-recovery.nix against systemd-resolved
        # configured as on yirukou, with a stub standing in for AdGuard (:53) and
        # Unbound (its loopback listener).
        yirukou-dns-recovery =
          let
            allAddresses = import ../../modules/addresses.nix;
            edge = self.nixosConfigurations.yirukou.config;
            unboundPort = toString edge.services.unbound.settings.server.port;
          in
          pkgs.testers.runNixOSTest {
            name = "yirukou-dns-recovery";
            nodes.router = {
              imports = [ ../../hosts/yirukou/networking/dns-recovery.nix ];
              _module.args = {
                inherit allAddresses;
                addresses = allAddresses.hosts.yirukou;
                systemdHardening = (import ../../modules/hardening.nix).baseline;
              };
              services = {
                resolved = { inherit (edge.services.resolved) enable settings; };
                unbound.settings.server.port = edge.services.unbound.settings.server.port;
              };
            };
            testScript = ''
              LOCAL = ["::1", "127.0.0.1"]
              FALLBACK = ["9.9.9.9", "149.112.112.112"]
              DROPIN = "/run/systemd/resolved.conf.d/99-dns-recovery.conf"

              def nameservers():
                  return [
                      line.split()[1]
                      for line in router.succeed("cat /etc/resolv.conf").splitlines()
                      if line.startswith("nameserver ")
                  ]

              def check(expected):
                  # reset-failed also clears the start-rate counter; the timer
                  # runs once a minute, this test starts the unit seven times.
                  router.succeed("systemctl reset-failed dns-recovery.service")
                  router.succeed("systemctl start dns-recovery.service")
                  router.succeed(f"test {'-e' if expected == FALLBACK else '! -e'} {DROPIN}")
                  assert nameservers() == expected, nameservers()

              router.wait_for_unit("systemd-resolved.service")
              router.wait_for_unit("dns-recovery.timer")
              # Manual runs below must not race a timer-triggered one.
              router.succeed("systemctl stop dns-recovery.timer")
              assert nameservers() == LOCAL, nameservers()

              # Nothing answers locally; a second run is a no-op.
              check(FALLBACK)
              check(FALLBACK)

              # /tmp/servfail-<port> makes that listener answer SERVFAIL, which dig
              # still reports with exit status 0.
              router.succeed(
                  """${lib.getExe pkgs.python3} - <<'PY' >/tmp/stub.log 2>&1 &
              import os, select, socket, struct
              listeners = {}
              for port in (53, ${unboundPort}):
                  s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                  s.bind(("127.0.0.1", port))
                  listeners[s] = port
              open("/tmp/stub-ready", "w").close()
              while True:
                  for s in select.select(list(listeners), [], [])[0]:
                      query, peer = s.recvfrom(512)
                      rcode = 2 if os.path.exists(f"/tmp/servfail-{listeners[s]}") else 0
                      s.sendto(query[:2] + struct.pack("!H", 0x8400 | rcode) + query[4:], peer)
              PY"""
              )
              router.wait_for_file("/tmp/stub-ready")
              check(LOCAL)
              check(LOCAL)

              # Unbound failing while AdGuard still answers from its rewrite table.
              router.succeed("touch /tmp/servfail-${unboundPort}")
              check(FALLBACK)
              router.succeed("rm /tmp/servfail-${unboundPort}")
              check(LOCAL)

              router.succeed("touch /tmp/servfail-53")
              check(FALLBACK)
            '';
          };

        # VM test (impermanence plan, Decision 8): boots the yirukou
        # tmpfs-root + /persist layout with its initrd-critical binds and
        # reboots twice, proving mount ordering, canary persistence, modes
        # and machine-id stability before the router is ever touched. The
        # impermanence module rides the host's mkNixosHost wiring, so the
        # test receives it explicitly.
        yirukou-storage = pkgs.testers.runNixOSTest (
          import ../../hosts/yirukou/storage/test.nix {
            inherit (inputs) impermanence;
          }
        );

        # Prove modules/services/nfs/{server,client}.nix operate NFSv4.2-only
        # without rpcbind or v2/v3 statd (zero :111 listeners, TCP 2049 bound
        # strictly to 100.69.0.6, all_squash to yi:yi, and clean systemd state).
        nfs-v4-no-rpcbind =
          let
            # qemu-vm.nix replaces top-level `fileSystems` with `mkVMOverride
            # virtualisation.fileSystems`; remap the real module's `fileSystems`
            # so the VM exercises its exact mounts alongside the default VM root.
            withVmFs =
              path:
              let
                mod = import path;
              in
              lib.mirrorFunctionArgs mod (
                args:
                let
                  res = mod args;
                in
                removeAttrs res [ "fileSystems" ] // { virtualisation.fileSystems = res.fileSystems; }
              );
          in
          pkgs.testers.runNixOSTest {
            name = "nfs-v4-no-rpcbind";
            nodes = {
              server =
                { lib, ... }:
                {
                  imports = [ (withVmFs ../../modules/services/nfs/server.nix) ];
                  _module.args.addresses.network.tailscale = {
                    interface = "eth1";
                    ipv4 = {
                      host = "100.69.0.6";
                      cidr = "100.64.0.0/10";
                    };
                  };
                  virtualisation.vlans = [ 1 ];
                  networking = {
                    # Override the NixOS test driver's auto-assigned 192.168.1.x VLAN IP.
                    interfaces.eth1.ipv4.addresses = lib.mkForce [
                      {
                        address = "100.69.0.6";
                        prefixLength = 10;
                      }
                    ];
                    firewall.interfaces.eth1.allowedTCPPorts = [ 2049 ];
                  };
                  users = {
                    groups.yi.gid = 1000;
                    users.yi = {
                      isNormalUser = true;
                      uid = 1000;
                      group = "yi";
                    };
                  };
                  system.activationScripts.seedTheFiles = ''
                    mkdir -p /home/yi/the.files /srv/shares/the.files /srv/shares/share
                    chown 1000:1000 /home/yi/the.files /srv/shares/share
                    chmod 0775 /srv/shares/share
                    printf 'from-server\n' > /home/yi/the.files/hello
                    chown 1000:1000 /home/yi/the.files/hello
                  '';
                };

              client =
                { lib, ... }:
                {
                  imports = [ (withVmFs ../../modules/services/nfs/client.nix) ];
                  _module.args.allAddresses.hosts.yifuwuqi.network.tailscale.ipv4.host = "100.69.0.6";
                  virtualisation.vlans = [ 1 ];
                  # Override the NixOS test driver's auto-assigned 192.168.1.x VLAN IP.
                  networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
                    {
                      address = "100.69.0.4";
                      prefixLength = 10;
                    }
                  ];
                };
            };

            testScript = ''
              import datetime as dt

              start_all()
              server.wait_for_unit("nfs-server.service")
              server.wait_for_unit("nfs-mountd.service")
              client.wait_for_unit("multi-user.target")

              server.succeed("systemd-analyze verify nfs-server.service nfs-server-retry.service")

              for node in (server, client):
                failed = node.succeed("systemctl --failed --no-legend").strip()
                assert failed == "", f"failed units on {node.name}: {failed}"
                rpcbind_socks = node.succeed("ss -tuln | awk '$5 ~ /:111$/'").strip()
                assert rpcbind_socks == "", f"unexpected :111 listener on {node.name}: {rpcbind_socks}"

              nfs_tcp = server.succeed("ss -tln | awk '$4 ~ /:2049$/ { print $4 }'").strip().splitlines()
              assert nfs_tcp == ["100.69.0.6:2049"], f"expected only 100.69.0.6:2049 TCP, got {nfs_tcp}"
              nfs_udp = server.succeed("ss -uln | awk '$4 ~ /:2049$/'").strip()
              assert nfs_udp == "", f"unexpected UDP 2049 listener: {nfs_udp}"
              versions = server.succeed("cat /proc/fs/nfsd/versions").split()
              for want in ("-3", "-4.0", "+4.1", "+4.2"):
                assert want in versions, f"nfsd versions {versions} lack {want}"

              assert client.succeed("cat /mnt/nfs/the.files/hello").strip() == "from-server"
              client.succeed("printf 'from-client-tf\n' > /mnt/nfs/the.files/probe")
              assert server.succeed("stat -c '%u:%g' /home/yi/the.files/probe").strip() == "1000:1000"
              client.succeed("printf 'from-client\n' > /mnt/nfs/share/probe")
              assert server.succeed("stat -c '%u:%g' /srv/shares/share/probe").strip() == "1000:1000"
              assert server.succeed("cat /srv/shares/share/probe").strip() == "from-client"
              mounts = client.succeed("findmnt -n -o FSTYPE,OPTIONS /mnt/nfs/share")
              assert "nfs4" in mounts and "vers=4.2" in mounts and "proto=tcp" in mounts, f"bad mount opts: {mounts}"

              # Exercise the power-outage retry path: without 100.69.0.6 on eth1,
              # nfs-wait-tailscale-ip times out (30s) and OnFailure=nfs-server-retry.service
              # backs off 30s before re-queuing nfs-server.service, bringing both
              # nfs-server.service and BoundBy=nfs-mountd.service back cleanly.
              server.succeed("systemctl stop nfs-server.service")
              server.succeed("ip addr del 100.69.0.6/10 dev eth1")
              server.succeed("systemctl start --no-block nfs-server.service")
              server.wait_until_succeeds(
                'test "$(systemctl show -p ActiveState --value nfs-server-retry.service)" = "activating"',
                timeout=dt.timedelta(seconds=60),
              )
              server.succeed("ip addr add 100.69.0.6/10 dev eth1")
              server.wait_until_succeeds(
                'test "$(systemctl show -p ActiveState --value nfs-server.service)" = "active"',
                timeout=dt.timedelta(seconds=90),
              )
              server.wait_for_unit("nfs-mountd.service")
              failed_after = server.succeed("systemctl --failed --no-legend").strip()
              assert failed_after == "", f"failed units after retry recovery: {failed_after}"
              nfs_tcp_after = server.succeed("ss -tln | awk '$4 ~ /:2049$/ { print $4 }'").strip().splitlines()
              assert nfs_tcp_after == ["100.69.0.6:2049"], f"expected only 100.69.0.6:2049 TCP after retry, got {nfs_tcp_after}"
            '';
          };

        # A3: the ai-gate behavior matrix (modules/services/ssh/scripts/).
        ai-gate = pkgs.runCommand "check-ai-gate" { } ''
          bash ${../../modules/services/ssh/scripts/ai-gate-test.sh} ${../../modules/services/ssh/scripts/ai-gate.sh}
          touch "$out"
        '';

        # Plan Stage 5b/5c: ML-DSA-87 mTLS interop matrix, frozen example-tested
        # against the locked runtimes. The prometheus leg asserts the CURRENT
        # upstream block (go1.27 omits ML-DSA from signature_algorithms_cert,
        # go.dev/issue/82536) — it flips to failing the moment Go fixes it,
        # re-triggering the Stage 5c PQ CA cutover.
        pq-mtls-interop =
          let
            edge = self.nixosConfigurations.yirukou.config.services.nginx.package;
            central = self.nixosConfigurations.yifuwuqi.config.services;
          in
          pkgs.runCommand "check-pq-mtls-interop"
            {
              nativeBuildInputs = with pkgs; [
                openssl
                curl
                jq
                gnugrep
              ];
            }
            ''
              bash ${../../modules/services/mtls/interop-test.sh} \
                ${lib.getExe edge} \
                ${lib.getExe central.vector.package} \
                ${lib.getExe central.prometheus.package}
              touch "$out"
            '';

        # Exercise the pinned router's INI parser without a GPU, model downloads or inference.
        llama-cpp-presets =
          let
            inherit (self.nixosConfigurations) yifuwuqi yitaishi;
            presets =
              system: enabled:
              if system.config.services.llama-cpp-node.enableTrialPresets == enabled then
                system.config.system.build.llamaCppPresets
              else
                (system.extendModules {
                  modules = [ { services.llama-cpp-node.enableTrialPresets = lib.mkForce enabled; } ];
                }).config.system.build.llamaCppPresets;
          in
          pkgs.runCommand "check-llama-cpp-presets"
            {
              nativeBuildInputs = [
                pkgs.curl
                pkgs.python3
              ];
              server = lib.getExe' yifuwuqi.config.system.build.llamaCpp "llama-server";
            }
            ''
              export HOME="$TMPDIR" LLAMA_CACHE="$TMPDIR"
              python - <<'PY'
              import configparser, json, os, subprocess

              def render(path):
                  sock = os.path.basename(path) + ".sock"
                  with subprocess.Popen([os.environ["server"], "--host", sock, "--offline",
                                         "--no-models-autoload", "--no-ui", "--models-preset", path]) as router:
                      try:
                          rows = json.loads(subprocess.check_output([
                              "curl", "-fs", "--retry", "5", "--retry-all-errors", "--retry-delay", "1",
                              "--max-time", "3", "--unix-socket", sock, "http://localhost/models"
                          ]))["data"]
                      finally:
                          router.terminate()
                  result = configparser.ConfigParser()
                  for row in rows:
                      assert row["status"]["value"] == "unloaded", row["id"]
                      result.read_string(row["status"]["preset"])
                  return result

              def check(base, trial, agent, rp, idle, cache):
                  assert set(base.sections()) == {agent, rp}
                  for name in base.sections():
                      assert dict(base[name]) == dict(trial[name])
                      assert base[name].getint("sleep-idle-seconds") == idle
                      assert base[name].getint("cache-ram") == cache
                      assert base[name]["fit"] == "off"
                  assert base[agent].getfloat("temperature") == 1 and base[agent].getfloat("top-p") == 0.95
                  assert base[agent].getint("top-k") == 20 and base[agent].getfloat("min-p") == 0
                  for name in trial.sections():
                      assert "chat-template-kwargs" not in trial[name] and not name.endswith("-no-kwargs")
                      if name.startswith(rp):
                          assert trial[name]["reasoning"] == "off" and trial[name]["reasoning-budget"] == "0"
                          assert "spec-type" not in trial[name]

              local = render("${presets yifuwuqi false}")
              small = render("${presets yifuwuqi true}")
              check(local, small, "qwen3.5-9b", "starry-ocean-12b-uncensored", 300, 512)
              mtp9 = "qwen3.5-9b-mtp"
              assert all("override-tensor" not in small[name] and ("spec-type" not in small[name] or name == mtp9) for name in small.sections())
              assert small[mtp9]["spec-type"] == "draft-mtp" and small[mtp9].getint("spec-draft-n-max") == 2
              assert set(small.sections()) - set(local.sections()) == (
                  {"qwen3.5-9b-" + s for s in ("UD-Q4_K_XL", "Q4_K_M", "UD-Q5_K_XL", "mtp", "gemma4-12b-qat")}
                  | {"starry-ocean-12b-uncensored-" + s for s in ("i1-Q4_K_M", "i1-Q5_K_M", "hauhau-qat")}
              )
              assert local["qwen3.5-9b"]["hf-repo"].endswith(":Q6_K")
              assert local["starry-ocean-12b-uncensored"]["hf-repo"].endswith(":i1-Q6_K")
              assert small["qwen3.5-9b-UD-Q4_K_XL"]["hf-repo"].endswith(":UD-Q4_K_XL")
              assert small["starry-ocean-12b-uncensored-i1-Q4_K_M"]["hf-repo"].endswith(":i1-Q4_K_M")

              workstation = render("${presets yitaishi false}")
              mtp = render("${presets yitaishi true}")
              qwen = "qwen4-35b-a3b"
              check(workstation, mtp, qwen, "cyrogen-vesper-31b-uncensored", 900, 2048)
              assert workstation[qwen]["load-mode"] == "mmap" and workstation[qwen]["lazy-mode"] == "on"
              assert workstation[qwen]["override-tensor"] == "per_layer_token_embd=CPU"
              assert workstation[qwen]["reasoning-effort"] == "xhigh"
              assert workstation[qwen].getint("ctx-size") == 98304
              assert workstation[qwen]["spec-type"] == "draft-mtp"
              assert workstation[qwen].getint("spec-draft-n-max") == 2
              assert set(mtp.sections()) - set(workstation.sections()) == (
                  {qwen + s for s in ("-no-mtp", "-mtp3", "-qwen38-27b")}
                  | {"cyrogen-vesper-31b-uncensored-" + s for s in ("artemis", "dark-orthia")}
              )
              # Alternatives are other models: Qwen4's lookup-table and MTP flags must not leak in.
              assert not {"load-mode", "lazy-mode", "override-tensor", "spec-type", "spec-draft-n-max"} & set(mtp[qwen + "-qwen38-27b"])
              assert dict(mtp[qwen + "-mtp3"]) == dict(workstation[qwen]) | {"spec-draft-n-max": "3"}
              assert dict(mtp[qwen + "-no-mtp"]) == {
                  k: v for k, v in workstation[qwen].items() if k not in ("spec-type", "spec-draft-n-max")
              }
              PY
              touch "$out"
            '';

        sillytavern-settings-overlay =
          let
            yifuwuqiSt = self.nixosConfigurations.yifuwuqi;
            inherit (yifuwuqiSt.config.yi.services.sillytavern) package settingsOverlay;
            baseline = yifuwuqiSt.extendModules {
              modules = [ { yi.services.sillytavern.presetBase = lib.mkForce null; } ];
            };
            inherit (baseline.config.yi.services.sillytavern.settingsOverlay) presets;
            stRoot = "${package}/lib/node_modules/sillytavern";
            stDefaultSettings = "${stRoot}/default/content/settings.json";
            inherit (yifuwuqiSt.config.yi.services.sillytavern) tools;
            checks = "${tools}/lib/sillytavern";
          in
          pkgs.runCommand "check-sillytavern-settings-overlay"
            {
              inherit (yifuwuqiSt.config.systemd.services.sillytavern.environment)
                YI_SILLYTAVERN_LLAMA_ROUTES
                ;
              nativeBuildInputs = [
                pkgs.nodejs_26
              ];
            }
            ''
              for overlay in ${settingsOverlay.file} ${baseline.config.yi.services.sillytavern.settingsOverlay.file}; do
                node ${checks}/settings-overlay.check.ts \
                  ${lib.getExe' tools "sillytavern-settings-overlay"} ${stDefaultSettings} "$overlay"
              done
              node ${checks}/community-preset.check.ts \
                ${lib.escapeShellArg settingsOverlay.communityBase} \
                ${lib.escapeShellArg settingsOverlay.communityBias} ${settingsOverlay.file} ${settingsOverlay.presets} ${presets}
              node ${checks}/logit-bias.check.ts ${stRoot} ${
                (pkgs.formats.yaml { }).generate "sillytavern-check-config.yaml"
                  yifuwuqiSt.config.yi.services.sillytavern.config
              } ${settingsOverlay.file}
              touch "$out"
            '';

        sillytavern-theme-font =
          let
            inherit (self.nixosConfigurations.yifuwuqi.config.yi.services.sillytavern) themeFont;
          in
          pkgs.runCommand "check-sillytavern-theme-font"
            {
              nativeBuildInputs = [
                pkgs.nodejs_26
              ];
            }
            ''
              node ${themeFont.package}/lib/sillytavern/theme-font.check.ts \
                ${lib.getExe' themeFont.package "sillytavern-theme-font"} \
                ${themeFont.file}
              touch "$out"
            '';

        dsh-auto-continue =
          let
            src = lib.fileset.toSource {
              root = ../../modules/services/dsh;
              fileset = lib.fileset.unions [
                ../../modules/services/dsh/auto-continue-max-tokens.mjs
                ../../modules/services/dsh/auto-continue-max-tokens.test.mjs
              ];
            };
          in
          pkgs.runCommand "check-dsh-auto-continue"
            {
              nativeBuildInputs = [ pkgs.nodejs_26 ];
            }
            ''
              node --test ${src}/auto-continue-max-tokens.test.mjs
              touch "$out"
            '';

        # Verify both DSH patch consumers on yifuwuqi compose without `not found`
        # warnings on stderr:
        # 1. Home Manager `.dsh/cordis.patch.yml` into `--profile web` (emitting
        #    both cross-GPU offload rows: `session-title-llm` and
        #    `subagent-model-selection-settings`).
        # 2. `auto-maintenance-dsh` into `--profile headless` (`localOnly = true`:
        #    `session-title-llm` disabled, `local` present, `yitaishi` absent).
        # Both disable the built-in Web provider rows and host `tool-web`.
        dsh-patch-compose =
          let
            yifuwuqiCfg = self.nixosConfigurations.yifuwuqi.config;
            patch = yifuwuqiCfg.home-manager.users.yi.home.file.".dsh/cordis.patch.yml".source;
            dshRoot = "${pkgs.deepseek-harness}/libexec/dsh";
            adapter = "${dshRoot}/packages/llm/llm-pi-ai";
            autoMaintenanceDsh =
              lib.findFirst (p: lib.getName p == "auto-maintenance-dsh")
                (throw "dsh-patch-compose: auto-maintenance-dsh missing from yifuwuqi runner hostPackages")
                yifuwuqiCfg.services.forgejo-runner.instances.yifuwuqi.hostPackages;
            expectedTitle = pkgs.writeText "expected-session-title-llm.yml" ''
              - id: session-title-llm
                name: '@deepseek-ai/dsh-session-title-first-prompt-llm'
                config:
                  maxInputBytes: 4096
                  maxOutputTokens: 4096
                  model: qwen3.5-9b
                  provider: local
                  targetCjkCharacters: 10
                  targetWords: 5
                  timeoutMs: 60000
            '';
            expectedSubagent = pkgs.writeText "expected-subagent-model-selection-settings.yml" ''
              - id: subagent-model-selection-settings
                name: '@deepseek-ai/dsh-tool-subagent/model-selection-settings'
                config:
                  allowedModels:
                    - model: qwen3.5-9b
                      provider: local
                    - model: qwen4-35b-a3b
                      provider: yitaishi
                  enabled: true
            '';
          in
          pkgs.runCommand "check-dsh-patch-compose"
            {
              nativeBuildInputs = [
                pkgs.diffutils
                pkgs.gawk
              ];
            }
            ''
              extract_row() {
                awk -v target="- id: $1" '$0 == target { p=1; print; next } /^(- |# )/ { p=0 } p' "$2"
              }
              check_no_stderr() {
                if [ -s "$1" ]; then
                  cat "$1" >&2
                  exit 1
                fi
              }

              mkdir -p "$TMPDIR/web-home" "$TMPDIR/headless-home"
              HOME="$TMPDIR/web-home" ${lib.getExe pkgs.deepseek-harness} \
                --profile web --patch ${patch} --dump-config >web.yml 2>web.err
              check_no_stderr web.err
              extract_row session-title-llm web.yml >title.yml
              extract_row subagent-model-selection-settings web.yml >subagent.yml
              diff -u ${expectedTitle} title.yml
              diff -u ${expectedSubagent} subagent.yml

              # Check the wire body, not just the menu: qwen-chat-template collapses all enabled levels.
              extract_row llm-pi-ai web.yml >providers.yml
              ${lib.getExe pkgs.nodejs_24} --input-type=module <<'JS'
              import assert from "node:assert/strict";
              import { readFileSync } from "node:fs";
              import { load } from "${dshRoot}/node_modules/js-yaml/dist/js-yaml.mjs";
              import { resolveRouteModels } from "${adapter}/src/catalog.ts";
              import { getSupportedThinkingLevels } from "${adapter}/src/models.ts";
              import { streamSimple } from "${adapter}/node_modules/@earendil-works/pi-ai/dist/api/openai-completions.js";

              const [{ config: { providers } }] = load(readFileSync("providers.yml", "utf8"));
              assert.equal(providers.yitaishi.reasoning, "xhigh");
              for (const [provider, levels] of Object.entries({ local: ["off", "high"], yitaishi: ["off", "low", "high", "xhigh"] })) {
                const [model] = resolveRouteModels({ provider, ...providers[provider] }).models;
                assert.deepEqual(getSupportedThinkingLevels(model), levels);
                for (const level of levels) {
                  let body;
                  await streamSimple(model, { messages: [] }, {
                    apiKey: "unused",
                    reasoning: level === "off" ? undefined : level,
                    onPayload(payload) { body = payload; throw new Error("stop before dispatch"); },
                    fetch: () => assert.fail("unexpected network call"),
                  }).result();
                  if (provider === "local") assert.equal(body.chat_template_kwargs.enable_thinking, level !== "off");
                  else assert.equal(body.reasoning_effort, level);
                }
              }
              JS

              HOME="$TMPDIR/headless-home" ${lib.getExe autoMaintenanceDsh} \
                --dump-config >headless.yml 2>headless.err
              check_no_stderr headless.err
              extract_row session-title-llm headless.yml | awk '/^  disabled: true$/ { ok=1 } END { exit !ok }'
              extract_row llm-pi-ai headless.yml | awk '/^      local:$/ { loc=1 } /^      yitaishi:$/ { rem=1 } END { exit !(loc && !rem) }'

              for row in web-search-deepseek web-deepseek-api web-fetch-http tool-web; do
                for dump in web.yml headless.yml; do
                  extract_row "$row" "$dump" | awk '/^  disabled: true$/ { ok=1 } END { exit !ok }'
                done
              done

              touch "$out"
            '';
      };
    };
}
