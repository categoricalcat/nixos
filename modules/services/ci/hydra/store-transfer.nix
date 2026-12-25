# Store-transfer deadlock and upload/import stall-timeout fixes for the Hydra
# coordinator and remote builder. Declared here, not in the flake's overlay
# list, so other hosts stay unpatched.
{
  nixpkgs.overlays = [
    (
      _final: prev:
      let
        patch =
          pkg:
          pkg.overrideAttrs (old: {
            patches = (old.patches or [ ]) ++ [
              ./store-transfer-deadlock.patch
              ./store-transfer-upload-timeout.patch
            ];
          });
      in
      {
        hydra-builder = patch prev.hydra-builder;
        hydra-queue-runner = patch prev.hydra-queue-runner;
      }
    )
  ];
}
