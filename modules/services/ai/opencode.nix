{
  pkgs,
  lib,
  config,
  systemdHardening,
  ...
}:

let
  # The top-level mkMerge must not force config.networking.hostName.
  instances =
    lib.filterAttrs (_: instance: instance.app == "opencode")
      (import ../../addresses.nix).hosts.yifuwuqi.agentInstances;
in
{
  options.services.opencode = {
    enable = lib.mkEnableOption "Opencode Serve daemon";
  };

  config = lib.mkIf config.services.opencode.enable (
    lib.mkMerge (
      lib.mapAttrsToList (
        name:
        {
          user,
          domain,
          port,
          ...
        }:
        let
          ingressCredential = "${name}-ingress-credential";
          password = if user == "yi" then "passwords/opencode" else "passwords/${name}";
          opencodeConfigHome = "${config.users.users.${user}.home}/.config";
        in
        {
          sops.secrets.${password} = { };
          sops.templates."${name}.env" = {
            content = ''
              OPENCODE_PASSWORD=${config.sops.placeholder.${password}}
            '';
            restartUnits = [
              "${name}.service"
              "${ingressCredential}.service"
              "nginx.service"
            ];
          };

          # opencode serve has no unauthenticated mode, and the Authelia gate is
          # the only login a person sees: the local ingress presents the server
          # password on every request yirukou forwards. A glob include, so a missing
          # credential costs opencode a 401 rather than the whole ingress its start.
          services.nginx.virtualHosts.${domain}.locations."/".extraConfig =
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
              LoadCredential = "password:${config.sops.secrets.${password}.path}";
              RuntimeDirectory = ingressCredential;
              RuntimeDirectoryMode = "0700";
              RuntimeDirectoryPreserve = true;
              UMask = "0077";
            };
          };

          systemd.services.${name} = {
            description = "Opencode Serve Daemon";
            wantedBy = [ "multi-user.target" ];
            wants = [ "network-online.target" ];
            after = [
              "network-online.target"
            ]
            ++ lib.optional config.services.searx.enable "searx.service";

            path = [
              pkgs.fd
              pkgs.ripgrep
              pkgs.jq
              pkgs.curl
              pkgs.git
              pkgs.rtk
            ];

            restartTriggers = lib.optionals config.services.searx.enable [
              config.services.searx.package
              (builtins.toJSON config.services.searx.settings)
            ];

            # JITs, PTYs and nested sandboxes need a wider syscall set.
            serviceConfig =
              removeAttrs systemdHardening [
                "ProtectHome"
                "RemoveIPC"
                "MemoryDenyWriteExecute"
                "PrivateDevices"
                "ProcSubset"
                "RestrictNamespaces"
                "SystemCallFilter"
              ]
              // {
                ProtectSystem = "full";
                UnsetEnvironment = [ "SSH_AUTH_SOCK" ];
                EnvironmentFile = config.sops.templates."${name}.env".path;
                ExecStart = "${lib.getExe pkgs.opencode} serve --port ${toString port} --hostname 127.0.0.1";
                # The launcher reports SIGTERM during a normal stop as exit code 143.
                SuccessExitStatus = [ 143 ];
                Restart = "on-failure";
                RestartSec = 5;
              };

            environment = {
              XDG_CONFIG_HOME = opencodeConfigHome;
              OPENCODE_CONFIG = "${opencodeConfigHome}/opencode/opencode.json";
            };
          };
        }
      ) instances
    )
  );
}
