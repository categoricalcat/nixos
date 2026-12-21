# Self-hosted git forge with read-only pull mirror from GitHub.
#
# Bootstrap (once, via forgejo.aset.love UI):
#   1. Create admin user, then set service.DISABLE_REGISTRATION = true and redeploy
#   2. New Migration -> mirror https://github.com/categoricalcat/nixos (read-only)
#   3. Site Administration -> Actions -> Runners -> Create new runner
{
  config,
  lib,
  allAddresses,
  ...
}:

let
  services = allAddresses.hosts.yifuwuqi.services;
  inherit (services) forgejo;
  postgres = services.postgresql;
  forgejoServer = config.services.forgejo.settings.server;
  trustedCidrs = [
    allAddresses.hosts.yirukou.network.lan.ipv4.cidr
  ];
in
{
  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = config.networking.hostName == "yifuwuqi";
          message = "modules/services/ci/forgejo.nix: may only be imported on yifuwuqi (services.forgejo.domain hardcodes yifuwuqi addresses)";
        }
      ];
    }
    (lib.mkIf config.services.forgejo.enable {
      services.forgejo = {
        database = {
          type = "postgres";
          createDatabase = false;
          socket = postgres.socketDir;
          name = postgres.databases.forgejo;
          user = postgres.databases.forgejo;
        };
        lfs.enable = true;
        settings = {
          server = {
            DOMAIN = forgejo.domain;
            ROOT_URL = "https://${forgejoServer.DOMAIN}/";
            HTTP_ADDR = "127.0.0.1";
            HTTP_PORT = forgejo.httpPort;
            SSH_PORT = 24212;
            START_SSH_SERVER = false;
          };
          service.DISABLE_REGISTRATION = true;
          actions.ENABLED = true;
          actions.ENDLESS_TASK_TIMEOUT = "12h";
          webhook.ALLOWED_HOST_LIST = "external,loopback," + builtins.concatStringsSep "," trustedCidrs;
          "repository.mirror".ENABLED = true;
        };
      };

      systemd.services.forgejo = {
        after = [ "postgresql.service" ];
        requires = [ "postgresql.service" ];
      };

      services.openssh = {
        settings.AllowUsers = [ "forgejo" ];
        extraConfig = ''
          Match User forgejo
            AuthenticationMethods publickey
            PasswordAuthentication no
            KbdInteractiveAuthentication no
            X11Forwarding no
            AllowTcpForwarding no
            AllowAgentForwarding no
            AllowStreamLocalForwarding no
          Match All
        '';
      };
    })
  ];
}
