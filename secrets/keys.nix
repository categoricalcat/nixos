# bad faith, are we? c:
let
  keysFolder = "/persist/keys";

  # One block per machine: identities it owns and identities it accepts.
  # let is recursive, so allow-lists can name sibling machines and rootAdmins
  # without rec.
  yifuwuqi = {
    host = {
      ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFg0dxFNC3NV4CrwxgpVbFiALycEquvuP3WzWgaY4/a3 root@nixos";
      age = "age166h46fnvf528q282gyvz43k72dk2rsmpvc63nwrv45r9ceuj7qdqxq0day";
    };
    yi.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDeXXVs6DAB79MLlw8ObQvY2j1Ld5ROaicFOurYgMBZX yi@yifuwuqi";
    ai.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIfeDtTmqxtZAJem+P21xb+YSFxUQW1UP2NCVFy10YAJ ai@yifuwuqi";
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
      ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAlLwAuRQDI58Jmpzv7G5V8ltbEdtgMErZUTG65ZUFzx root@yitaishi";
      age = "age16wh0k266hst8yffnwgxedksftqme6qjr3rxz453ezrl5yft47uwsfhye9m";
    };
    yi.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINUpbp6NRYWITCqLUv3vLwbzH+R2wONlUHRSUvQgtQnr";
    ai.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAeFhfoGC6M5MfcnqSPTU0yRnxTHT6MxYUiR2HqjXYRt ai@yitaishi";
    allow = {
      root = rootAdmins;
      yi = [ ];
      ai = aiAgent;
    };
  };

  yirukou = {
    host = {
      ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPcmdHKr8j7x8uIx4qZ6qJTMS47YGsKHv1udKpR8eRbn root@nixos";
      age = "age1netr6u2q9ecz56cslyhka9gqujgdul0zhgrppnnfw0v9wx46f3xqmte9an";
    };
    yi.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICU0876qeNJLIxk1PPOknm8gWxlbqbuSuy89FPofzh7W yi@yirukou";
    ai.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICKpimnH0veob7IVu4y1EWEmicQFLrMSXf185BOjMzDi ai@yirukou";
    allow = {
      root = rootAdmins;
      yi = [ yifuwuqi.yi.ssh ];
      ai = aiAgent;
    };
  };

  yixiaoqing = {
    host = {
      ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA9kVxqYIW4P8q9jm0DZ4YdZUynbgsUYoMR023HUhMZN root@fuyidong";
      age = "age1u65y7my2zrctutytmhwjdjnrlqvk6x5vs42s4z333wldy9djeywsd63svn";
    };
    yi.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEnmvcucoKU8G0WLIV6NMsen1Es94bC/3yCRwOLEV2mP";
    ai.ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMvsQ0jz1OKb1QOm7VfniDauBrCa1WeZNwnXzhIf1dud ai@yixiaoqing";
    allow = {
      root = rootAdmins;
      yi = [ ];
      ai = aiAgent;
    };
  };

  yichuang = {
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
    deployPublicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINg1PN5erwfilOhC9MEMSgEf0Mvvnh9+cv/l2oRorDuX nix-builder@yifuwuqi";
  };

  # Clients (yitaishi, yixiaoqing) and core server (yifuwuqi) can admin the gang as root;
  # perimeter gateway (yirukou) cannot SSH into other nodes as root.
  rootAdmins = [
    ci.deployPublicKey
    machines.yifuwuqi.host.ssh
    machines.yitaishi.host.ssh
    machines.yixiaoqing.host.ssh
  ];
  aiAgent = [ machines.yifuwuqi.ai.ssh ];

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

  hosts = builtins.mapAttrs (_: machine: {
    sshPublicKey = machine.host.ssh;
    ageRecipient = machine.host.age;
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
        value = builtins.mapAttrs (_: machine: machine.allow.${account}) machines;
      })
      [
        "root"
        "yi"
        "ai"
      ]
  );

  # Only root decrypts SOPS secrets using the per-machine host key.
  sopsAgeRecipients = map (machine: machine.host.age) (builtins.attrValues keyed);

  # SOPS creation rules: one key group holding every keyed host's age
  # recipient. Parameterized so scripts/sync-secrets.sh (real fleet keys via
  # sopsYaml) and test.nix (synthetic keys) render the same shape.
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
    sopsDir = "${keysFolder}/sops";
    sopsDefaultFile = "${keysFolder}/sops/secrets.yaml";
    sopsAgePqKey = "${keysFolder}/sops/age-pq.key";
    userGitSshKey = homeDir: "${homeDir}/.ssh/id_git_ed25519";
    gitSigningKey = homeDir: "${homeDir}/.ssh/id_git_ed25519.pub";
  };

  inherit
    hosts
    users
    ci
    access
    sopsAgeRecipients
    sopsYamlFor
    ;

  sopsYaml = sopsYamlFor sopsAgeRecipients;
}
