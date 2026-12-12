{
  self,
  lib,
  ...
}:
let
  addresses = import ../../modules/addresses.nix;

  # Exporter matrix for the generated monitoring fragment: which registry
  # exporter is enabled on which scrape host, with the evaluated port
  # (exporter ports come from module defaults, not the registry).
  exporterMatrix =
    let
      names = lib.attrNames addresses.monitoring.exporters;
      hosts = addresses.monitoring.scrapeHosts;
    in
    lib.genAttrs names (
      name:
      let
        exporterOn = h: self.nixosConfigurations.${h}.config.services.prometheus.exporters.${name};
        hs = lib.filter (h: (exporterOn h).enable) hosts;
        ports = lib.unique (map (h: (exporterOn h).port) hs);
      in
      {
        hosts = hs;
        # The fragment renders one port per exporter, so diverging per-host
        # ports fail here instead of rendering the first host's value.
        port =
          if ports == [ ] then
            null
          else if lib.length ports == 1 then
            builtins.head ports
          else
            throw "exporter ${name}: ports differ across hosts (${toString ports}); docs/generate.nix renders one port per exporter";
      }
    );

  # Registry-derived mdbook fragments (docs/src/generated/), rendered by
  # docs/generate.nix. Committed fragments must match this derivation; the
  # docs-registry-sync check fails on drift.
  docsFragments = import ../../docs/generate.nix {
    inherit lib addresses exporterMatrix;
  };
in
{
  perSystem =
    { pkgs, ... }:
    let
      docsFragmentsDrv = pkgs.linkFarm "docs-registry-fragments" (
        lib.mapAttrsToList (name: text: {
          inherit name;
          path = pkgs.writeText name text;
        }) docsFragments
      );
    in
    {
      checks = {
        # A1: SUMMARY.md chapters (including plans) build cleanly via mdbook;
        # internal file/doc links are verified offline by `docs-links` below.
        docs = pkgs.runCommand "check-docs-build" { } ''
          ${lib.getExe (import ../../docs/builder.nix { inherit pkgs; })} ${
            lib.fileset.toSource {
              root = ../../docs;
              fileset = lib.fileset.unions [
                ../../docs/book.toml
                ../../docs/src
              ];
            }
          } "$out"
        '';

        # Offline link check across docs/src (SUMMARY.md uses mdbook `<>` group
        # headings and is already checked by `docs` above). lychee builds its
        # HTTP client even with --offline, so supply cacert over the sandbox's
        # `/no-cert-file.crt` sentinel.
        docs-links =
          pkgs.runCommand "check-docs-links"
            {
              SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
            }
            ''
              ${lib.getExe pkgs.lychee} --offline --no-progress \
                --root-dir ${self} \
                --exclude-path ${self}/docs/src/SUMMARY.md \
                ${self}/docs/src
              touch "$out"
            '';

        # Registry-derived doc fragments must match the committed tree:
        # render, then fail on any diff (fail-on-change, like treefmt).
        docs-registry-sync = pkgs.runCommand "check-docs-registry-sync" { } ''
          diff -r ${docsFragmentsDrv} ${../../docs/src/generated}
          touch "$out"
        '';
      };

      packages = {
        # Refresh with: nix build .#docs-generated --out-link /tmp/docs-frag
        #   install -m 0644 /tmp/docs-frag/*.md docs/src/generated/
        docs-generated = docsFragmentsDrv;
      };
    };
}
