{
  lib,
  symlinkJoin,
  writeShellApplication,
  age,
  coreutils,
  cryptsetup,
  diffutils,
  dosfstools,
  e2fsprogs,
  gnugrep,
  gnused,
  gnutar,
  gptfdisk,
  jq,
  nix,
  openssh,
  openssl,
  shadow,
  sops,
  ssh-to-age,
  util-linux,
}:
let
  script = {
    "ensure-host-key" = ./scripts/identity/ensure-host-key.sh;
    "ensure-user-key" = ./scripts/identity/ensure-user-key.sh;
    "derive-age-key" = ./scripts/identity/derive-age-key.sh;
    "ensure-age-pq-key" = ./scripts/identity/ensure-age-pq-key.sh;
    "ssh-pub-to-age" = ./scripts/identity/ssh-pub-to-age.sh;
    "register-keys" = ./scripts/identity/register-keys.sh;
    "ensure-ci-key" = ./scripts/ci/ensure-ci-key.sh;
    "ensure-hydra-keys" = ./scripts/ci/ensure-hydra-keys.sh;
    "sync-secrets" = ./scripts/sops/sync-secrets.sh;
    "setup-sops" = ./scripts/sops/setup-sops.sh;
    "bootstrap-disk" = ./scripts/disk/bootstrap-disk.sh;
    "mtls-pki-generate" = ./scripts/pki/mtls-pki-generate.sh;
    "mtls-pki-rotate" = ./scripts/pki/mtls-pki-rotate.sh;
  };
  app =
    name: runtimeInputs:
    writeShellApplication {
      inherit name runtimeInputs;
      text = builtins.readFile script.${name};
    };
  # setup-sops chains these; test.nix runs the identity steps directly.
  baseInputs = [
    age
    coreutils
    diffutils
    gnugrep
    openssh
    ssh-to-age
    util-linux
  ];
  # register-keys shells out to these sibling steps instead of re-deriving.
  ensureAgePqKey = app "ensure-age-pq-key" baseInputs;
  sshPubToAge = app "ssh-pub-to-age" baseInputs;
  registerKeys = app "register-keys" (
    baseInputs
    ++ [
      ensureAgePqKey
      sshPubToAge
    ]
  );
  # The key registry owns who may touch the gang ciphertext; the two
  # host-scoped scripts below get the registry's answers baked ahead of
  # their bodies, the same way the mTLS commands get theirs.
  registry = import ./keys.nix;
  constantApp =
    name: constants: runtimeInputs:
    writeShellApplication {
      inherit name runtimeInputs;
      text = constants + builtins.readFile script.${name};
    };
  # CI deploy key: mint/rotate only on the forgejo-runner host — sops set
  # there must decrypt the gang ciphertext.
  ensureCiKey =
    constantApp "ensure-ci-key"
      ''
        CI_HOST="${registry.ci.deployHost}"
      ''
      (
        baseInputs
        ++ [
          jq
          registerKeys
          sops
        ]
      );
  ensureHydraKeys =
    constantApp "ensure-hydra-keys"
      ''
        HYDRA_HOST="${registry.ci.deployHost}"
      ''
      [
        coreutils
        jq
        nix
        openssl
        sops
        util-linux
      ];
  # Ciphertext sync: only gang-cipher hosts take the repo secrets.yaml
  # into /persist; the other hosts keep their locally minted ciphertext.
  syncSecrets = constantApp "sync-secrets" ''
    GANG_CIPHER_HOSTS="${lib.concatStringsSep " " registry.gangCipherHosts}"
  '' baseInputs;
  steps =
    map (name: app name baseInputs) [
      "ensure-host-key"
      "ensure-user-key"
      "derive-age-key"
      "ensure-age-pq-key"
      "ssh-pub-to-age"
    ]
    ++ [
      ensureCiKey
      syncSecrets
    ];
  # The mTLS mesh is the monitoring host pair; the script's address table and
  # SSH port come from the same registry the NixOS modules read, so a renumber
  # cannot desync the minted SANs. Pure builtins, so a package may import it.
  addresses = import ../modules/addresses.nix;
  monitoringLib = import ../modules/services/observe/monitoring/lib.nix;
  inherit (addresses) hosts monitoring;
  mtlsMesh = lib.concatStringsSep " " (
    map (h: "${h}:${monitoringLib.ingressHost hosts.${h}}") (
      lib.unique (
        [
          monitoring.centralHost
          monitoring.proxyHost
        ]
        ++ monitoring.scrapeHosts
        ++ monitoring.logHosts
      )
    )
  );
  # mkSsh pins one listen port gang-wide.
  mtlsSshPort = toString hosts.${monitoring.proxyHost}.ssh.listenPort;
  # The one host allowed to mint the CA, so a peer cannot fork the trust anchor.
  mtlsCaHost = monitoring.centralHost;

  # Two commands, two behaviours. `generate` converges (mint what is missing,
  # push what differs) and is the lane setup-sops chains; `rotate` re-signs one
  # host's pair on demand. Both libs are concatenated ahead of the command body:
  # they are functions-only, so every variable ends up owned by the file
  # shellcheck reports on and no suppression is needed.
  #
  # Both talk to peers — generate to converge the mesh, rotate to deliver a
  # re-signed pair — so both receive the SSH port and the CA host name.
  mtlsCmd =
    cmd: extraInputs:
    writeShellApplication {
      name = "mtls-pki-${cmd}";
      runtimeInputs = [
        coreutils
        openssl
      ]
      ++ extraInputs;
      text = ''
        MTLS_MESH="${mtlsMesh}"
        MTLS_CA_HOST="${mtlsCaHost}"
        MTLS_SSH_PORT="${mtlsSshPort}"
      ''
      + builtins.readFile ../packages/dev-certs/lib.sh
      + builtins.readFile ./scripts/pki/mtls-lib.sh
      + builtins.readFile script.${"mtls-pki-${cmd}"};
    };
  # groupadd on the peer, openssh for the transport, gnutar for the stream.
  mtlsExtra = [
    gnutar
    openssh
    shadow
  ];
  mtlsGenerate = mtlsCmd "generate" mtlsExtra;
  mtlsRotate = mtlsCmd "rotate" mtlsExtra;
in
symlinkJoin {
  name = "secrets";
  paths = steps ++ [
    registerKeys
    (app "setup-sops" (
      steps
      ++ [
        registerKeys
        mtlsGenerate
        coreutils
        gnugrep
        gnused
      ]
    ))
    (app "bootstrap-disk" [
      coreutils
      cryptsetup
      dosfstools
      e2fsprogs
      gnugrep
      gptfdisk
      util-linux
    ])
    mtlsGenerate
    mtlsRotate
    ensureHydraKeys
  ];
  meta = {
    description = "Host identity, SOPS enrollment and disk bootstrap";
    mainProgram = "setup-sops";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
