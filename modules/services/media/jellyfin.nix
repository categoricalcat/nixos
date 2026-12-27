{
  config,
  lib,
  pkgs,
  allAddresses ? null,
  ...
}:

let
  cfg = config.yi.services.jellyfin;
  jsonFormat = pkgs.formats.json { };
  inherit (import ../../virtualisation/container-identity.nix { inherit lib; }) pin;

  mkOpt =
    type: default: description:
    lib.mkOption { inherit type default description; };

  hostRecord =
    if allAddresses != null && allAddresses.hosts ? ${config.networking.hostName} then
      allAddresses.hosts.${config.networking.hostName}
    else
      null;
  jellyfinService =
    if hostRecord != null && (hostRecord.services or { }) ? jellyfin then
      hostRecord.services.jellyfin
    else
      null;
  gatewayLan =
    if allAddresses != null && allAddresses.hosts ? yirukou then
      allAddresses.hosts.yirukou.network.lan.ipv4.host
    else
      null;

  defaultSubnets =
    if allAddresses != null && hostRecord != null then
      lib.unique (
        (allAddresses.proxyTrustedCidrs or [ ])
        ++ lib.optional (hostRecord.network.tailscale.ipv4 ? cidr) hostRecord.network.tailscale.ipv4.cidr
        ++ lib.optional (allAddresses.tailscale ? ulaCidr) allAddresses.tailscale.ulaCidr
      )
    else
      [ ];

  # Derive Jellyfin UI culture, metadata language/country, and subtitle codes
  # from NixOS i18n (populated by locale.nix) so languages live in one place.
  parseLocale =
    spec:
    let
      m = builtins.match "^([a-z]{2})_([A-Z]{2}|[0-9]{3})([.@/].*)?$" spec;
    in
    if m == null then
      null
    else
      let
        lang = builtins.elemAt m 0;
        country = builtins.elemAt m 1;
      in
      {
        inherit lang country;
        bcp47 = "${lang}-${country}";
      };

  # Regional variants that Jellyfin's iso6392.txt distinguishes explicitly; all
  # other locales collapse to their two-letter language code (en_GB/en_US -> en).
  jellyfinRegionalTags = [
    "es-419"
    "fr-ca"
    "pt-br"
    "pt-pt"
    "zh-cn"
    "zh-hans"
    "zh-hant"
    "zh-hk"
    "zh-tw"
  ];
  subtitleCodeFor =
    loc:
    let
      regional = lib.toLower loc.bcp47;
    in
    if lib.elem regional jellyfinRegionalTags then regional else loc.lang;

  iso6392ByLang = {
    de = "deu";
    en = "eng";
    es = "spa";
    fr = "fra";
    it = "ita";
    ja = "jpn";
    ko = "kor";
    pt = "por";
    zh = "zho";
  };

  defaultLocale = parseLocale config.i18n.defaultLocale;
  allLocales = lib.filter (l: l != null) (
    map parseLocale ([ config.i18n.defaultLocale ] ++ config.i18n.extraLocales)
  );
  localeSubtitleLanguages = lib.unique (map subtitleCodeFor allLocales);
  defaultSubtitlePreference =
    if defaultLocale != null && iso6392ByLang ? ${defaultLocale.lang} then
      iso6392ByLang.${defaultLocale.lang}
    else
      null;

  localeSystemDefaults = lib.optionalAttrs (defaultLocale != null) {
    UICulture = defaultLocale.bcp47;
    PreferredMetadataLanguage = defaultLocale.lang;
    MetadataCountryCode = defaultLocale.country;
  };

  xmlStringList =
    tag: items:
    if items == [ ] then
      "  <${tag} />"
    else
      "  <${tag}>\n"
      + lib.concatMapStringsSep "\n" (item: "    <string>${lib.escapeXML item}</string>") items
      + "\n  </${tag}>";

  net = cfg.network;
  networkXml = pkgs.writeText "jellyfin-network.xml" ''
    <?xml version="1.0" encoding="utf-8"?>
    <NetworkConfiguration xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">
      <BaseUrl>${lib.escapeXML net.baseUrl}</BaseUrl>
      <EnableHttps>${lib.boolToString net.enableHttps}</EnableHttps>
      <RequireHttps>${lib.boolToString net.requireHttps}</RequireHttps>
      <CertificatePath />
      <CertificatePassword />
      <InternalHttpPort>${toString net.internalHttpPort}</InternalHttpPort>
      <InternalHttpsPort>${toString net.internalHttpsPort}</InternalHttpsPort>
      <PublicHttpPort>${toString net.publicHttpPort}</PublicHttpPort>
      <PublicHttpsPort>${toString net.publicHttpsPort}</PublicHttpsPort>
      <AutoDiscovery>${lib.boolToString net.autoDiscovery}</AutoDiscovery>
      <EnableUPnP>false</EnableUPnP>
      <EnableIPv4>${lib.boolToString net.enableIPv4}</EnableIPv4>
      <EnableIPv6>${lib.boolToString net.enableIPv6}</EnableIPv6>
      <EnableRemoteAccess>${lib.boolToString net.enableRemoteAccess}</EnableRemoteAccess>
    ${xmlStringList "LocalNetworkSubnets" net.localNetworkSubnets}
    ${xmlStringList "LocalNetworkAddresses" net.localNetworkAddresses}
    ${xmlStringList "KnownProxies" net.knownProxies}
      <IgnoreVirtualInterfaces>${lib.boolToString net.ignoreVirtualInterfaces}</IgnoreVirtualInterfaces>
    ${xmlStringList "VirtualInterfaceNames" net.virtualInterfaceNames}
      <EnablePublishedServerUriByRequest>${lib.boolToString net.enablePublishedServerUriByRequest}</EnablePublishedServerUriByRequest>
    ${xmlStringList "PublishedServerUriBySubnet" net.publishedServerUriBySubnet}
    ${xmlStringList "RemoteIPFilter" net.remoteIPFilter}
      <IsRemoteIPFilterBlacklist>${lib.boolToString net.isRemoteIPFilterBlacklist}</IsRemoteIPFilterBlacklist>
    </NetworkConfiguration>
  '';

  # Strip unset (null) and empty-object ({ }) keys while preserving explicit
  # empty lists ([ ]), which carry distinct meaning (e.g. enabledLibraries = []).
  compactAttrs = lib.filterAttrs (_: value: value != null && value != { });

  userCredName = idx: "user_pw_${toString idx}";
  indexedUsers = lib.imap0 (idx: user: { inherit idx user; }) cfg.users;

  userTargets = map (
    { idx, user }:
    compactAttrs {
      inherit (user)
        name
        passwordKey
        enabledLibraries
        policy
        ;
      passwordCredential = if user.passwordSecret != null then userCredName idx else null;
      configuration =
        lib.optionalAttrs (defaultSubtitlePreference != null) {
          SubtitleLanguagePreference = defaultSubtitlePreference;
        }
        // user.configuration;
    }
  ) indexedUsers;

  libraryTargets = map (
    library:
    let
      isVideo = lib.elem library.collectionType [
        "movies"
        "tvshows"
      ];
    in
    compactAttrs {
      inherit (library)
        name
        collectionType
        paths
        ;
      options =
        lib.optionalAttrs (isVideo && localeSubtitleLanguages != [ ]) {
          SubtitleDownloadLanguages = localeSubtitleLanguages;
        }
        // library.options;
    }
  ) cfg.libraries;

  pluginTargets = map (
    plugin:
    compactAttrs {
      inherit (plugin)
        name
        version
        repositoryUrl
        configuration
        ;
    }
  ) cfg.plugins;

  reconcileTargets = jsonFormat.generate "jellyfin-reconcile-targets.json" (compactAttrs {
    baseUrl = "http://127.0.0.1:${toString net.internalHttpPort}${net.baseUrl}";
    inherit (cfg)
      pruneLibraries
      encoding
      branding
      ;
    system = localeSystemDefaults // cfg.system;
    libraries = if cfg.libraries != [ ] then libraryTargets else null;
    users = if cfg.users != [ ] then userTargets else null;
    plugins = if cfg.plugins != [ ] then pluginTargets else null;
  });

  apiKeyCred = "api_key:${config.sops.secrets.${cfg.apiKeySecret}.path}";

  userSecrets = lib.unique (
    lib.concatMap (user: lib.optional (user.passwordSecret != null) user.passwordSecret) cfg.users
  );

  userCredentials = lib.concatMap (
    { idx, user }:
    lib.optional (user.passwordSecret != null)
      "${userCredName idx}:${config.sops.secrets.${user.passwordSecret}.path}"
  ) indexedUsers;

  extraLibraryPaths = lib.filter (p: p != "/persist/media" && !lib.hasPrefix "/persist/media/" p) (
    lib.concatMap (l: l.paths) cfg.libraries
  );

  lowerNames = list: map (item: lib.toLower item.name) list;
  hasUniqueNames =
    list:
    let
      names = lowerNames list;
    in
    lib.length names == lib.length (lib.unique names);
  declaredLibraryNames = lowerNames cfg.libraries;
  unknownEnabledLibraries = lib.concatMap (
    user:
    lib.optionals (user.enabledLibraries != null && cfg.libraries != [ ]) (
      lib.filter (name: !lib.elem (lib.toLower name) declaredLibraryNames) user.enabledLibraries
    )
  ) cfg.users;
  validBrandingKeys = [
    "CustomCss"
    "LoginDisclaimer"
    "SplashscreenEnabled"
  ];
  unknownBrandingKeys = lib.subtractLists validBrandingKeys (lib.attrNames cfg.branding);

  reconcileEnabled = cfg.reconcile.enable;
  hasLocalIngress =
    config.services.nginx.enable
    && (config.yi.ingress.role or null) == "local"
    && jellyfinService != null
    && (jellyfinService ? domain);
