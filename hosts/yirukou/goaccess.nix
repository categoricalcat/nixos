{
  allAddresses,
  lib,
  pkgs,
  systemdHardening,
  ...
}:

{
  systemd.services.goaccess = {
    description = "GoAccess real-time web log analyzer";
    after = [ "nginx.service" ];
    requires = [ "nginx.service" ];
    wantedBy = [ "multi-user.target" ];
    confinement.enable = true;
    serviceConfig = systemdHardening // {
      # Explicit :443 is required: GoAccess's bundled app.js rewrites ws-url
      # without a :<port> suffix to the internal --port (7890).
      ExecStart = "${lib.getExe pkgs.goaccess} /var/log/nginx/access.log -o /var/lib/goaccess/index.html --log-format=COMBINED --real-time-html --addr=127.0.0.1 --port=7890 --ws-url=wss://goaccess.${allAddresses.baseDomain}:443/ws --origin=https://goaccess.${allAddresses.baseDomain}";
      Restart = "always";
      RestartSec = "2";
      StateDirectory = "goaccess";
      IPAddressDeny = "any";
      IPAddressAllow = "localhost";
      BindReadOnlyPaths = [
        "/var/log/nginx"
        "-/etc/localtime"
      ];
      User = "nginx";
      Group = "nginx";
    };
  };
}
