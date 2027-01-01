# Contracts are pure-evaluation security invariants over the declared
# configuration (`self.nixosConfigurations`): they assert current policy,
# never aspiration. Failures throw `contract <name> failed for <host>: <why>`
# at evaluation time, so `nix flake check --no-build` and CI fail early
# without building.
{ self, lib, ... }:
let
  contract =
    name: host: cond: why:
    if cond then
      "contract ${name} passed for ${host}"
    else
      throw "contract ${name} failed for ${host}: ${why}";

  args = {
    inherit self lib contract;
    addresses = import ../../../modules/addresses.nix;
    contractIssues =
      name: host: issues:
      contract name host (issues == [ ]) (lib.concatStringsSep "; " issues);

    # Generated configs indent with spaces only.
    lines = text: map (l: lib.concatStrings (lib.match " *(.*)" l)) (lib.splitString "\n" text);
  };

  gang = import ./gang.nix args;
  hardening = import ./hardening.nix args;
  ssh = import ./ssh.nix args;
  crypto = import ./crypto.nix args;
  ingress = import ./ingress.nix args;
  networking = import ./networking.nix args;

  # This order determines both the first evaluation failure and the build log.
  contractResults =
    gang.baseline
    ++ ssh.hardening
    ++ gang.containerIdentity
    ++ gang.containerRestartPolicy
    ++ hardening.baseline
    ++ hardening.completeness
    ++ hardening.bindPathsUnique
    ++ gang.deployRegistry
    ++ crypto.ssh
    ++ crypto.tls
    ++ crypto.lan
    ++ crypto.sops
    ++ import ./ai.nix args
    ++ import ./arr.nix args
    ++ import ./ci.nix args
    ++ networking.tailscale
    ++ [
      ssh.gateCoverage
      ingress.proxyAllowlist
      ingress.ddrDoh
      ingress.ingressAllowlist
      ingress.authGate
      ingress.edgeProxyHeaders
      ingress.vhostNaming
      networking.edgeNoTcp
      networking.dnsAuthority
      networking.dnsHygiene
      gang.deploySshPort
      gang.cdRegistry
    ]
    ++ networking.resolverPath
    ++ networking.listenerExposure
    ++ networking.llamaCppIngress
    ++ networking.aiMonitoringIngress;
in
{
  perSystem = { pkgs, ... }: {
    checks.contracts = pkgs.runCommand "check-config-contracts" { } ''
      printf '%s\n' ${lib.escapeShellArgs contractResults}
      touch "$out"
    '';
  };
}
