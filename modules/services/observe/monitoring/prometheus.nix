{
  allAddresses,
  config,
  lib,
  ...
}:

let
  inherit (allAddresses) monitoring;
  monitoringLib = import ./lib.nix;
  centralHost = monitoringLib.getCentralHost allAddresses;
  prometheus = centralHost.services.prometheus;
  exporterMetadata = monitoring.exporters;
  mtls = config.yi.mtls;

  # Every exporter is reached through its host's ingress, path-prefixed by the
  # registry name, so no exporter port is ever dialled directly.
  exporterTarget = host: monitoringLib.ingressAddress allAddresses.hosts.${host};

  # Present the scraper's client certificate and verify the peer against the
  # internal CA. Targets are IP literals, verified through their IP SAN.
  ingressTls = lib.optionalAttrs mtls.enable {
    scheme = "https";
    tls_config = {
      ca_file = mtls.caFile;
      cert_file = mtls.clientCert;
      key_file = mtls.clientKey;
    };
  };

  mkScrapeConfig =
    exporter: spec:
    {
      job_name = exporter;
      metrics_path = "/${exporter}/metrics";
      static_configs = map (host: {
        targets = [ (exporterTarget host) ];
        labels = { inherit host; };
      }) (monitoringLib.resolveHosts monitoring spec.hosts);
      relabel_configs = monitoringLib.hostRelabelConfig;
    }
    // lib.optionalAttrs (spec ? scrapeInterval) {
      scrape_interval = spec.scrapeInterval;
    }
    // lib.optionalAttrs (spec ? metricRelabelConfigs) {
      metric_relabel_configs = spec.metricRelabelConfigs;
    }
    // ingressTls;

  # Jobs whose backend lives on the central host itself and has no registry
  # entry: they stay on loopback and stay plain HTTP.
  mkCentralScrapeJob =
    jobName: target: extra:
    {
      job_name = jobName;
      static_configs = [
        {
          targets = [ target ];
          labels.host = monitoring.centralHost;
        }
      ];
      relabel_configs = monitoringLib.hostRelabelConfig;
    }
    // extra;

  mkCentralIngressJob =
    jobName: metrics_path:
    mkCentralScrapeJob jobName (monitoringLib.ingressAddress centralHost) (
      { inherit metrics_path; } // ingressTls
    );

  # One blackbox probe job for every (scrape host x probe). A host skips its
  # own peer entry for every layer except DNS: ICMP and HTTP self-probes
  # measure nothing the exporters do not already cover, but the `dns`/`dns6`
  # self-probe is what keeps the resolver chain under test — on `yifuwuqi` that
  # chain is stub -> DoT -> AdGuard -> Unbound, so the relay hop is measured
  # without a second exporter. The blackbox module name equals the probe's
  # layer.
  selfProbeable = probe: probe.scope == "lan" && lib.hasPrefix "dns" probe.layer;
  probeScrapeConfig = {
    job_name = "probe";
    metrics_path = "/blackbox/probe";
    static_configs = lib.concatMap (
      host:
      map
        (probe: {
          targets = [ probe.target ];
          labels = {
            inherit host;
            inherit (probe)
              layer
              family
              peer
              scope
              tier
              ;
            __param_module = probe.layer;
            __tmp_address = exporterTarget host;
          };
        })
        (
          lib.filter (
            probe: if selfProbeable probe then probe.peer == host else probe.peer != host
          ) monitoring.probes
        )
    ) monitoring.scrapeHosts;
    relabel_configs = [
      {
        source_labels = [ "__address__" ];
        target_label = "__param_target";
      }
      {
        source_labels = [ "__param_target" ];
        target_label = "instance";
      }
      {
        source_labels = [ "__tmp_address" ];
        target_label = "__address__";
      }
    ];
  }
  // ingressTls;
in
{
  imports = [ ../../ingress/mtls ];

  config = lib.mkMerge [
    {
      assertions = [
        (monitoringLib.mkCentralHostAssertion {
          modulePath = "modules/services/observe/monitoring/prometheus.nix";
          inherit monitoring;
          hostName = config.networking.hostName;
        })
      ];
    }
    (lib.mkIf config.services.prometheus.enable {
      services.prometheus = {
        listenAddress = "127.0.0.1";
        inherit (prometheus) port;
        retentionTime = "30d";
        enableReload = true;
        # The scrape TLS blocks point at the client key under /persist/keys/mtls,
        # which cannot exist inside the build sandbox; syntax-only keeps promtool
        # checking the config shape without demanding the runtime files.
        checkConfig = "syntax-only";

        globalConfig = {
          scrape_interval = "15s";
          evaluation_interval = "15s";
        };

        ruleFiles = [
          ./rules/crypto.yml
          ./rules/hydra.yml
        ];

        scrapeConfigs = [
          (mkCentralScrapeJob "prometheus" "127.0.0.1:${toString prometheus.port}" { })
          (mkCentralIngressJob "loki" "/loki/metrics")
          (mkCentralIngressJob "grafana" "/grafana/metrics")
          probeScrapeConfig
        ]
        ++ lib.optionals (config.yi.services.hydra.enable or false) [
          (mkCentralScrapeJob "hydra-queue-runner" "127.0.0.1:${toString centralHost.services.hydra.restPort}"
            { }
          )
          (mkCentralScrapeJob "hydra-notify"
            "127.0.0.1:${toString centralHost.services.hydra.notifyMetricsPort}"
            { }
          )
        ]
        ++ lib.optionals (config.yi.services.nixCache.enable or false) [
          (mkCentralScrapeJob "nix-cache" "127.0.0.1:${toString centralHost.services.nix-cache.port}" { })
        ]
        ++ lib.mapAttrsToList mkScrapeConfig exporterMetadata;
      };
    })
  ];
}
