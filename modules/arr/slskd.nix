{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.yi.services.arr;
  inherit (cfg)
    mediaDir
    mediaGid
    containerVolumesDir
    ;
  inherit (cfg.services)
    slskd
    soularr
    lidarr
    gluetun
    ;
  sources = pkgs.callPackage ../../nix/sources.nix { };

  soularrEnv = pkgs.python3.withPackages (ps: [
    ps.music-tag
    ps.pyarr
    (ps.buildPythonPackage {
      pname = "slskd-api";
      inherit (sources.slskd-api) version src;
      pyproject = true;
      build-system = [
        ps.setuptools
        ps.setuptools-git-versioning
      ];
      dependencies = [ ps.requests ];
      pythonImportsCheck = [ "slskd_api" ];
    })
  ]);

  inherit (import ../virtualisation/container-identity.nix { inherit lib; }) pin;
in
lib.mkIf cfg.enable {
  # Soularr and slskd keep the shared media group for the downloads volume.
  users.users.soularr = {
    isSystemUser = true;
    uid = pin soularr.uid;
    group = "media";
  };
  users.users.slskd = {
    isSystemUser = true;
    uid = pin slskd.uid;
    group = "media";
  };

  sops.secrets = {
    "services/slskd/username" = { };
    "services/slskd/password" = { };
    "services/slskd/api_key" = { };
  };

  sops.templates = {
    # Owned by the container account: bind-mounted into a container that does
    # not run as root (sops default is root 0400). Restart podman-slskd on
    # re-render because single-file bind mounts stay pinned to the old inode.
    "slskd.yml" = {
      owner = "slskd";
      restartUnits = [ "podman-slskd.service" ];
      content = ''
        remote_file_management: true
        flags:
          no_version_check: true
        soulseek:
          username: ${config.sops.placeholder."services/slskd/username"}
          password: ${config.sops.placeholder."services/slskd/password"}
          listen_ip_address: 0.0.0.0
          listen_port: ${toString slskd.listenPort}
        directories:
          downloads: /downloads
          # Keep incomplete inside the /downloads mount so completed files move
          # via atomic rename(2) instead of an EXDEV copy racing soularr's poll.
          incomplete: /downloads/.incomplete
        shares:
          directories:
            - '[Music]/music'
          filters:
            - '\.nfo$'
            - '\.ini$'
            - '\.DS_Store$'
            - 'Thumbs\.db$'
            - '\.tmp$'
            - '\.part$'
          cache:
            storage_mode: memory
            retention: 360
        retention:
          search: 1440
          transfers:
            download:
              succeeded: 1440
              # Minutes. Must outlast Digarr's 10-minute sync: it never fails
              # a job whose transfer slskd has already dropped.
              errored: 60
              cancelled: 60
              # Covers every unsuccessful state, including Rejected and TimedOut.
              failed: 60
            upload:
              succeeded: 1440
              errored: 1440
              cancelled: 1440
          files:
            incomplete: 10080
          logs: 14
        web:
          port: ${toString slskd.port}
          ip_address: 0.0.0.0
          https:
            disabled: true
          # The Authelia gate on yirukou is the only login in front of the UI.
          authentication:
            disabled: true
            api_keys:
              soularr:
                key: ${config.sops.placeholder."services/slskd/api_key"}
                role: readwrite
        integrations:
          vpn:
            enabled: true
            # Replaces soulseek.listen_port with Gluetun's first forwarded port.
            port_forwarding: true
            polling_interval: 5000
            gluetun:
              url: http://127.0.0.1:8000
              timeout: 2000
      '';
    };

    # Delivered to soularr.service via LoadCredential, so the rendered secret
    # stays root-only 0400 on disk. Both Lidarr and soularr run on the host, so
    # both download_dir keys point at the host path.
    "soularr.ini".content = ''
      [Lidarr]
      api_key = ${config.sops.placeholder."arr/lidarr_api_key"}
      host_url = http://127.0.0.1:${toString lidarr.port}
      download_dir = ${mediaDir}/downloads/soulseek
      disable_sync = False

      [Slskd]
      api_key = ${config.sops.placeholder."services/slskd/api_key"}
      host_url = http://127.0.0.1:${toString slskd.port}
      url_base = /
      download_dir = ${mediaDir}/downloads/soulseek
      delete_searches = True
      stalled_timeout = 3600
      remote_queue_timeout = 300
      request_timeout = 60

      [Release Settings]
      use_selected_lidarr_release = False
      use_most_common_tracknum = True
      allow_multi_disc = True
      skip_region_check = True
      accepted_formats = CD,Digital Media,Vinyl

      [Search Settings]
      search_timeout = 5000
      maximum_peer_queue = 50
      minimum_peer_upload_speed = 0
      minimum_filename_match_ratio = 0.8
      minimum_search_interval = 5
      search_retry_wait_hours = 24
      allowed_filetypes = flac 24/192,flac 16/44.1,flac,mp3 320,mp3
      album_prepend_artist = True
      search_type = incrementing_page
      number_of_albums_to_grab = 10
      search_source = missing
      failed_import_denylist = True
      ignore_failed_users = True
      failed_user_ignore_hours = 168

      [Download Settings]
      download_filtering = True
      use_extension_whitelist = False
      rename_download_folders = True

      [Logging]
      level = INFO
      log_to_file = False
    '';
  };

  systemd.tmpfiles.rules = [
    "d ${containerVolumesDir}/slskd 0775 slskd media - -"
    "d ${mediaDir}/downloads/soulseek 2775 root media - -"
    # slskd does not auto-create custom directories.incomplete paths.
    "d ${mediaDir}/downloads/soulseek/.incomplete 2775 root media - -"
    # Prune failed imports after 14 days without touching active downloads or
    # recursively mutating regular audio file modes.
    "e ${mediaDir}/downloads/soulseek/failed_imports 2775 root media 14d -"
  ];

  # Trivy 2026-12: slskd 2 H (fixable base deps upstream hasn't rebuilt).
  virtualisation.oci-containers.containers.slskd = {
    inherit (slskd) image;
    # Upstream documents Docker's --user as the supported way to run as a
    # host identity (preferred over its PUID/PGID fallback, which stays root).
    user = "${toString config.users.users.slskd.uid}:${toString mediaGid}";
    dependsOn = [ "gluetun" ];
    environment = {
      # The image entrypoint re-sets umask from SLSKD_UMASK (Dockerfile
      # default 0022) before exec, defeating podman's --umask.
      SLSKD_UMASK = "0002";
    };
    extraOptions = [
      "--network=container:${gluetun.network.name}"
    ];
    volumes = [
      "${containerVolumesDir}/slskd:/app"
      "${mediaDir}/downloads/soulseek:/downloads"
      "${mediaDir}/music:/music:ro"
      "${config.sops.templates."slskd.yml".path}:/app/slskd.yml:ro"
    ];
  };

  systemd = {
    services = {
      "podman-slskd" = {
        bindsTo = [ "podman-gluetun.service" ];
        partOf = [ "podman-gluetun.service" ];
      };
      soularr = {
        description = "Soularr Lidarr-to-Slskd wanted album sync";
        # Sync downloads whole albums and can run 10+ minutes; never kill
        # in-flight transfers or block `switch-to-configuration` during deploy.
        restartIfChanged = false;
        after = [
          "lidarr.service"
          "podman-slskd.service"
          "sops-install-secrets.service"
        ];
        wants = [
          "lidarr.service"
          "podman-slskd.service"
        ];
        serviceConfig = cfg.systemdHardening // {
          Type = "exec";
          User = "soularr";
          Group = "media";
          UMask = "0002";
          StateDirectory = "soularr";
          ReadWritePaths = [ "${mediaDir}/downloads/soulseek" ];
          LoadCredential = [ "config.ini:${config.sops.templates."soularr.ini".path}" ];
          IPAddressDeny = "any";
          # slskd shares gluetun's netns, so DNAT rewrites 127.0.0.1 -> gluetun IP before cgroup egress.
          IPAddressAllow = [
            "localhost"
            "${gluetun.network.ipv4.host}/32"
          ];
          ExecStart = "${lib.getExe soularrEnv} -u ${sources.soularr.src}/soularr.py --no-lock-file --config-dir %d --var-dir /var/lib/soularr";
        };
      };
    };

    timers.soularr = {
      description = "Periodic Soularr Lidarr-to-Slskd sync";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnActiveSec = "2m";
        OnUnitInactiveSec = "${toString soularr.intervalSec}s";
      };
    };
  };
}
