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
# - gluetun forwards two ports: slskd reads the first, qBittorrent the last.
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
      arr = c.yi.services.arr.services;
      qbt = c.virtualisation.oci-containers.containers.qbittorrent;
      webPort = toString arr.qbittorrent.port;
      qbtImage = arr.qbittorrent.imageStream;
      slskdTpl = c.sops.templates."slskd.yml" or null;
      soularrTpl = c.sops.templates."soularr.ini" or null;
      slskdContainer = c.virtualisation.oci-containers.containers.slskd or null;
      gluetunContainer = c.virtualisation.oci-containers.containers.gluetun or null;
      torrentIndexerContainer = c.virtualisation.oci-containers.containers.torrent-indexer or null;
      torrentIndexerValkeyContainer =
        c.virtualisation.oci-containers.containers.torrent-indexer-valkey or null;
      bitmagnetContainer = c.virtualisation.oci-containers.containers.bitmagnet or null;
      bitmagnetDbContainer = c.virtualisation.oci-containers.containers.bitmagnet-db or null;
      bazarrGeneral = c.services.bazarr.settings.general or { };
      slskdSvc = c.systemd.services."podman-slskd" or null;
      arrAuditSvc = c.systemd.services.arr-audit or null;
      arrPressureSvc = c.systemd.services.arr-pressure or null;
      gluetunHost = arr.gluetun.network.ipv4.host;
      bitmagnetPruneSvc = c.systemd.services.bitmagnet-prune or null;
      bitmagnetPruneTimer = c.systemd.timers.bitmagnet-prune or null;
      recyclarrSvc = c.systemd.services.recyclarr or null;
      recyclarrCfg = c.services.recyclarr.configuration or { };
      recyclarrRadarr = recyclarrCfg.radarr.radarr-main or { };
      recyclarrSonarr = recyclarrCfg.sonarr.sonarr-main or { };
      recyclarrRadarrAio = lib.findFirst (p: (p.name or null) == "All-in-One") { } (
        recyclarrRadarr.quality_profiles or [ ]
      );
      recyclarrSonarrAio = lib.findFirst (p: (p.name or null) == "All-in-One") { } (
        recyclarrSonarr.quality_profiles or [ ]
      );
      recyclarrAfter = if recyclarrSvc != null then recyclarrSvc.after or [ ] else [ ];
      recyclarrSc = if recyclarrSvc != null then recyclarrSvc.serviceConfig or { } else { };
      recyclarrPreStart = if recyclarrSvc != null then recyclarrSvc.preStart or "" else "";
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
      tiEnv = if torrentIndexerContainer != null then torrentIndexerContainer.environment or { } else { };
      tiValkeyOpts =
        if torrentIndexerValkeyContainer != null then
          torrentIndexerValkeyContainer.extraOptions or [ ]
        else
          [ ];
      bmEnv = if bitmagnetContainer != null then bitmagnetContainer.environment or { } else { };
      bmOpts = if bitmagnetContainer != null then bitmagnetContainer.extraOptions or [ ] else [ ];
      bmDbOpts = if bitmagnetDbContainer != null then bitmagnetDbContainer.extraOptions or [ ] else [ ];
      bmPort = toString c.yi.services.arr.services.bitmagnet.port;
      bmInternalPort = toString c.yi.services.arr.services.bitmagnet.internalPort;
    in
    contractIssues "arr-soulseek" host (
      lib.optional (slskdTpl == null) "missing sops.templates.\"slskd.yml\""
      ++ lib.optional (
        c.services.readarr.enable != arr.readarr.enable
        || (c.sops.secrets ? "arr/readarr_api_key") != arr.readarr.enable
      ) "Readarr and its credential must be gated together"
      ++
        lib.optional
          (
            qbt.image != "${qbtImage.imageName}:${qbtImage.imageTag}"
            || qbt.pull != "never"
            || qbt.user != "${toString arr.qbittorrent.uid}:${toString c.yi.services.arr.mediaGid}"
            || !(lib.elem "${c.yi.services.arr.containerVolumesDir}/qbittorrent:/config" qbt.volumes)
            || qbt.dependsOn != [ "gluetun" ]
            || qbt.ports != [ ]
            || qbt.networks != [ ]
            || lib.filter (lib.hasPrefix "--network=") qbt.extraOptions != [ "--network=container:gluetun" ]
            || !(lib.elem "--stop-timeout=30" qbt.extraOptions)
            || !(lib.elem "127.0.0.1:${webPort}:${webPort}" gluetunPorts)
          )
          "qBittorrent needs its local image, service identity, profile, shutdown grace and Gluetun listener"
      ++ lib.optional (
        arr.qbittorrent.restrictDownloads
        &&
          lib.filter (lib.hasPrefix mediaDir) qbt.volumes != [ "${mediaDir}/downloads:${mediaDir}/downloads" ]
      ) "restricted qBittorrent must mount only downloads, as one mount so completion can rename"
      ++ lib.optional (
        !(lib.elem "podman-gluetun.service" c.systemd.services.podman-qbittorrent.bindsTo)
        || !(lib.elem "podman-gluetun.service" c.systemd.services.podman-qbittorrent.partOf)
      ) "qBittorrent must follow Gluetun lifecycle"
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
        (gluetunEnv.VPN_PORT_FORWARDING_PORTS_COUNT or null) != "2"
      ) "gluetun must forward two ports (slskd and qBittorrent)"
      ++ lib.optional (
        let
          up = gluetunEnv.VPN_PORT_FORWARDING_UP_COMMAND or "";
        in
        !lib.hasInfix "{{PORTS}}" up || lib.hasInfix "{{PORT}}" up
      ) "gluetun up command must give qBittorrent the last of {{PORTS}}, never slskd's {{PORT}}"
      ++ lib.optional (
        let
          down = gluetunEnv.VPN_PORT_FORWARDING_DOWN_COMMAND or "";
        in
        lib.hasInfix "--retry-connrefused" down || !lib.hasInfix "|| true" down
      ) "gluetun down command must not retry refused connections on shutdown"
      ++ lib.optional (
        torrentIndexerValkeyContainer == null
      ) "missing torrent-indexer-valkey OCI container"
      ++ lib.optional (
        !lib.elem "--network=container:${c.yi.services.arr.services.gluetun.network.name}" tiValkeyOpts
      ) "torrent-indexer-valkey must share gluetun's VPN network namespace"
      ++ lib.optional (
        (tiEnv.FALLBACK_TITLE_ENABLED or null) != "true"
      ) "torrent-indexer must set FALLBACK_TITLE_ENABLED=true"
      ++ lib.optional (
        (bazarrGeneral.trusted_proxy or [ ]) == [ ] || (bazarrGeneral.allowed_hosts or [ ]) == [ ]
      ) "bazarr must set non-empty general.trusted_proxy and general.allowed_hosts"
      ++ lib.optional (
        !(lib.any (lib.hasSuffix ":/gluetun/auth/config.toml:ro") gluetunVols)
      ) "gluetun missing read-only /gluetun/auth/config.toml mount"
      ++ lib.optional (lib.any (lib.hasInfix ":8000") gluetunPorts) "gluetun must not publish control server port 8000 to the host"
      ++ lib.optional (bitmagnetContainer == null) "missing bitmagnet OCI container"
      ++ lib.optional (bitmagnetDbContainer == null) "missing bitmagnet-db OCI container"
      ++ lib.optional (
        !lib.elem "--network=container:${c.yi.services.arr.services.gluetun.network.name}" bmOpts
      ) "bitmagnet must share gluetun's VPN network namespace"
      ++ lib.optional (
        !lib.elem "127.0.0.1:${bmPort}:${bmInternalPort}" gluetunPorts
      ) "gluetun must publish bitmagnet strictly on 127.0.0.1:${bmPort}:${bmInternalPort}"
      ++ lib.optional (
        (bmEnv.POSTGRES_SSL_MODE or null) != "disable"
      ) "bitmagnet must set POSTGRES_SSL_MODE=disable for Unix-socket Postgres"
      ++ lib.optional (
        (bmEnv.HTTP_SERVER_OPTIONS or null) != "torznab"
      ) "bitmagnet must restrict HTTP_SERVER_OPTIONS to torznab"
      ++ lib.optional (
        (bmEnv.TMDB_ENABLED or null) != "false"
      ) "bitmagnet must disable TMDB_ENABLED (no shared key/external account)"
      ++ lib.optional (
        (bmEnv.CLASSIFIER_DELETE_XXX or null) != "true"
      ) "bitmagnet must set CLASSIFIER_DELETE_XXX=true"
      ++ lib.optional (
        !lib.elem "--network=none" bmDbOpts
      ) "bitmagnet-db must be air-gapped with --network=none"
      ++ lib.optional (
        bitmagnetPruneSvc == null || bitmagnetPruneTimer == null
      ) "bitmagnet-prune service and timer must enforce the DB size cap"
      ++
        lib.optional
          ((recyclarrSc.StateDirectoryMode or null) != "0700" || (recyclarrSc.UMask or null) != "0077")
          "recyclarr.service must set StateDirectoryMode=0700 and UMask=0077 to keep config.yml API keys private"
      ++ lib.optional (
        !lib.hasInfix "chmod 0600 /var/lib/recyclarr/config.yml" recyclarrPreStart
      ) "recyclarr.service preStart must enforce 0600 on /var/lib/recyclarr/config.yml"
      ++ lib.optional (
        !(
          lib.elem "radarr.service" recyclarrAfter
          && lib.elem "sonarr.service" recyclarrAfter
          && lib.elem "sops-install-secrets.service" recyclarrAfter
        )
      ) "recyclarr.service must order after radarr, sonarr, and sops-install-secrets"
      ++ lib.optional (
        !(recyclarrRadarr.delete_old_custom_formats or false)
        || !(recyclarrSonarr.delete_old_custom_formats or false)
      ) "recyclarr must enable delete_old_custom_formats on radarr and sonarr"
      ++
        lib.optional
          (
            (recyclarrRadarr.media_management.propers_and_repacks or null) != "do_not_prefer"
            || (recyclarrSonarr.media_management.propers_and_repacks or null) != "do_not_prefer"
          )
          "recyclarr must set media_management.propers_and_repacks=do_not_prefer for TRaSH Repack/Proper CFs"
      ++ lib.optional (
        (recyclarrRadarr.media_naming.folder or null) != "jellyfin-tmdb"
        || (recyclarrSonarr.media_naming.series or null) != "jellyfin-tvdb"
      ) "recyclarr must configure TRaSH Jellyfin media_naming for radarr and sonarr"
      ++ lib.optional (
        (recyclarrRadarrAio.trash_id or null) == null
        || (recyclarrRadarrAio.upgrade.until_score or 0) < 10000
      ) "recyclarr radarr All-in-One must be TRaSH guide-backed with until_score>=10000"
      ++ lib.optional (
        !lib.hasInfix ''.language = "Any"'' recyclarrPreStart
      ) "recyclarr.service preStart must override the Radarr guide profiles with language=Any"
      ++ lib.optional (
        !lib.all (lib.elem "podman-bitmagnet.service") [
          c.systemd.services.arr-reconcile.after
          c.systemd.services.arr-reconcile.wants
        ]
      ) "arr-reconcile.service must order after and want podman-bitmagnet.service"
      ++
        lib.optional
          (
            (recyclarrSonarrAio.trash_id or null) == null
            || (recyclarrSonarrAio.upgrade.until_score or 0) < 10000
            || !lib.elem "74aff4168620ed49dcc67e92b2c2a5b4" (recyclarrSonarr.custom_format_groups.skip or [ ])
          )
          "recyclarr sonarr All-in-One must be TRaSH guide-backed with until_score>=10000 and skip Language: Not Original"
      ++ lib.optional (
        arrAuditSvc != null
        && !(lib.elem "${gluetunHost}/32" (lib.toList (arrAuditSvc.serviceConfig.IPAddressAllow or [ ])))
      ) "arr-audit.service must allow gluetun IP for DNAT'd qBittorrent loopback queries"
      ++ lib.optional (
        arrPressureSvc != null
        && !(lib.elem "${gluetunHost}/32" (lib.toList (arrPressureSvc.serviceConfig.IPAddressAllow or [ ])))
      ) "arr-pressure.service must allow gluetun IP for DNAT'd qBittorrent loopback queries"
    );
  checkDigarrHost =
    host:
    let
      c = self.nixosConfigurations.${host}.config;
      h = addresses.hosts.${host};
      svc = c.systemd.services.digarr or null;
      reconcileSvc = c.systemd.services.digarr-reconcile or null;
      reconcileCreds =
        if reconcileSvc != null then reconcileSvc.serviceConfig.LoadCredential or [ ] else [ ];
      env = if svc != null then svc.environment or { } else { };
      tpl = c.sops.templates."digarr.env" or null;
      vhost = c.services.nginx.virtualHosts.${h.services.digarr.domain} or null;
      locCfg = if vhost != null then vhost.locations."/".extraConfig or "" else "";
    in
    contractIssues "arr-digarr" host (
      lib.optional (svc == null) "missing systemd.services.digarr"
      ++ lib.optional (reconcileSvc == null) "missing systemd.services.digarr-reconcile"
      ++ lib.optional (
        reconcileSvc != null && (reconcileSvc.serviceConfig.IPAddressAllow or null) != "localhost"
      ) "digarr-reconcile must restrict egress to localhost"
      ++
        lib.concatMap
          (
            cred:
            lib.optional (
              !(lib.any (lib.hasPrefix "${cred}:") reconcileCreds)
            ) "digarr-reconcile missing LoadCredential ${cred}"
          )
          [
            "lidarr_api_key"
            "jellyfin_api_key"
            "slskd_api_key"
          ]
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
        || (env.AI_MODEL or null) == null
        || (env.DIGARR_AI_TIMEOUT_SECONDS or null) != "600"
      ) "digarr must default AI to a local llama-cpp model on loopback with 600s timeout"
      ++ lib.optional (
        !lib.hasInfix "proxy_set_header X-Forwarded-User $http_remote_user;" locCfg
      ) "local ingress vhost must forward Remote-User as X-Forwarded-User to digarr"
      ++ lib.optional (
        !lib.elem "digarr" (c.services.postgresqlBackup.databases or [ ])
      ) "postgresqlBackup must include digarr database"
    );
in
map checkHost arrHosts ++ map checkDigarrHost digarrHosts
