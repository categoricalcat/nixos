# Arr / Soulseek / Gluetun invariants across hosts with `yi.services.arr.enable`:
# - slskd.yml uses plural `integrations:` (never obsolete `integration:`), keeps
#   `directories.incomplete` inside `/downloads` for atomic rename(2), shares
#   `/music` read-only with non-audio metadata filters, sets retention/flags/https,
#   and restarts `podman-slskd.service` when re-rendered (single-file bind mount).
# - soularr.ini prepends artist names (`A N D` / `T H E` search bug), backs off
#   failed searches, and ignores failing peers.
# - gluetun binds its control server strictly to loopback `127.0.0.1:8000`
#   (unpublished to host) with a read-only TOML auth file mounted at
#   `/gluetun/auth/config.toml:ro`.
{
  self,
  lib,
  addresses,
  contractIssues,
  lines,
  ...
}:
let
  arrHosts = lib.filter (h: self.nixosConfigurations.${h}.config.yi.services.arr.enable or false) (
    lib.attrNames self.nixosConfigurations
  );
  digarrHosts = lib.filter (
    h: self.nixosConfigurations.${h}.config.yi.services.digarr.enable or false
  ) (lib.attrNames self.nixosConfigurations);

  checkHost =
    host:
    let
      c = self.nixosConfigurations.${host}.config;
      inherit (c.yi.services.arr) mediaDir;
      slskdTpl = c.sops.templates."slskd.yml" or null;
      soularrTpl = c.sops.templates."soularr.ini" or null;
      slskdContainer = c.virtualisation.oci-containers.containers.slskd or null;
      gluetunContainer = c.virtualisation.oci-containers.containers.gluetun or null;
      slskdSvc = c.systemd.services."podman-slskd" or null;
      slskdLines = if slskdTpl != null then lines slskdTpl.content else [ ];
      soularrLines = if soularrTpl != null then lines soularrTpl.content else [ ];
      rules = c.systemd.tmpfiles.rules;
      gluetunAfterCount =
        if slskdSvc != null then
          lib.count (u: u == "podman-gluetun.service") (slskdSvc.after or [ ])
        else
          0;
      slskdVols = if slskdContainer != null then slskdContainer.volumes or [ ] else [ ];
      gluetunEnv = if gluetunContainer != null then gluetunContainer.environment or { } else { };
      gluetunVols = if gluetunContainer != null then gluetunContainer.volumes or [ ] else [ ];
      gluetunPorts = if gluetunContainer != null then gluetunContainer.ports or [ ] else [ ];
    in
    contractIssues "arr-soulseek" host (
      lib.optional (slskdTpl == null) "missing sops.templates.\"slskd.yml\""
      ++ lib.optional (soularrTpl == null) "missing sops.templates.\"soularr.ini\""
      ++ lib.optional (
        slskdTpl != null && !(lib.elem "podman-slskd.service" (slskdTpl.restartUnits or [ ]))
      ) "sops.templates.\"slskd.yml\".restartUnits must include podman-slskd.service"
      ++ lib.optional (
        slskdTpl != null && lib.elem "integration:" slskdLines
      ) "slskd.yml must use plural `integrations:`, not obsolete `integration:`"
      ++ lib.optional (
        slskdTpl != null && !(lib.elem "integrations:" slskdLines)
      ) "slskd.yml missing `integrations:` section"
      ++ lib.optional (
        slskdTpl != null && !(lib.elem "incomplete: /downloads/.incomplete" slskdLines)
      ) "slskd.yml must keep directories.incomplete inside /downloads for atomic rename(2)"
      ++ lib.optional (
        slskdTpl != null && !(lib.elem "- '[Music]/music'" slskdLines)
      ) "slskd.yml missing `[Music]/music` share directory"
      ++ lib.optional (
        slskdTpl != null && !(lib.elem "remote_file_management: true" slskdLines)
      ) "slskd.yml missing `remote_file_management: true`"
      ++ lib.optional (
        slskdTpl != null && !(lib.elem "no_version_check: true" slskdLines)
      ) "slskd.yml missing `flags.no_version_check: true`"
      ++ lib.optional (
        slskdTpl != null && !(lib.elem "retention:" slskdLines)
      ) "slskd.yml missing `retention:` policy"
      ++ lib.optional (
        soularrTpl != null && !(lib.elem "album_prepend_artist = True" soularrLines)
      ) "soularr.ini must set `album_prepend_artist = True`"
      ++ lib.optional (
        soularrTpl != null && !(lib.any (lib.hasPrefix "search_retry_wait_hours = ") soularrLines)
      ) "soularr.ini must set `search_retry_wait_hours`"
      ++ lib.optional (
        soularrTpl != null && !(lib.elem "ignore_failed_users = True" soularrLines)
      ) "soularr.ini must set `ignore_failed_users = True`"
      ++ lib.optional (
        !(lib.elem "${mediaDir}/downloads/soulseek:/downloads" slskdVols)
      ) "slskd container missing /downloads mount"
      ++ lib.optional (
        !(lib.elem "${mediaDir}/music:/music:ro" slskdVols)
      ) "slskd container missing read-only /music mount"
      ++ lib.optional (
        !(lib.any (lib.hasInfix "d ${mediaDir}/downloads/soulseek/.incomplete 2775 root media") rules)
      ) "tmpfiles missing ${mediaDir}/downloads/soulseek/.incomplete rule"
      ++ lib.optional (
        gluetunAfterCount > 1
      ) "podman-slskd.service duplicates After=podman-gluetun.service (${toString gluetunAfterCount}x)"
      ++ lib.optional (
        (gluetunEnv.HTTP_CONTROL_SERVER_ADDRESS or null) != "127.0.0.1:8000"
      ) "gluetun must bind HTTP_CONTROL_SERVER_ADDRESS to 127.0.0.1:8000"
      ++ lib.optional (
        (gluetunEnv.HTTP_CONTROL_SERVER_LOG or null) != "off"
      ) "gluetun must set HTTP_CONTROL_SERVER_LOG=off"
      ++ lib.optional (
        !(lib.any (lib.hasSuffix ":/gluetun/auth/config.toml:ro") gluetunVols)
      ) "gluetun missing read-only /gluetun/auth/config.toml mount"
      ++ lib.optional (lib.any (lib.hasInfix ":8000") gluetunPorts) "gluetun must not publish control server port 8000 to the host"
    );
  checkDigarrHost =
    host:
    let
      c = self.nixosConfigurations.${host}.config;
      h = addresses.hosts.${host};
      svc = c.systemd.services.digarr or null;
      env = if svc != null then svc.environment or { } else { };
      tpl = c.sops.templates."digarr.env" or null;
      vhost = c.services.nginx.virtualHosts.${h.services.digarr.domain} or null;
      locCfg = if vhost != null then vhost.locations."/".extraConfig or "" else "";
    in
    contractIssues "arr-digarr" host (
      lib.optional (svc == null) "missing systemd.services.digarr"
      ++ lib.optional (tpl == null) "missing sops.templates.\"digarr.env\""
      ++ lib.optional (
        tpl != null && !(lib.elem "digarr.service" (tpl.restartUnits or [ ]))
      ) "sops.templates.\"digarr.env\".restartUnits must include digarr.service"
      ++ lib.optional ((env.HOST or null) != "127.0.0.1") "digarr must bind HOST=127.0.0.1"
      ++ lib.optional (
        (env.PORT or null) != toString h.services.digarr.port
      ) "digarr PORT must match registry"
      ++ lib.optional (
        (env.DATABASE_URL or null) != "postgresql:///digarr?host=${h.services.postgresql.socketDir}"
      ) "digarr must use PostgreSQL Unix socket peer auth"
      ++ lib.optional (
        (env.PROXY_AUTH_ENABLED or null) != "true"
      ) "digarr must enable PROXY_AUTH_ENABLED=true behind Authelia"
      ++ lib.optional (
        (env.PROXY_AUTH_TRUSTED_PROXIES or null) != "127.0.0.1/32,::1/128"
      ) "digarr PROXY_AUTH_TRUSTED_PROXIES must be loopback-only"
      ++ lib.optional (
        (env.ALLOWED_ORIGIN or null) != "https://${h.services.digarr.domain}"
      ) "digarr ALLOWED_ORIGIN must match https://${h.services.digarr.domain}"
      ++ lib.optional (
        (env.DIGARR_MEDIA_SERVER_ALLOW_LOCAL or null) != "true"
      ) "digarr must set DIGARR_MEDIA_SERVER_ALLOW_LOCAL=true for loopback Jellyfin/slskd"
      ++ lib.optional (
        (env.AI_PROVIDER or null) != "openai-compatible"
        || (env.AI_BASE_URL or null) != "http://127.0.0.1:${toString h.services.llama-cpp.port}/v1"
      ) "digarr must default AI to local llama-cpp loopback endpoint"
      ++ lib.optional (
        !lib.hasInfix "proxy_set_header X-Forwarded-User $http_remote_user;" locCfg
      ) "local ingress vhost must forward Remote-User as X-Forwarded-User to digarr"
      ++ lib.optional (
        !lib.elem "digarr" (c.services.postgresqlBackup.databases or [ ])
      ) "postgresqlBackup must include digarr database"
    );
in
map checkHost arrHosts ++ map checkDigarrHost digarrHosts
