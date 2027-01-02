{ self, lib }:
let
  noctaliaSettings =
    self.nixosConfigurations.yixiaoqing.config.home-manager.users.yi.programs.noctalia.settings;
  desktopWith =
    {
      env ? "umbriel",
      shell ? "noctalia",
      rate ? 0.5,
    }:
    self.nixosConfigurations.yixiaoqing.extendModules {
      modules = [
        {
          host.desktopEnvironment = lib.mkForce env;
          host.desktopShell = lib.mkForce shell;
          desktop.animationRate = lib.mkForce rate;
        }
      ];
    };
  umbrielDms =
    (desktopWith {
      env = "umbriel";
      shell = "dms";
    }).config;
in
{
  testNoctaliaDmsParity = {
    expr = {
      inherit (noctaliaSettings.bar.main)
        thickness
        margin_edge
        margin_ends
        margin_opposite_edge
        padding
        scale
        capsule_padding
        capsule_radius
        ;
      barTextPx = builtins.floor (
        14.0 * noctaliaSettings.bar.main.scale * noctaliaSettings.bar.main.font_scale + 0.5
      );
      ccMembers = (lib.head noctaliaSettings.bar.main.capsule_group).members;
      taskbarPlacement = noctaliaSettings.widget.taskbar.workspace_label_placement;
      taskbarInnerCapsule = noctaliaSettings.widget.taskbar.workspace_group_capsule;
      batteryMode = noctaliaSettings.widget.battery.display_mode;
      activeWindowMax = noctaliaSettings.widget.active_window.max_length;
      cornerScaleRounded = builtins.floor (noctaliaSettings.shell.corner_radius_scale * 300.0 + 0.5);
      idleFade = noctaliaSettings.idle.pre_action_fade_seconds;
      lockBeforeSuspend = noctaliaSettings.lockscreen.lock_before_suspend;
      sessionActions = map (a: a.action) noctaliaSettings.shell.session.actions;
      ddcutil = noctaliaSettings.brightness.enable_ddcutil;
      calendar = noctaliaSettings.calendar.enabled;
      gpuPoll = noctaliaSettings.system.monitor.gpu_poll_seconds;
      umbrielAudio = noctaliaSettings.shell.umbriel_audio_provider_enabled;
    };
    expected = {
      thickness = 22;
      margin_edge = 4;
      margin_ends = 4;
      margin_opposite_edge = 0;
      padding = 0;
      scale = 0.75;
      capsule_padding = 8.0;
      capsule_radius = 8.0;
      barTextPx = 11;
      ccMembers = [
        "network"
        "bluetooth"
        "input_volume"
        "brightness"
        "privacy"
      ];
      taskbarPlacement = "inside";
      taskbarInnerCapsule = false;
      batteryMode = "graphic";
      activeWindowMax = 248;
      cornerScaleRounded = 200;
      idleFade = 0.0;
      lockBeforeSuspend = true;
      sessionActions = [
        "reboot"
        "logout"
        "shutdown"
        "lock"
        "lock_and_suspend"
        "command"
        "command"
      ];
      ddcutil = true;
      calendar = true;
      gpuPoll = 5.0;
      umbrielAudio = true;
    };
  };
  testDesktopWiring =
    let
      hasFocusPatch =
        hm:
        lib.any (p: lib.hasSuffix "umbriel-focus-delay.patch" (toString p)) (
          hm.programs.umbriel.package.patches or [ ]
        );
      yitaishiCfg = self.nixosConfigurations.yitaishi.config;
      yitaishiHm = yitaishiCfg.home-manager.users.yi;
      yixiaoqingCfg = self.nixosConfigurations.yixiaoqing.config;
      yixiaoqingHm = yixiaoqingCfg.home-manager.users.yi;
      yixiaoqingDmsHm = umbrielDms.home-manager.users.yi;
      dmsS = yixiaoqingDmsHm.programs.dank-material-shell.settings;
      n = yixiaoqingHm.programs.noctalia.settings;
      center = n.bar.main.center;
    in
    {
      expr = {
        yitaishi = {
          hasFocusPatch = hasFocusPatch yitaishiHm;
          dmsEnabled = yitaishiHm.programs.dank-material-shell.enable;
          polkitGnomeDisabled = !yitaishiCfg.systemd.user.services.polkit-gnome-agent.enable;
          dfilesMime =
            yitaishiCfg.xdg.mime.defaultApplications."inode/directory" == "dev.duxlabs.files.desktop";
          dfilesPortal = yitaishiCfg.xdg.portal.config.common."org.freedesktop.impl.portal.FileChooser";
          umbrielPortal = yitaishiCfg.xdg.portal.config.umbriel;
          barScreenPreferences =
            (lib.head yitaishiHm.programs.dank-material-shell.settings.barConfigs).screenPreferences;
          xwaylandPrimaryOutput = yitaishiHm.programs.umbriel.settings.general.xwayland_primary_output or "";
          dmsLockScreenPrefs =
            yitaishiHm.programs.dank-material-shell.settings.screenPreferences.lockScreen or [ ];
        };
        yixiaoqing = {
          hasFocusPatch = hasFocusPatch yixiaoqingHm;
          unifiedMediaLyrics =
            lib.elem "media" center
            && !(lib.elem "lyrics" center)
            && n.widget.media.type == "tranzem/media-lyrics:now-playing"
            && n.widget.media.show_lyric_line
            && lib.elem "tranzem/media-lyrics" n.plugins.enabled
            && !(lib.elem "noctalia/lyrics" n.plugins.enabled);
          mediaInRange = n.widget.media.max_length >= 40 && n.widget.media.max_length <= 800;
          lucioleTemplate = lib.elem "luciole" n.theme.templates.builtin_ids;
          lucioleMime =
            yixiaoqingCfg.xdg.mime.defaultApplications."inode/directory" == "dev.noctalia.luciole.desktop";
          luciolePortal =
            yixiaoqingCfg.xdg.portal.config.common."org.freedesktop.impl.portal.FileChooser" == "luciole;gtk";
          powerSyncBothShells =
            yixiaoqingHm.systemd.user.services ? yixiaoqing-power-sync
            && yixiaoqingDmsHm.systemd.user.services ? yixiaoqing-power-sync
            && yixiaoqingHm.systemd.user.paths ? yixiaoqing-power-sync
            && yixiaoqingDmsHm.systemd.user.paths ? yixiaoqing-power-sync
            && yixiaoqingHm.systemd.user.services ? yixiaoqing-bt-rfkill
            && yixiaoqingDmsHm.systemd.user.services ? yixiaoqing-bt-rfkill;
          batteryIdleParity =
            n.idle.behavior.screen-off.timeout == dmsS.batteryMonitorTimeout
            && n.idle.behavior.screen-off.locked_timeout == dmsS.batteryPostLockMonitorTimeout
            && n.idle.behavior.lock.timeout == dmsS.batteryLockTimeout
            && n.idle.behavior.lock-and-suspend.timeout == dmsS.batterySuspendTimeout;
        };
      };
      expected = {
        yitaishi = {
          hasFocusPatch = true;
          dmsEnabled = true;
          polkitGnomeDisabled = true;
          dfilesMime = true;
          dfilesPortal = "dfiles";
          umbrielPortal = {
            default = "umbriel;gtk";
            "org.freedesktop.impl.portal.FileChooser" = "dfiles";
          };
          barScreenPreferences = [ "DP-1" ];
          xwaylandPrimaryOutput = "DP-1";
          dmsLockScreenPrefs = [ "DP-1" ];
        };
        yixiaoqing = {
          hasFocusPatch = true;
          unifiedMediaLyrics = true;
          mediaInRange = true;
          lucioleTemplate = true;
          lucioleMime = true;
          luciolePortal = true;
          powerSyncBothShells = true;
          batteryIdleParity = true;
        };
      };
    };
  testAnimationRateLaws =
    let
      rates = [
        0.0
        0.05
        1.0
        10.0
      ];
      un = map (r: (desktopWith { rate = r; }).config.home-manager.users.yi) rates;
      ud0 =
        (desktopWith {
          env = "umbriel";
          shell = "dms";
          rate = 0.0;
        }).config.home-manager.users.yi;
      udHalf = umbrielDms.home-manager.users.yi;
      un0 = lib.head un;
      # The unmodified host already is umbriel + noctalia at rate 0.5.
      unHalf = self.nixosConfigurations.yixiaoqing.config.home-manager.users.yi;
    in
    {
      expr = {
        noctaliaSpeedBounded = lib.all (
          hm:
          let
            s = hm.programs.noctalia.settings.shell.animation.speed;
          in
          s >= 0.1 && s <= 4.0
        ) ([ unHalf ] ++ un);
        zeroDisablesAll =
          !un0.programs.umbriel.settings.animation.enabled
          && un0.programs.umbriel.settings.animation.duration_ms == 0
          && !un0.programs.noctalia.settings.shell.animation.enabled
          && un0.programs.noctalia.settings.shell.animation.speed == 1.0
          && un0.programs.luciole.settings.browser.reduce_animations
          && un0.desktop.animation.slowdown == 1.0
          && ud0.programs.dank-material-shell.settings.animationDuration == 0;
        sharedBaseDuration =
          udHalf.programs.dank-material-shell.settings.animationDuration
          == unHalf.programs.umbriel.settings.animation.duration_ms;
      };
      expected = {
        noctaliaSpeedBounded = true;
        zeroDisablesAll = true;
        sharedBaseDuration = true;
      };
    };
  testKeptDesktopMatrix =
    let
      gnome =
        (desktopWith {
          env = "gnome";
          shell = "none";
        }).config;
    in
    {
      expr = {
        gnomeEvaluates =
          builtins.length gnome.environment.systemPackages > 0
          && gnome.home-manager.users.yi.dconf.settings."org/gnome/desktop/interface".enable-animations;
        umbrielSharesOsPackage =
          umbrielDms.home-manager.users.yi.programs.umbriel.package == umbrielDms.programs.umbriel.package;
        umbrielDmsPortal = umbrielDms.xdg.portal.config.umbriel;
        umbrielDmsHelpFallback =
          umbrielDms.home-manager.users.yi.programs.umbriel.settings.keybinds."Mod+Shift+Slash".action;
      };
      expected = {
        gnomeEvaluates = true;
        umbrielSharesOsPackage = true;
        umbrielDmsPortal = {
          default = "umbriel;gtk";
          "org.freedesktop.impl.portal.FileChooser" = "dfiles";
        };
        umbrielDmsHelpFallback = "cheatsheet-toggle";
      };
    };

  testInactiveCompositorExcluded =
    let
      forbidden = [
        "gnome-shell"
        "loupe"
        "niri"
        "xwayland-satellite"
      ];
      pkgNames = pkgsList: map lib.getName pkgsList;
      leaksFor =
        host:
        let
          cfg = self.nixosConfigurations.${host}.config;
          names = pkgNames cfg.environment.systemPackages ++ pkgNames cfg.home-manager.users.yi.home.packages;
        in
        lib.filter (p: lib.elem p names) forbidden;
    in
    {
      expr = {
        yitaishi = leaksFor "yitaishi";
        yixiaoqing = leaksFor "yixiaoqing";
      };
      expected = {
        yitaishi = [ ];
        yixiaoqing = [ ];
      };
    };
}
