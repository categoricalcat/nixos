{
  config,
  lib,
  pkgs,
  allAddresses,
  ...
}:

let
  repo = "categoricalcat/nixos";
  forgejoRepo = "yi/nixos";
  services = allAddresses.hosts.yifuwuqi.services;

  # Idiomatic Nix: generate a script to export our dynamic environment variables
  # to the GitHub Actions runner environment.
  setupCiEnv = pkgs.writeShellScriptBin "setup-ci-env" ''
    echo "FORGEJO_INTERNAL_URL=http://127.0.0.1:${toString services.forgejo.httpPort}" >> "$GITHUB_ENV"
    echo "FORGEJO_REPO=${forgejoRepo}" >> "$GITHUB_ENV"
    echo "GITHUB_REPO=${repo}" >> "$GITHUB_ENV"
  '';
in
{
  options.yi.services.githubRunner.enable = lib.mkEnableOption "GitHub Actions runner";

  config = lib.mkIf config.yi.services.githubRunner.enable {
    services.github-runners.nixos = {
      enable = true;
      user = "github-runner";
      group = "github-runner";
      url = "https://github.com/${repo}";
      tokenFile = config.sops.secrets."tokens/github-runner-nixos".path;
      replace = true;
      extraLabels = [
        "self-hosted"
      ];
      extraPackages = with pkgs; [
        bash
        coreutils
        curl
        git
        gnugrep
        gnused
        findutils
        gawk
        gzip
        jq
        nix
        setupCiEnv
      ];
    };

    systemd.services."github-runner-nixos" = {
      wants = [
        "network-online.target"
        "sops-nix.service"
      ];
      after = [
        "network-online.target"
        "sops-nix.service"
      ];
    };

    sops.secrets."tokens/github-runner-nixos" = {
      mode = "0640";
      owner = "github-runner";
      group = "github-runner";
    };
  };
}
