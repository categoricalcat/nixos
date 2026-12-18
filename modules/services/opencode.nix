{
  pkgs,
  lib,
  config,
  allAddresses,
  systemdHardening,
  ...
}:

let
  opencodeHome = config.users.users.yi.home;
  opencodeConfigHome = "${opencodeHome}/.config";
  opencodeConfigPath = "${opencodeConfigHome}/opencode/opencode.json";
  host = allAddresses.hosts.${config.networking.hostName};
  ingressCredential = "opencode-ingress-credential";
in
{
  options.services.opencode = {
    enable = lib.mkEnableOption "Opencode Serve daemon";
  };

  config = lib.mkIf config.services.opencode.enable {
    sops.secrets = {
      "passwords/opencode" = { };
      "tokens/deepseek" = {
        owner = config.users.users.yi.name;
        inherit (config.users.users.yi) group;
        mode = "0400";
      };
    };
    # Both readers take the password: the daemon from the template, the ingress
    # credential from the secret file itself. Rotating it must restart both.
    sops.templates."opencode.env" = {
      content = ''
        OPENCODE_PASSWORD=${config.sops.placeholder."passwords/opencode"}
      '';
      restartUnits = [
        "opencode.service"
        "opencode-ingress-credential.service"
      ];
    };

    # opencode serve has no unauthenticated mode, and the Authelia gate is
    # the only login a person sees: the local ingress presents the server
    # password on every request yirukou forwards. A glob include, so a missing
    # credential costs opencode a 401 rather than the whole ingress its start.
    services.nginx.virtualHosts.${host.services.opencode.domain}.locations."/".extraConfig =
      # mkBefore: pin the include ahead of the generator's location block
      # regardless of module import order.
      lib.mkBefore ''
        include /run/${ingressCredential}/*.conf;
      '';

    systemd.services.${ingressCredential} = {
      description = "Basic credential the local ingress presents to opencode";
      # A restart of nginx starts its wants first, so the file exists whenever
      # nginx reads its configuration.
      wantedBy = [ "nginx.service" ];
      before = [ "nginx.service" ];
      wants = [ "sops-install-secrets.service" ];
      after = [ "sops-install-secrets.service" ];
      script = ''
        printf 'proxy_set_header Authorization "Basic %s";\n' \
          "$(printf 'opencode:%s' "$(cat "$CREDENTIALS_DIRECTORY/password")" | base64 --wrap=0)" \
          >"$RUNTIME_DIRECTORY/basic-auth.conf"
      '';
      serviceConfig = systemdHardening // {
        Type = "oneshot";
        RemainAfterExit = true;
        User = config.services.nginx.user;
        Group = config.services.nginx.group;
        LoadCredential = "password:${config.sops.secrets."passwords/opencode".path}";
        RuntimeDirectory = ingressCredential;
        RuntimeDirectoryMode = "0700";
        RuntimeDirectoryPreserve = true;
        UMask = "0077";
      };
    };

    systemd.services.opencode = {
      description = "Opencode Serve Daemon";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
      ]
      ++ lib.optional config.services.searx.enable "searx.service";

      # Expose yi's profile and the system profile (matching dsh.service, so
      # sessions reach ai-ssh, nix, and distributed builds) alongside pinned
      # search tools and rtk for the RTK plugin.
      path = [
        config.home-manager.users.yi.home.profileDirectory
        "/run/current-system/sw"
        pkgs.fd
        pkgs.ripgrep
        pkgs.jq
        pkgs.curl
        pkgs.git
        pkgs.rtk
      ];

      # HM activation relinks opencode.json without changing this unit, and
      # firecrawl-mcp exposes SearXNG's `/config` categories in `tools/list` at
      # startup; restart whenever either changes (After=searx.service stops old
      # searx first, and firecrawl-mcp retries transient connect errors).
      restartTriggers = [
        (builtins.toJSON config.home-manager.users.yi.programs.opencode.settings)
      ]
      ++ lib.optionals config.services.searx.enable [
        config.services.searx.package
        (builtins.toJSON config.services.searx.settings)
      ];

      # The agent's job is running arbitrary user commands in home dirs: no
      # ProtectHome, ProtectSystem stays full (not strict), and bun's JIT,
      # spawned PTYs and sandboxed tools need the relaxed entries removed.
      # SystemCallFilter goes too: children inherit it, and calls outside
      # @system-service (chown, cp -p, podman, nested bwrap) still fail when
      # the baseline SystemCallErrorNumber=EPERM is set. RemoveIPC stays off
      # because User=yi; the last agent to stop would drop the session's IPC.
      # ProcSubset=pid hides the non-pid /proc files those tools read.
      serviceConfig =
        removeAttrs systemdHardening [
          "MemoryDenyWriteExecute"
          "ProtectHome"
          "PrivateDevices"
          "ProcSubset"
          "RemoveIPC"
          "RestrictNamespaces"
          "SystemCallFilter"
        ]
        // {
          ProtectSystem = "full";
          # Post-AI key boundary: no agent daemon may read yi's key material;
          # ai-ssh carries its own key under /var/lib/ai-ssh.
          InaccessiblePaths = [ "${opencodeHome}/.ssh" ];
          UnsetEnvironment = [ "SSH_AUTH_SOCK" ];
          EnvironmentFile = config.sops.templates."opencode.env".path;
          ExecStart = "${pkgs.opencode}/bin/opencode serve --port ${toString host.services.opencode.port} --hostname 127.0.0.1";
          # The launcher reports SIGTERM during a normal stop as exit code 143.
          SuccessExitStatus = [ 143 ];
          Restart = "on-failure";
          RestartSec = 5;
          User = "yi";
          Group = "yi";
        };

      environment = {
        HOME = opencodeHome;
        XDG_CONFIG_HOME = opencodeConfigHome;
        OPENCODE_CONFIG = opencodeConfigPath;
      };
    };
  };
}