in
{
  options.yi.services.jellyfin = {
    package = lib.mkOption {
      type = lib.types.package;
      description = "Jellyfin tooling package providing jellyfin-reconcile and jellyfin-seed-apikey.";
    };

    systemdHardening =
      mkOpt (lib.types.attrsOf lib.types.anything) { }
        "Baseline systemd serviceConfig hardening attributes applied to jellyfin-reconcile.";

    apiKeySecret =
      mkOpt lib.types.str "services/jellyfin/api_key"
        "SOPS secret name holding the Jellyfin API key used by jellyfin-reconcile.";

    reconcile.enable =
      mkOpt lib.types.bool true
        "Run jellyfin-reconcile.service after Jellyfin starts to converge REST API settings.";

    hardwareAcceleration = {
      enable = lib.mkEnableOption "VA-API hardware acceleration and DRM render node access for Jellyfin";
      device =
        mkOpt lib.types.path "/dev/dri/renderD128"
          "DRM render node path allowed on jellyfin.service.";
    };

    network = {
      baseUrl = mkOpt lib.types.str "" "URL base path prefix served by Jellyfin.";
      enableHttps = mkOpt lib.types.bool false "Enable native TLS on Jellyfin.";
      requireHttps = mkOpt lib.types.bool false "Redirect HTTP requests to HTTPS inside Jellyfin.";
      internalHttpPort = mkOpt lib.types.port (
        if jellyfinService != null then jellyfinService.port else 8096
      ) "Internal HTTP port bound by Kestrel.";
      internalHttpsPort = mkOpt lib.types.port 8920 "Internal HTTPS port.";
      publicHttpPort = mkOpt lib.types.port 8096 "Advertised public HTTP port.";
      publicHttpsPort = mkOpt lib.types.port 8920 "Advertised public HTTPS port.";
      autoDiscovery = mkOpt lib.types.bool false "Enable UDP 7359 LAN auto-discovery listener.";
      enableIPv4 = mkOpt lib.types.bool true "Enable IPv4 support.";
      enableIPv6 = mkOpt lib.types.bool false "Enable IPv6 support.";
      enableRemoteAccess = mkOpt lib.types.bool true "Allow clients outside LocalNetworkSubnets.";
      localNetworkSubnets =
        mkOpt (lib.types.listOf lib.types.str) defaultSubnets
          "CIDR subnets treated as local LAN by Jellyfin.";
      localNetworkAddresses = mkOpt (lib.types.listOf lib.types.str) [
        "127.0.0.1"
      ] "IP addresses bound by Kestrel (loopback-only behind local ingress).";
      knownProxies = mkOpt (lib.types.listOf lib.types.str) (
        [ "127.0.0.1" ] ++ lib.optional (gatewayLan != null) gatewayLan
      ) "Reverse proxy IPs trusted for X-Forwarded-* headers.";
      ignoreVirtualInterfaces =
        mkOpt lib.types.bool true
          "Ignore virtual interfaces matching virtualInterfaceNames.";
      virtualInterfaceNames = mkOpt (lib.types.listOf lib.types.str) [
        "veth"
      ] "Interface prefixes ignored when binding.";
      enablePublishedServerUriByRequest =
        mkOpt lib.types.bool false
          "Derive published server URI from HTTP request headers.";
      publishedServerUriBySubnet =
        mkOpt (lib.types.listOf lib.types.str) [ ]
          "Per-subnet published server URI overrides.";
      remoteIPFilter = mkOpt (lib.types.listOf lib.types.str) [ ] "Remote IP allowlist/denylist entries.";
      isRemoteIPFilterBlacklist =
        mkOpt lib.types.bool false
          "Interpret remoteIPFilter as a denylist instead of an allowlist.";
    };

    system =
      mkOpt jsonFormat.type { }
        "Partial ServerConfiguration keys merged via /System/Configuration.";
    encoding =
      mkOpt jsonFormat.type { }
        "Partial EncodingOptions keys merged via /System/Configuration/encoding.";
    branding =
      mkOpt jsonFormat.type { }
        "BrandingOptions keys applied via /System/Configuration/Branding.";
    pruneLibraries =
      mkOpt lib.types.bool false
        "Delete virtual folders not listed in yi.services.jellyfin.libraries.";

    libraries = mkOpt (lib.types.listOf (
      lib.types.submodule {
        options = {
          name = lib.mkOption {
            type = lib.types.str;
            description = "Display name of the virtual folder.";
          };
          collectionType =
            mkOpt (lib.types.nullOr lib.types.str) null
              "Jellyfin CollectionTypeOptions value (movies, tvshows, music, books, ...).";
          paths = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            description = "Host directories mounted in this library.";
          };
          options = mkOpt jsonFormat.type { } "Partial LibraryOptions merged onto the library.";
        };
      }
    )) [ ] "Declarative Jellyfin virtual libraries.";

    users = mkOpt (lib.types.listOf (
      lib.types.submodule {
        options = {
          name = lib.mkOption {
            type = lib.types.str;
            description = "Jellyfin username.";
          };
          passwordSecret =
            mkOpt (lib.types.nullOr lib.types.str) null
              "Optional SOPS secret name used only when creating a missing user or completing cold-start setup.";
          passwordKey =
            mkOpt (lib.types.nullOr lib.types.str) null
              "Optional key= prefix to extract from a key=value credentials file.";
          enabledLibraries = mkOpt (lib.types.nullOr (
            lib.types.listOf lib.types.str
          )) null "Optional library names resolved to EnabledFolders GUIDs (sets EnableAllFolders = false).";
          policy = mkOpt jsonFormat.type { } "Partial UserPolicy merged via /Users/{id}/Policy.";
          configuration =
            mkOpt jsonFormat.type { }
              "Partial UserConfiguration merged via /Users/Configuration.";
        };
      }
    )) [ ] "Declarative Jellyfin users, policies, and playback preferences.";

    plugins = mkOpt (lib.types.listOf (
      lib.types.submodule {
        options = {
          name = lib.mkOption {
            type = lib.types.str;
            description = "Plugin package name in a configured repository.";
          };
          version = mkOpt (lib.types.nullOr lib.types.str) null "Optional pinned plugin version.";
          repositoryUrl =
            mkOpt (lib.types.nullOr lib.types.str) null
              "Optional plugin repository manifest URL.";
          configuration =
            mkOpt jsonFormat.type { }
              "Partial plugin configuration merged via /Plugins/{id}/Configuration.";
        };
      }
    )) [ ] "Declarative Jellyfin plugins and per-plugin configuration.";
  };

  config = lib.mkIf config.services.jellyfin.enable {
    assertions = [
      {
        assertion = lib.all (library: library.paths != [ ]) cfg.libraries;
        message = "yi.services.jellyfin.libraries: every declared library must specify at least one path.";
      }
      {
        assertion = hasUniqueNames cfg.libraries;
        message = "yi.services.jellyfin.libraries: duplicate library names (case-insensitive).";
      }
      {
        assertion = hasUniqueNames cfg.users;
        message = "yi.services.jellyfin.users: duplicate user names (case-insensitive).";
      }
      {
        assertion = unknownEnabledLibraries == [ ];
        message = "yi.services.jellyfin.users: enabledLibraries references undeclared libraries: ${toString unknownEnabledLibraries}";
      }
      {
        assertion = lib.all (user: user.passwordKey == null || user.passwordSecret != null) cfg.users;
        message = "yi.services.jellyfin.users: passwordKey requires passwordSecret to be set.";
      }
      {
        assertion = unknownBrandingKeys == [ ];
        message = "yi.services.jellyfin.branding: unknown BrandingOptionsDto keys: ${toString unknownBrandingKeys}";
      }
    ];

    users.groups.media.gid = lib.mkDefault (pin 330);

    hardware.graphics.enable = lib.mkIf cfg.hardwareAcceleration.enable true;

    services = {
      jellyfin.group = "media";
      # Never expose Jellyfin's unauthenticated /metrics endpoint through nginx
      # (case-insensitive because ASP.NET Core routing matches /Metrics too).
      nginx.virtualHosts = lib.mkIf hasLocalIngress {
        ${jellyfinService.domain}.locations."~* ^/metrics(/|$)".return = 404;
      };
    };

    sops.secrets = lib.mkIf reconcileEnabled (
      {
        ${cfg.apiKeySecret}.restartUnits = [
          "jellyfin.service"
          "jellyfin-reconcile.service"
        ];
      }
      // lib.genAttrs userSecrets (_: {
        restartUnits = [ "jellyfin-reconcile.service" ];
      })
    );

    systemd = {
      tmpfiles.rules = [
        "d /persist/media 2775 root media - -"
      ];

      services = {
        jellyfin = {
          after = lib.optionals reconcileEnabled [ "sops-install-secrets.service" ];
          wants = lib.optionals reconcileEnabled [ "sops-install-secrets.service" ];
          restartTriggers = [ networkXml ] ++ lib.optionals reconcileEnabled [ cfg.package ];

          # Render network.xml before Kestrel binds sockets so listen address, port,
          # and proxy trust apply even on a clean first boot; seed the SOPS API key
          # directly into jellyfin.db as User=jellyfin once the DB exists.
          preStart = lib.mkBefore (
            ''
              ${lib.getExe' pkgs.coreutils "install"} -Dm0640 ${networkXml} ${lib.escapeShellArg "${config.services.jellyfin.configDir}/network.xml"}
            ''
            + lib.optionalString reconcileEnabled ''
              ${lib.getExe' cfg.package "jellyfin-seed-apikey"} \
                ${lib.escapeShellArg "${config.services.jellyfin.dataDir}/data/jellyfin.db"} \
                "$CREDENTIALS_DIRECTORY/api_key"
            ''
          );

          serviceConfig = {
            # Upstream jellyfin unit defaults restrict media dir sharing; match shared media permissions.
            UMask = lib.mkForce "0002";
            PrivateUsers = lib.mkForce "identity";
            ReadWritePaths = lib.unique ([ "/persist/media" ] ++ extraLibraryPaths);
          }
          // lib.optionalAttrs cfg.hardwareAcceleration.enable {
            DeviceAllow = [ "${cfg.hardwareAcceleration.device} rw" ];
            SupplementaryGroups = [
              "render"
              "video"
            ];
          }
          // lib.optionalAttrs reconcileEnabled {
            LoadCredential = [ apiKeyCred ];
          };
        };

        jellyfin-reconcile = lib.mkIf reconcileEnabled {
          description = "Reconcile Jellyfin system, encoding, branding, libraries, users, and plugins";
          after = [
            "jellyfin.service"
            "sops-install-secrets.service"
          ];
          wants = [
            "jellyfin.service"
            "sops-install-secrets.service"
          ];
          wantedBy = [ "multi-user.target" ];
          restartTriggers = [
            reconcileTargets
            cfg.package
          ];
          # Node.js JIT needs writable executable mappings, and its fs layer
          # chowns (@chown sits outside @system-service).
          serviceConfig =
            removeAttrs cfg.systemdHardening [
              "MemoryDenyWriteExecute"
              "ProcSubset"
            ]
            // {
              SystemCallFilter = lib.splitString " " "@system-service ~@privileged @chown";
              Type = "oneshot";
              RemainAfterExit = true;
              DynamicUser = true;
              ExecStart = "${lib.getExe' cfg.package "jellyfin-reconcile"} ${reconcileTargets} %d";
              IPAddressDeny = "any";
              IPAddressAllow = "localhost";
              LoadCredential = [ apiKeyCred ] ++ userCredentials;
            };
        };
      };
    };
  };
}
