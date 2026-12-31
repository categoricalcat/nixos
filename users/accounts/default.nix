{
  lib,
  pkgs,
  config,
  ...
}:

let
  keys = import ../../secrets/keys.nix;
  passwordRegistry = import ../../secrets/passwords.nix;
  hostName = config.networking.hostName;
  hasForgejoRunner = config.services.forgejo-runner.instances != { };

  # Capability groups, granted only when the host actually declares the group.
  # Deriving membership from declaration instead of a host flag keeps the list
  # honest: a host without podman/docker/NM cannot inherit a dead membership,
  # and no separate "developer" toggle has to be kept in sync by hand.
  capabilityGroups = [
    "render"
    "video"
    "dialout"
    "networkmanager"
    "tss"
    "plugdev"
    "games"
    "podman"
    "docker"
    "media"
  ];
  grantedGroups = builtins.filter (g: config.users.groups ? ${g}) capabilityGroups;
  # Only hosts with a sops identity can decrypt the hash.
  sopsHost = keys.hosts ? ${hostName};

  # Accounts this module creates that can carry a managed hash. Existence is
  # this module's business; the registry only decides which hosts manage which.
  # Reading config.users.users here would recurse through hashedPasswordFile.
  declaredLogins = [
    "yi"
    "root"
  ]
  ++ lib.optional config.host.workd "workd";
  passwordUsers = builtins.filter (user: lib.elem user declaredLogins) (
    builtins.attrNames (
      lib.filterAttrs (
        _: spec: spec.hosts == null || lib.elem hostName spec.hosts
      ) passwordRegistry.logins
    )
  );
  passwordFile = user: config.sops.secrets."passwords/${user}".path;
  applyPasswords = pkgs.writeShellApplication {
    name = "apply-login-passwords";
    runtimeInputs = [
      pkgs.getent
      pkgs.shadow
    ];
    text = builtins.readFile ./apply-passwords.sh;
  };

  desktopGroups = [
    "audio"
    "input"
    "adbusers"
  ];
in
{
  sops.secrets = lib.mkIf sopsHost (
    lib.genAttrs' passwordUsers (user: lib.nameValuePair "passwords/${user}" { neededForUsers = true; })
  );

  # Mutable accounts only receive hashedPasswordFile at creation.
  system.activationScripts.loginPasswords = lib.mkIf sopsHost {
    deps = [ "users" ];
    text = lib.escapeShellArgs (
      [ (lib.getExe applyPasswords) ]
      ++ lib.concatMap (user: [
        user
        (passwordFile user)
      ]) passwordUsers
    );
  };

  users = {
    mutableUsers = true;
    defaultUserShell = lib.mkIf config.programs.zsh.enable pkgs.zsh;

    groups = lib.mkMerge [
      {
        yi = {
          gid = 1000;
        };
        # One group per service principal; dynamic ids stay in the account
        # database. After the switch, chgrp -R nix-builder /var/lib/nix-builder.
        nix-builder = { };
        ai = { };
      }
      (lib.mkIf hasForgejoRunner {
        none = {
          gid = 1002;
        };
      })
      (lib.mkIf config.host.workd {
        workd = {
          gid = 1001;
        };
      })
    ];

    users = lib.mkMerge [
      (lib.mkIf sopsHost (
        lib.genAttrs passwordUsers (user: {
          hashedPasswordFile = passwordFile user;
        })
      ))
      {
        root.openssh.authorizedKeys.keys = keys.access.root.${hostName};

        yi = {
          uid = 1000;
          isNormalUser = true;
          description = "yi";
          group = "yi";
          openssh.authorizedKeys.keys = keys.access.yi.${hostName};
          extraGroups = [
            "systemd-journal"
          ]
          ++ grantedGroups
          ++ lib.optionals (config.host.desktopEnvironment != null) desktopGroups;
        };

        nix-builder = {
          isSystemUser = true;
          group = "nix-builder";
          description = "Nix remote builder";
          home = "/var/lib/nix-builder";
          createHome = true;
          shell = pkgs.bash;
        };

        # Read-only AI account.
        # ForceCommand-gated on the sshd side: a hostile ai key can only run the
        # whitelisted reads in the ai-gate script.
        ai = {
          isSystemUser = true;
          group = "ai";
          description = "Read-only AI agent";
          shell = "/bin/sh";
          openssh.authorizedKeys.keys = keys.access.ai.${hostName};
          extraGroups = [ "systemd-journal" ];
        };
      }
      (lib.mkIf config.host.workd {
        workd = {
          uid = 1001;
          isNormalUser = true;
          description = "workd";
          group = "workd";
          linger = true;
        };
      })
    ];

    extraUsers = lib.mkIf hasForgejoRunner {
      none = {
        uid = 1002;
        enable = true;
        isNormalUser = true;
        description = "none";
        group = "none";
      };
    };
  };

  programs = {
    mtr.enable = true;
    trippy.enable = true;
    zsh = {
      enable = lib.mkDefault true;
    };
  };

  environment = {
    systemPackages = lib.optional (config.services.opencode.enable or false) (
      # Keep the read-only mesh client available outside personal profiles.
      pkgs.writeShellApplication {
        name = "ai-ssh";
        runtimeInputs = [ pkgs.coreutils ];
        # The key path is threaded from the key registry (Decision 2): the
        # wrapper must never hardcode key material locations.
        text = ''
          AI_SSH_KEY="${keys.paths.aiSshKey}"
        ''
        + builtins.readFile ../scripts/ai-ssh.sh;
      }
    );

    variables = lib.mkIf config.programs.zsh.enable {
      ZSH_COMPDUMP = "$HOME/.zcomp/zcompdump-$HOST";
    };

    pathsToLink =
      lib.optionals config.programs.zsh.enable [ "/share/zsh" ]
      ++ lib.optionals (
        config.programs.fish.enable
        || lib.any (u: u.programs.fish.enable or false) (lib.attrValues (config.home-manager.users or { }))
      ) [ "/share/fish" ];

    etc."nixos".source =
      pkgs.runCommandLocal "etc-nixos" { }
        "ln -s ${lib.escapeShellArg "${config.users.users.yi.home}/the.files/nixos"} $out";
  };

}
