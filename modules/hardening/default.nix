# The shared systemd hardening baseline, custom-unit inventory (`units`), and
# upstream-unit allowlist (`upstreamAllowlist`). Custom units in `units` either
# satisfy every baseline key (scalar keys equal it; RestrictAddressFamilies may
# be a subset; SystemCallFilter may only append `~` deny groups), carry `minus`
# with the exact keys they drop/weaken and why, or are `exempt` with a reason.
# An entry with no keys means "full baseline, no exceptions". Upstream-hardened
# units belong in `upstreamAllowlist` with a short disposition reason so newly
# added custom units cannot bypass the inventory.
let
  contract = import ./contract.nix;
  servarrMinus = {
    minus = [
      "ProtectSystem"
      "MemoryDenyWriteExecute"
      "SystemCallFilter"
      "ProcSubset"
    ];
    why = "writes /persist/media, JITs, needs @chown, and reads non-pid /proc; upstream lidarr/readarr/prowlarr modules set none of the baseline (modules/arr/services.nix)";
    confine = false;
    confineWhy = "writes large /persist/media trees via upstream .NET runtime; outside Phase 3b custom-exposed scope";
  };
  nodeMinus = {
    minus = [
      "MemoryDenyWriteExecute"
      "SystemCallFilter"
      "ProcSubset"
    ];
    why = "Node.js JIT needs writable executable mappings, its fs layer uses @chown, and it reads non-pid /proc (modules/arr/reconcile.nix, modules/arr/seerr.nix, modules/services/ai/sillytavern/default.nix)";
    confine = false;
    confineWhy = "internal loopback Arr automation / upstream seerr; outside Phase 3b custom-exposed scope";
  };
  agentMinus = {
    # Bind only the selected home and leave interactive IPC intact on stop.
    minus = [
      "ProtectHome"
      "RemoveIPC"
      "ProtectSystem"
      "PrivateDevices"
      "RestrictNamespaces"
      "MemoryDenyWriteExecute"
      "SystemCallFilter"
      "ProcSubset"
    ];
    why = "Agent runtimes spawn PTYs, JIT code and run developer tools. ProcSubset=pid hides required non-pid files. The baseline syscall filter blocks bwrap mounts, pivot_root, capset and libuv copyfile (modules/services/ai/opencode.nix, modules/services/ai/dsh/default.nix).";
    confine = false;
    confineWhy = "Interactive agent daemons run host developer tools in the selected home and nested sandboxes.";
  };
  gpuMinus = {
    minus = [
      "PrivateDevices"
      "ProcSubset"
    ];
    why = "Vulkan needs the DRM render node and non-pid /proc (modules/services/ai/{llama-cpp,sd-cpp}.nix)";
    confine = false;
    confineWhy = "GPU inference requires real DRM render nodes under /dev/dri";
  };
  smartdMinus = {
    minus = [
      "CapabilityBoundingSet"
      "PrivateDevices"
    ];
    why = "SMART transports need CAP_SYS_RAWIO and real disk nodes (modules/server-settings.nix)";
    confine = false;
    confineWhy = "SMART monitoring requires real block device nodes under /dev";
  };
  wanMonitorMinus = {
    minus = [
      "CapabilityBoundingSet"
      "AmbientCapabilities"
      "RestrictAddressFamilies"
      "SystemCallFilter"
    ];
    why = "manages default/probe routes, conntrack flushes, TCP socket destroys, and raw ICMP probes via AF_NETLINK + CAP_NET_ADMIN/CAP_NET_RAW (ambient as well as bounding), and iputils ping calls capset to drop capabilities (modules/gateway-failover/default.nix)";
    confine = false;
    confineWhy = "mutates host netns routes, conntrack, and networkd lease state";
  };
  vectorMinus = {
    minus = [ "ProcSubset" ];
    why = "journald source spawns journalctl, which reads /proc/sys/kernel/random/boot_id (modules/services/observe/monitoring/promtail.nix)";
    confine = true;
  };
  idleUnloadSpec = {
    confine = false;
    confineWhy = "loopback curl+jq helper with IPAddressAllow=localhost; outside Phase 3b scope";
  };
  dnsRecoverySpec = {
    confine = false;
    confineWhy = "manages /run/systemd/resolved.conf.d/99-dns-recovery.conf and reloads systemd-resolved during primary resolver outages";
  };
  reason = {
    chrony = "upstream chrony";
    exporter = "upstream prometheus exporter";
    fstrim = "upstream fstrim timer";
    lastlog = "upstream util-linux lastlog import";
    nginx = "upstream nginx sandbox; confinement lives in modules/services/ingress/nginx";
    nscd = "upstream nscd";
    redis = "upstream redis";
    sshd = "upstream OpenSSH";
    tailscale = "upstream tailscaled";
    vconsole = "NixOS vconsole reload unit";
  };
