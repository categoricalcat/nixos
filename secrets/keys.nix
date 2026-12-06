# bad faith, are we? c:
let
  keysFolder = "/persist/keys";

  # The committed key store: registration is installing .pub files under
  # secrets/keys (secrets/scripts/register-keys.sh); Nix reads them as the
  # single source of truth. No literal key strings in this file. The
  # trailing newline is dropped so every value stays byte-identical to the
  # literals this replaced (authorized_keys, known_hosts and sops
  # recipients must not carry embedded newlines).
  pub = rel: builtins.replaceStrings [ "\n" ] [ "" ] (builtins.readFile (./keys + "/${rel}"));

  # One block per machine: identities it owns and identities it accepts.
  # let is recursive, so allow-lists can name sibling machines and rootAdmins
  # without rec.
  yifuwuqi = {
    host = {
      ssh = pub "yifuwuqi/host-ssh.pub";
      sshPq = pub "yifuwuqi/host-ssh-pq.pub";
      age = pub "yifuwuqi/host-age.pub";
      agePq = pub "yifuwuqi/host-age-pq.pub";
    };
    yi.ssh = pub "yifuwuqi/yi-ssh.pub";
    ai.ssh = pub "yifuwuqi/ai-ssh.pub";
    ai.sshPq = pub "yifuwuqi/ai-ssh-pq.pub";
    allow = {
      root = rootAdmins;
      yi = [
        yitaishi.yi.ssh
        yixiaoqing.yi.ssh
      ];
      ai = aiAgent;
    };
  };

  yitaishi = {
    host = {
      ssh = pub "yitaishi/host-ssh.pub";
      sshPq = pub "yitaishi/host-ssh-pq.pub";
      age = pub "yitaishi/host-age.pub";
      agePq = pub "yitaishi/host-age-pq.pub";
    };
    yi.ssh = pub "yitaishi/yi-ssh.pub";
    ai.ssh = pub "yitaishi/ai-ssh.pub";
    ai.sshPq = pub "yitaishi/ai-ssh-pq.pub";
    allow = {
      root = rootAdmins;
      yi = [ ];
      ai = aiAgent;
    };
  };

  yirukou = {
    host = {
      ssh = pub "yirukou/host-ssh.pub";
      sshPq = pub "yirukou/host-ssh-pq.pub";
      age = pub "yirukou/host-age.pub";
      agePq = pub "yirukou/host-age-pq.pub";
    };
    yi.ssh = pub "yirukou/yi-ssh.pub";
    ai.ssh = pub "yirukou/ai-ssh.pub";
    ai.sshPq = pub "yirukou/ai-ssh-pq.pub";
    allow = {
      root = rootAdmins;
      yi = [ yifuwuqi.yi.ssh ];
      ai = aiAgent;
    };
  };

  yixiaoqing = {
    host = {
      ssh = pub "yixiaoqing/host-ssh.pub";
      sshPq = pub "yixiaoqing/host-ssh-pq.pub";
      age = pub "yixiaoqing/host-age.pub";
      agePq = pub "yixiaoqing/host-age-pq.pub";
    };
    yi.ssh = pub "yixiaoqing/yi-ssh.pub";
    ai.ssh = pub "yixiaoqing/ai-ssh.pub";
    ai.sshPq = pub "yixiaoqing/ai-ssh-pq.pub";
    allow = {
      root = rootAdmins;
      yi = [ ];
      ai = aiAgent;
    };
  };

  yichuang = {
    # Not a keyed SOPS host. Placeholder until it mints.
    host.agePq = null;
    allow = {
      root = [ ];
      yi = [ ];
      ai = [ ];
    };
  };

  machines = {
    inherit
      yifuwuqi
      yitaishi
      yirukou
      yixiaoqing
      yichuang
      ;
  };

  ci = {
    # forgejo-runner's host (asserted in modules/services/forgejo-runner.nix):
    # the deploy key is minted, ingested and rotated only there — sops set
    # needs a host that decrypts the fleet ciphertext.
    deployHost = "yifuwuqi";
    deployPublicKey = pub "ci-deploy.pub";
  };

  # Human hardware keys (FIDO2 ed25519-sk, non-extractable + touch per use):
  # fleet-wide yi and root access. One committed .pub file per token.
  yiFidoKeys = map (f: pub "yi-fido/${f}") (
    builtins.attrNames (builtins.readDir (./keys + "/yi-fido"))
  );

  # Clients (yitaishi, yixiaoqing) and core server (yifuwuqi) can admin the gang as root;
  # perimeter gateway (yirukou) cannot SSH into other nodes as root.
  # 4e-final: the fleet trusts PQ host keys only.
  rootAdmins = [
    ci.deployPublicKey
    machines.yifuwuqi.host.sshPq
    machines.yitaishi.host.sshPq
    machines.yixiaoqing.host.sshPq
  ]
  ++ yiFidoKeys;

  # The ai lane is PQ-only (Stage 4e): the ai-ssh wrapper presents
  # yifuwuqi's ML-DSA-44 key and nothing else is authorized.
  aiAgent = [
    machines.yifuwuqi.ai.sshPq
  ];

  keyed = builtins.listToAttrs (
    map
      (name: {
        inherit name;
        value = machines.${name};
      })
      [
        "yifuwuqi"
        "yirukou"
        "yitaishi"
        "yixiaoqing"
      ]
  );

  # Hosts that may receive the committed ciphertext (secrets/secrets.yaml)
  # into /persist: their recipients were in the key group at the Stage 3e
  # rekey, so it decrypts there. yixiaoqing minted after that rekey and
  # decrypts a locally minted minimal ciphertext instead — the repo file
  # is never copied onto it; yichuang holds no sops secrets.
  fleetCipherHosts = [
    "yifuwuqi"
    "yirukou"
    "yitaishi"
  ];

  hosts = builtins.mapAttrs (_: machine: {
    # The classical host pub left with its last consumer (the dual
    # known-hosts pins) at 4e-final.
    sshPqPublicKey = machine.host.sshPq or null;
    ageRecipient = machine.host.age;
    agePqRecipient = machine.host.agePq or null;
  }) keyed;

  users = {
    yi.meshKeys = builtins.mapAttrs (_: machine: {
      sshPublicKey = machine.yi.ssh;
    }) keyed;

    # Read-only `ai` account (see docs/src/services/ai-ssh.md).
    ai.meshKeys = builtins.mapAttrs (_: machine: { sshPublicKey = machine.ai.ssh; }) keyed;
  };

  access = builtins.listToAttrs (
    map
      (account: {
        name = account;
        value = builtins.mapAttrs (
          _: machine: machine.allow.${account} ++ (if account == "yi" then yiFidoKeys else [ ])
        ) machines;
      })
      [
        "root"
        "yi"
        "ai"
      ]
  );

  # Classical age, plus minted age1pq1. A null placeholder stays out.
  sopsAgeRecipients = builtins.concatMap (
    machine: [ machine.host.age ] ++ builtins.filter (r: r != null) [ machine.host.agePq or null ]
  ) (builtins.attrValues keyed);

  # One key group: every keyed host's classical age recipient, plus each
  # minted age1pq1. Parameterized so sync-secrets.sh and test.nix render
  # the same shape. null placeholders are filtered before this runs.
  sopsYamlFor = recipients: ''
    creation_rules:
      - path_regex: (/persist/keys/sops|secrets)/.*\.yaml$
        key_groups:
          - age:
    ${builtins.concatStringsSep "\n" (map (k: "        - ${k}") recipients)}
  '';

