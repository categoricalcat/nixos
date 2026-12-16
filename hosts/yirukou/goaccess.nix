{
  allAddresses,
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
      ExecStart = "${pkgs.goaccess}/bin/goaccess /var/log/nginx/access.log -o /var/lib/goaccess/index.html --log-format=COMBINED --real-time-html --port=7890 --ws-url=wss://goaccess.${allAddresses.baseDomain}/ws";
      Restart = "always";
      RestartSec = "2";
      StateDirectory = "goaccess";
      BindReadOnlyPaths = [
        "/var/log/nginx"
        "-/etc/localtime"
      ];
      User = "nginx";
      Group = "nginx";
    };
  };
}
