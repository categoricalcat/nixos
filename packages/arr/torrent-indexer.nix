{
  lib,
  buildGoModule,
  fetchFromGitHub,
}:
buildGoModule (finalAttrs: {
  pname = "torrent-indexer";
  version = "0.15.3";
  src = fetchFromGitHub {
    owner = "felipemarinho97";
    repo = "torrent-indexer";
    tag = "v${finalAttrs.version}";
    hash = "sha256-yPL6WwCcAOqnNJoPTf4QBolFQ3+v5wKzpyEqoYdA1u8=";
  };
  vendorHash = "sha256-kOlrbUOzYQDepvgQKU+y0IMZ/hzPHVdbUGaKL0gf0EI=";
  strictDeps = true;
  env.CGO_ENABLED = "0";
  # Upstream tests scrape live external tracker domains.
  doCheck = false;
  meta = {
    description = "Brazilian torrent tracker JSON search API";
    homepage = "https://github.com/felipemarinho97/torrent-indexer";
    platforms = lib.platforms.linux;
    mainProgram = "torrent-indexer";
  };
})