in
{
  paths = {
    inherit keysFolder;
    sshHostKey = "${keysFolder}/ssh/ssh_host_ed25519_key";
    sshHostPqKey = "${keysFolder}/ssh/ssh_host_mldsa44_ed25519_key";
    sopsDir = "${keysFolder}/sops";
    sopsDefaultFile = "${keysFolder}/sops/secrets.yaml";
    sopsAgePqKey = "${keysFolder}/sops/age-pq.key";
    # AI lane key, relocated out of /home/yi/.ssh (Stage 4d flips ai-ssh.sh to
    # it and walls the dotfiles dir off from agent daemons).
    aiSshKey = "/var/lib/ai-ssh/id_ai_mldsa44_ed25519";
    # Runtime path where SOPS installs the CI deploy key (forgejo-runner, 4d).
    ciDeployKey = "/var/lib/nix-builder/.ssh/id_deploy";
    userGitSshKey = homeDir: "${homeDir}/.ssh/id_git_ed25519";
    gitSigningKey = homeDir: "${homeDir}/.ssh/id_git_ed25519.pub";
  };

  inherit
    hosts
    users
    ci
    access
    fleetCipherHosts
    sopsAgeRecipients
    sopsYamlFor
    ;

  sopsYaml = sopsYamlFor sopsAgeRecipients;
}
