# The shared systemd hardening baseline and the inventory the
# hardening-baseline contract (nix/checks/contracts/fleet.nix) enforces: custom long-running
# units either satisfy every baseline key (scalar keys equal it;
# RestrictAddressFamilies may be a subset; SystemCallFilter may only append `~`
# deny groups), or carry `minus` with the exact keys they drop/weaken and why,
# or are `exempt` with a reason. An entry with no keys means "full baseline, no
# exceptions". Upstream-hardened units (nginx, postgresql, exporters, forgejo,
# ...) are deliberately absent: the contract guards our attrset spreads
# (modules using the `_module.args.systemdHardening` convention), not
# upstream's own hardening choices.
let
  servarrMinus = {
    minus = [
      "ProtectSystem"
      "MemoryDenyWriteExecute"
      "SystemCallFilter"
    ];
    why = "writes /persist/media, JITs, and needs @chown; upstream lidarr/readarr/prowlarr modules set none of the baseline (packages/arr/services.nix)";
  };
  nodeMinus = {
    minus = [
      "MemoryDenyWriteExecute"
      "SystemCallFilter"
    ];
    why = "Node.js JIT needs writable executable mappings and its fs layer uses @chown (packages/arr/reconcile.nix, packages/arr/seerr.nix, modules/services/ai/sillytavern/default.nix)";
  };
  agentMinus = {
    minus = [
      "ProtectSystem"
      "ProtectHome"
      "PrivateDevices"
      "RestrictNamespaces"
      "MemoryDenyWriteExecute"
      "SystemCallFilter"
    ];
    why = "agent runtime reads/writes its home tree (ProtectSystem=full), spawns PTYs, JITs, and runs arbitrary user commands whose children (bwrap sandbox in dsh: @mount, pivot_root, capset; libuv copyfile: @chown) would die with SIGSYS under the baseline filter (modules/services/{opencode,dsh}.nix)";
  };
  gpuMinus = {
    minus = [ "PrivateDevices" ];
    why = "Vulkan needs the DRM render node (modules/services/ai/{llama-cpp,sd-cpp}.nix)";
  };
  smartdMinus = {
    minus = [
      "CapabilityBoundingSet"
      "PrivateDevices"
    ];
    why = "SMART transports need CAP_SYS_RAWIO and real disk nodes (modules/server-settings.nix)";
  };
  wanMonitorMinus = {
    minus = [
      "CapabilityBoundingSet"
      "RestrictAddressFamilies"
      "SystemCallFilter"
    ];
    why = "manages default/probe routes, conntrack flushes, TCP socket destroys, and raw ICMP probes via AF_NETLINK + CAP_NET_ADMIN/CAP_NET_RAW, and iputils ping calls capset to drop capabilities (packages/gateway-failover/default.nix)";
  };
in
{
  baseline = {
    CapabilityBoundingSet = "";
    NoNewPrivileges = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectClock = true;
    ProtectHostname = true;
    ProtectKernelLogs = true;
    ProtectKernelModules = true;
    ProtectKernelTunables = true;
    ProtectControlGroups = true;
    ProtectProc = "invisible";
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_INET"
      "AF_INET6"
    ];
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    MemoryDenyWriteExecute = true;
    SystemCallArchitectures = "native";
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
          "RestrictAddressFamilies"
          "RestrictNamespaces"
        ];
        why = "must see every PID, enter container namespaces, read /home for fs stats, and open AF_NETLINK; capabilities stay unset for delegated cgroup reads (modules/services/monitoring/workload-metrics.nix)";
      };
      docs = { };
      docs-watcher = { };
      dufs-auth = { };
      lidarr = servarrMinus;
      readarr = servarrMinus;
      prowlarr = servarrMinus;
      arr-reconcile = nodeMinus;
      seerr = nodeMinus;
      llama-cpp = gpuMinus;
      llama-cpp-idle-unload = { };
      loki = {
        minus = [ "RestrictAddressFamilies" ];
        why = "Go ring/memberlist interface autodetect needs AF_NETLINK (modules/services/monitoring/loki.nix)";
      };
      vector = { };
      opencode = agentMinus;
      dsh = {
        minus = agentMinus.minus ++ [
          "ProtectKernelTunables"
          "ProtectKernelLogs"
          "ProtectHostname"
        ];
        why = "${agentMinus.why}; its bwrap sandbox mounts a fresh /proc for a PID namespace, which the kernel refuses while locked overmounts (/proc/sys, /proc/kmsg, /proc/sys/kernel/hostname, ...) cover the unit's /proc, so ProtectHostname=private keeps only the UTS namespace (modules/services/dsh/default.nix)";
      };
      sillytavern = nodeMinus;
      smartd = smartdMinus;
      wan-monitor = wanMonitorMinus;
      cockpit.exempt = "upstream ships its own set; PAM logins need setuid paths (modules/services/cockpit.nix)";
      podman.exempt = "rootful container runtime needs capabilities, namespaces and real /dev (modules/virtualisation/podman.nix)";
    };

    yirukou = {
      goaccess = { };
      vector = { };
      smartd = smartdMinus;
      wan-monitor = wanMonitorMinus;
    };

    yitaishi = {
      llama-cpp = gpuMinus;
      llama-cpp-idle-unload = { };
      sd-cpp = gpuMinus;
      sd-cpp-fetch = { };
    };
  };
}