in
{
  inherit contract;

  baseline = {
    CapabilityBoundingSet = "";
    AmbientCapabilities = "";
    NoNewPrivileges = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateTmp = true;
    PrivateDevices = true;
    PrivateMounts = true;
    ProtectClock = true;
    ProtectHostname = true;
    ProtectKernelLogs = true;
    ProtectKernelModules = true;
    ProtectKernelTunables = true;
    ProtectControlGroups = true;
    ProtectProc = "invisible";
    ProcSubset = "pid";
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_INET"
      "AF_INET6"
    ];
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    RemoveIPC = true;
    LockPersonality = true;
    MemoryDenyWriteExecute = true;
    SystemCallArchitectures = "native";
    SystemCallErrorNumber = "EPERM";
    SystemCallFilter = [
      "@system-service"
      "~@privileged"
    ];
  };

  units = {
    yifuwuqi = {
      cadvisor = {
        minus = [
          "CapabilityBoundingSet"
          "ProtectHome"
          "ProtectProc"
          "ProcSubset"
          "RestrictAddressFamilies"
          "RestrictNamespaces"
        ];
        why = "must see every PID and the rest of /proc, enter container namespaces, read /home for fs stats, and open AF_NETLINK; capabilities stay unset for delegated cgroup reads (modules/services/observe/monitoring/workload-metrics.nix)";
        confine = false;
        confineWhy = "reads host cgroups, mount tables, /home, and container namespaces";
      };
      docs.confine = true;
      docs-watcher.confine = true;
      dufs-auth = {
        confine = false;
        confineWhy = "oneshot credential renderer reading LoadCredential only; outside Phase 3b scope";
      };
      firecrawl-mcp = {
        inherit (nodeMinus) minus;
        why = "the bridge launches the Node.js MCP server, which needs executable JIT mappings, non-PID procfs, and libuv file syscalls (modules/services/ai/firecrawl.nix)";
        confine = true;
      };
      lidarr = servarrMinus;
      prowlarr = servarrMinus;
      arr-reconcile = nodeMinus;
      bitmagnet-prune = {
        confine = false;
        confineWhy = "daily psql size-cap pruner over /run/bitmagnet-pg Unix socket with IPAddressDeny=any; outside Phase 3b scope";
      };
      qbittorrent-trackers = {
        confine = false;
        confineWhy = "daily curl+jq tracker refresh fetching GitHub over HTTPS and posting to loopback qBittorrent; outside Phase 3b scope";
      };
      digarr = nodeMinus // {
        why = "Bun JIT needs writable executable mappings, reads non-pid /proc, and its fs layer uses @chown (modules/arr/digarr.nix)";
        confineWhy = "Bun server reading /run/postgresql socket and loopback Lidarr/Jellyfin/llama-cpp/slskd; outside Phase 3b scope";
      };
      digarr-reconcile = nodeMinus;
      jellyfin-reconcile = nodeMinus;
      seerr = nodeMinus;
      llama-cpp = gpuMinus;
      llama-cpp-idle-unload = idleUnloadSpec;
      loki = {
        minus = [
          "RestrictAddressFamilies"
          "ProcSubset"
        ];
        why = "Go ring/memberlist interface autodetect needs AF_NETLINK, and the process reads non-pid /proc (modules/services/observe/monitoring/loki.nix)";
        confine = true;
      };
      loki-tailnet-proxy.confine = true;
      vector = vectorMinus;
      opencode = agentMinus;
      dsh = {
        minus = agentMinus.minus ++ [
          "ProtectKernelTunables"
          "ProtectKernelLogs"
          "ProtectHostname"
        ];
        why = "${agentMinus.why}; its bwrap sandbox mounts a fresh /proc for a PID namespace, which the kernel refuses while locked overmounts (/proc/sys, /proc/kmsg, /proc/sys/kernel/hostname, ...) cover the unit's /proc, so ProtectHostname=private keeps only the UTS namespace (modules/services/ai/dsh/default.nix)";
        confine = false;
        inherit (agentMinus) confineWhy;
      };
      sillytavern = nodeMinus // {
        confine = true;
      };
      soularr = {
        confine = false;
        confineWhy = "periodic timer syncing /persist/media/downloads/soulseek over loopback; outside Phase 3b scope";
      };
      smartd = smartdMinus;
      wan-monitor = wanMonitorMinus;
      dns-recovery = dnsRecoverySpec;
      cockpit.exempt = "upstream ships its own set; PAM logins need setuid paths (modules/services/observe/cockpit.nix)";
      podman.exempt = "rootful container runtime needs capabilities, namespaces and real /dev (modules/virtualisation/podman.nix)";
    }
    // (
      if (import ../addresses.nix).hosts.yifuwuqi.services ? readarr then
        { readarr = servarrMinus; }
      else
        { }
    );

    yirukou = {
      dns-recovery = dnsRecoverySpec;
      goaccess.confine = true;
      prometheus-adguard-exporter.confine = true;
      vector = vectorMinus;
      smartd = smartdMinus;
      wan-monitor = wanMonitorMinus;
    };

    yitaishi = {
      llama-cpp = gpuMinus;
      llama-cpp-idle-unload = idleUnloadSpec;
      sd-cpp = gpuMinus;
      sd-cpp-fetch = {
        confine = false;
        confineWhy = "one-shot HuggingFace weight downloader writing CacheDirectory; outside Phase 3b scope";
      };
      vector = vectorMinus;
    };

    yixiaoqing = { };
  };

  # Long-running upstream units the completeness contract accepts without our
  # spread. A row whose unit leaves the target set fails the contract.
  upstreamAllowlist = {
    yifuwuqi = {
      authelia = "upstream Authelia";
      bazarr = "upstream bazarr; only the media-path override, not the servarr spread";
      chronyd = reason.chrony;
      dufs = "upstream dufs; dufs-auth is the inventoried companion";
      fail2ban = "upstream fail2ban";
      forgejo = "upstream forgejo";
      forgejo-runner-yifuwuqi = "upstream forgejo-runner";
      inherit (reason) fstrim;
      fwupd-refresh = "upstream fwupd refresh timer";
      grafana = "upstream grafana";
      homepage-dashboard = "upstream homepage-dashboard";
      jellyfin = "upstream jellyfin";
      lastlog2-import = reason.lastlog;
      nfs-server = "upstream nfs-server; our module only sets nfsd policy";
      inherit (reason) nginx;
      inherit (reason) nscd;
      prometheus = "upstream prometheus";
      prometheus-blackbox-exporter = reason.exporter;
      prometheus-fail2ban-exporter = reason.exporter;
      prometheus-node-exporter = reason.exporter;
      prometheus-postgres-exporter = reason.exporter;
      prometheus-process-exporter = reason.exporter;
      prometheus-redis-exporter = reason.exporter;
      prometheus-smartctl-exporter = reason.exporter;
      prometheus-smokeping-exporter = reason.exporter;
      prometheus-systemd-exporter = reason.exporter;
      radarr = "upstream radarr; the servarr spread covers lidarr/readarr/prowlarr";
      inherit (reason) redis;
      reload-systemd-vconsole-setup = reason.vconsole;
      searx = "upstream searx";
      sonarr = "upstream sonarr; the servarr spread covers lidarr/readarr/prowlarr";
      inherit (reason) sshd;
      tailscaled = reason.tailscale;
      tor = "upstream tor";
    };
    yirukou = {
      adguardhome = "upstream AdGuard Home";
      chronyd = reason.chrony;
      kea-dhcp4-server = "upstream Kea DHCPv4";
      lastlog2-import = reason.lastlog;
      inherit (reason) nginx;
      inherit (reason) nscd;
      prometheus-blackbox-exporter = reason.exporter;
      prometheus-nginx-exporter = reason.exporter;
      prometheus-node-exporter = reason.exporter;
      prometheus-process-exporter = reason.exporter;
      prometheus-redis-exporter = reason.exporter;
      prometheus-smartctl-exporter = reason.exporter;
      prometheus-smokeping-exporter = reason.exporter;
      prometheus-systemd-exporter = reason.exporter;
      prometheus-unbound-exporter = reason.exporter;
      inherit (reason) redis;
      reload-systemd-vconsole-setup = reason.vconsole;
      inherit (reason) sshd;
      tailscaled = reason.tailscale;
      unbound = "upstream unbound";
    };
    yitaishi = {
      NetworkManager = "upstream NetworkManager";
      NetworkManager-dispatcher = "upstream NetworkManager dispatcher";
      accounts-daemon = "upstream accountsservice";
      bluetooth = "upstream bluez";
      chronyd = reason.chrony;
      coolercontrold = "upstream CoolerControl";
      cups-browsed = "upstream cups-browsed";
      das_watchdog = "upstream das_watchdog realtime helper";
      docker = "upstream docker daemon; container namespaces and a real /dev";
      inherit (reason) fstrim;
      greetd = "upstream greetd";
      lactd = "upstream LACT";
      lastlog2-import = reason.lastlog;
      nordvpnd = "upstream NordVPN daemon";
      inherit (reason) nscd;
      prometheus-node-exporter = reason.exporter;
      reload-systemd-vconsole-setup = reason.vconsole;
      inherit (reason) sshd;
      tailscaled = reason.tailscale;
      tuned = "upstream tuned";
      tuned-ppd = "upstream tuned-ppd";
      wpa_supplicant = "upstream wpa_supplicant";
    };
    yixiaoqing = {
      NetworkManager = "upstream NetworkManager";
      NetworkManager-dispatcher = "upstream NetworkManager dispatcher";
      accounts-daemon = "upstream accountsservice";
      bluetooth = "upstream bluez";
      chronyd = reason.chrony;
      docker = "upstream docker daemon; container namespaces and a real /dev";
      inherit (reason) fstrim;
      greetd = "upstream greetd";
      lastlog2-import = reason.lastlog;
      inherit (reason) nscd;
      reload-systemd-vconsole-setup = reason.vconsole;
      inherit (reason) sshd;
      tailscaled = reason.tailscale;
      thermald = "upstream thermald";
      thinkfan = "upstream thinkfan";
      thinkfan-sleep = "upstream thinkfan sleep helper";
      thinkfan-wakeup = "upstream thinkfan wakeup helper";
      tlp = "upstream TLP";
      tlp-pd = "upstream tlp-pd";
      tlp-sleep = "upstream tlp-sleep";
      wpa_supplicant = "upstream wpa_supplicant";
    };
  };
}
