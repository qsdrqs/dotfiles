{ config, pkgs, pkgs-unstable, pkgs-master, lib, ... }:
let
  wpsoffice-cn-hidpi = pkgs.symlinkJoin {
    name = "wps-office-cn";
    paths = [ pkgs.wpsoffice-cn ];
    buildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      for bin in $(ls $out/bin); do
        wrapProgram $out/bin/$bin \
          --set QT_FONT_DPI 144
      done
      for desktop in $(ls $out/share/applications); do
        sed -i "s|Exec=.*/bin/\(.*\)|Exec=$out/bin/\1|" $out/share/applications/$desktop
      done
    '';
  };
  qq-hidpi = pkgs.symlinkJoin {
    name = "qq";
    paths = [ pkgs.qq ];
    buildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      sed -i "s|Exec=.*/bin/qq \(.*\)|Exec=$out/bin/qq --enable-features=UseOzonePlatform --ozone-platform=wayland --enable-wayland-ime \1|" $out/share/applications/qq.desktop
    '';
  };
in
{
  imports = [ ./grub-efi-configuration.nix ];

  # Empty paths let irlume discover the camera pair when device numbers change.
  services.irlume = {
    enable = true;
    rgbDevice = "";
    irDevice = "";
    pam.services.hyprlock = { };
  };
  systemd.services.irlumed = lib.mkIf config.services.irlume.enable {
    # Refuse enrollment when this TPM is unreachable instead of storing
    # plaintext templates.
    environment.IRLUME_TCTI = "device:/dev/tpm0";
  };

  # hyprlock authentication flow, on hosts that enable irlume:
  #
  #   empty Enter --> irlume --> u2f --> unix --> deny
  #   typed text  -------------> u2f --> unix --> deny
  #
  # Keep u2f after irlume: its PIN prompt sends even an empty answer to the
  # YubiKey, where it uses up a PIN attempt.
  security.pam.services.hyprlock.rules.auth.u2f.order = lib.mkIf config.services.irlume.enable (
    config.security.pam.services.hyprlock.rules.auth.unix.order - 1
  );

  # polkit authentication flow, used by KeePassXC quick unlock and every other
  # polkit prompt:
  #
  #   empty Enter --> irlume --> fail, and the dialog asks again
  #   typed text  -------------> u2f --> unix --> deny
  #
  # services.irlume.pam.services always passes "unseal", which makes
  # pam_irlume skip polkit, so the rule is written out here.
  security.pam.services.polkit-1.rules.auth =
    let
      unixOrder = config.security.pam.services.polkit-1.rules.auth.unix.order;
      pamExec = "${config.security.pam.package}/lib/security/pam_exec.so";
    in
    lib.mkIf config.services.irlume.enable {
      # Read the input once. pam_irlume scans only when it is empty.
      irlume-prompt = {
        order = unixOrder - 4;
        control = "[success=ignore default=die]";
        modulePath = pamExec;
        args = [
          "quiet"
          "expose_authtok"
          "${pkgs.coreutils}/bin/true"
        ];
      };
      irlume = {
        order = unixOrder - 3;
        control = "sufficient";
        modulePath = "${config.services.irlume.package}/lib/security/pam_irlume.so";
      };
      # Stop after a failed scan. The dialog does not label its prompts, so
      # another Enter would reach the YubiKey as an empty PIN.
      irlume-failed = {
        order = unixOrder - 2;
        control = "[success=ignore default=die]";
        modulePath = pamExec;
        args = [
          "quiet"
          "expose_authtok"
          "${pkgs.gnugrep}/bin/grep"
          "-q"
          "."
        ];
      };
      u2f.order = unixOrder - 1;
    };
  # The empty Enter above confirms the scan, so do not also ask for "yes".
  environment.etc."irlume/settings.conf" = lib.mkIf config.services.irlume.enable {
    text = ''
      privileged_face_consent=0
    '';
  };

  # begin howdy
  # disable howdy
  services.howdy = {
    enable = false;
    control = "sufficient"; # was told to be insecure
    settings = {
      core.no_confirmation = true;
      video.dark_threshold = 90;
      rubberstamps.enabled = false;
      rubberstamps.stamp_rules = "hotkey 5s failsafe";
    };
  };
  services.linux-enable-ir-emitter = {
    enable = false;
  };

  # Enable polkit-1 integration for howdy
  security.pam.services.polkit-1.howdy.enable = false;

  systemd.services.linux-enable-ir-emitter.preStart = lib.mkIf config.services.linux-enable-ir-emitter.enable (
    let
      video-device = "/dev/${config.services.linux-enable-ir-emitter.device}";
      wait-script = ./scripts/wait-for-ir-emitter-devices.sh;
    in
    ''
      ${wait-script} ${video-device}
    ''
  );
  # end howdy

  # begin udev rules
  services.udev.extraRules = ''
    # Unblock Bluetooth when its rfkill device is registered.
    ACTION=="add", SUBSYSTEM=="rfkill", ENV{RFKILL_TYPE}=="bluetooth", RUN+="${pkgs.util-linux}/bin/rfkill unblock bluetooth"
  '';
  # end udev rules

  boot.kernelModules = [
    # "v4l2loopback"
  ];
  boot.extraModulePackages = [ config.boot.kernelPackages.v4l2loopback ];



  nixpkgs.config.permittedInsecurePackages = [
    "ventoy-1.1.18"

    # Temporary: Zotero 10 requires the EOL Firefox ESR 140 runtime.
    # Remove when the pinned pkgs.zotero no longer depends on this package
    # (expected with Zotero 11 / Gecko 153).
    # https://github.com/NixOS/nixpkgs/pull/572466
    "firefox-esr-140-bin-unwrapped-140.17.0esr"
  ];

  environment.systemPackages = with pkgs; [
    telegram-desktop
    pdfpc
    slack
    snapper-gui
    zoom-us
    scrcpy
    wpsoffice-cn-hidpi
    kdePackages.kate
    neovide
    wineWow64Packages.unstableFull

    virt-manager
    hotspot
    # neovide
    termshark

    pandoc
    zotero
    xournalpp
    apktool
    # realvnc-vnc-viewer
    kdePackages.krdc
    drawio
    vlc

    # NUR
    qq-hidpi
    wemeet
    wechat
    # flameshot
    (flameshot.override {
      enableWlrSupport = true;
    })

    samba
    freerdp
    # (freerdp.override {
    #   openh264 = null;
    # })

    # secure boot and UEFI tools
    sbsigntool
    efibootmgr
    sbctl
    element-desktop

    kdePackages.kclock

    intel-gpu-tools
    ventoy
    protonup-qt
    xrizer
    wayvr
  ];

  services.flatpak.enable = true;
  # services.teamviewer.enable = true;

  programs.obs-studio = {
    enable = true;
    plugins = with pkgs.obs-studio-plugins; [
      wlrobs
      obs-backgroundremoval
      obs-pipewire-audio-capture
      obs-vaapi # optional AMD hardware acceleration
      obs-gstreamer
      obs-vkcapture
    ];
  };

  programs.wireshark = {
    enable = true;
    package = pkgs.wireshark;
  };

  programs.steam = {
    enable = true;
    extraCompatPackages = with pkgs; [
      proton-ge-bin
    ];
    gamescopeSession.enable = true;
  };
  programs.gamescope.enable = true;

  services.wivrn = {
    enable = true;
    openFirewall = true;
    autoStart = true;
  };

  programs.java.enable = true;

  services.dbus.packages = [ pkgs.kdePackages.kclock ];

  users.users.qsdrqs.extraGroups = [
    "wireshark"
    "libvirtd"
    "docker"
    "input"
  ];

  services.printing = {
    enable = true;
    drivers = with pkgs; [
      gutenprint
      hplip
    ];
  };

  # snapshots
  services.snapper.configs = {
    home = {
      SUBVOLUME = "/home";
      ALLOW_USERS = [ "qsdrqs" ];
      TIMELINE_CREATE = true;
      TIMELINE_CLEANUP = true;
      TIMELINE_LIMIT_HOURLY = 10;
      TIMELINE_LIMIT_DAILY = 10;
      TIMELINE_LIMIT_WEEKLY = 0;
      TIMELINE_LIMIT_MONTHLY = 0;
      TIMELINE_LIMIT_YEARLY = 0;
    };
    boot = {
      SUBVOLUME = "/boot";
      ALLOW_USERS = [ "root" ];
      TIMELINE_CREATE = true;
      TIMELINE_CLEANUP = true;
      TIMELINE_LIMIT_HOURLY = 10;
      TIMELINE_LIMIT_DAILY = 10;
      TIMELINE_LIMIT_WEEKLY = 0;
      TIMELINE_LIMIT_MONTHLY = 0;
      TIMELINE_LIMIT_YEARLY = 0;
    };
  };
  services.btrfs.autoScrub.enable = true;

  services.desktopManager.plasma6.enable = true;

}
