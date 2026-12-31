{
  pkgs,
  lib,
  config,
  systemdHardening,
  ...
}:

let
  # Only workd uses a boot-local credential. Other instances require registration.
  passwords = import ../../../secrets/passwords.nix;
  generatedFor =
    name:
    if passwords.generated ? ${name} then
      "passwords/${passwords.generated.${name}.key}"
    else
      throw "services.opencode: no credential entry registered for ${name} in secrets/passwords.nix";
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
          localPassword = name == "opencode-workd";
          credentialUnit = "${name}-password";
          dependencies = lib.optional localPassword "${credentialUnit}.service";
          password = generatedFor name;
          opencodeConfigHome = "${config.users.users.${user}.home}/.config";
        in
        {
          sops.secrets = lib.optionalAttrs (!localPassword) { ${password} = { }; };
          sops.templates."${name}.env" = lib.mkIf (!localPassword) {
            content = ''
              OPENCODE_PASSWORD=${config.sops.placeholder.${password}}
            '';
            restartUnits = [
              "${name}.service"
              "${ingressCredential}.service"
              "nginx.service"
            ];
          };

          systemd.services = {
            # Keep both consumers on the same password across independent restarts.
            ${credentialUnit} = lib.mkIf localPassword {
              script = ''
                set -eu
                cd "$RUNTIME_DIRECTORY"
                if [[ ! -s password ]]; then
                  ${lib.getExe pkgs.openssl} rand -hex 32 > password.tmp
                  mv password.tmp password
                fi
                printf 'OPENCODE_PASSWORD=%s\n' "$(<password)" > server.env.tmp
                mv server.env.tmp server.env
              '';
              serviceConfig = systemdHardening // {
                Type = "oneshot";
                RemainAfterExit = true;
                RuntimeDirectory = credentialUnit;
                RuntimeDirectoryMode = "0700";
                RuntimeDirectoryPreserve = true;
                UMask = "0077";
              };
            };

            ${ingressCredential} = {
              description = "Basic credential the local ingress presents to opencode";
              # A restart of nginx starts its wants first, so the file exists whenever
              # nginx reads its configuration.
              wantedBy = [ "nginx.service" ];
              before = [ "nginx.service" ];
              requires = dependencies;
              wants = lib.optional (!localPassword) "sops-install-secrets.service";
              after = dependencies ++ lib.optional (!localPassword) "sops-install-secrets.service";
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
                LoadCredential =
                  if localPassword then
                    "password:/run/${credentialUnit}/password"
                  else
                    "password:${config.sops.secrets.${password}.path}";
                RuntimeDirectory = ingressCredential;
                RuntimeDirectoryMode = "0700";
                RuntimeDirectoryPreserve = true;
                UMask = "0077";
              };
            };

            ${name} = {
              description = "Opencode Serve Daemon";
              wantedBy = [ "multi-user.target" ];
              wants = [ "network-online.target" ];
              requires = dependencies;
              after =
                dependencies
                ++ [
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
                  EnvironmentFile =
                    if localPassword then
                      "/run/${credentialUnit}/server.env"
                    else
                      config.sops.templates."${name}.env".path;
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
          };
          # Authelia handles login. A missing include leaves OpenCode returning
          # 401 without blocking nginx startup for other hosts.
          services.nginx.virtualHosts.${domain}.locations."/".extraConfig = lib.mkBefore ''
            include /run/${ingressCredential}/*.conf;
          '';
        }
      ) instances
    )
  );
}
