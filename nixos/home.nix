{
  config,
  pkgs,
  inputs,
  lib,
  opencodeBundle,
  ...
}:
let
  opencodeProfile = "${homeDir}/.local/state/nix/profiles/opencode";
  opencodeLink = path: config.lib.file.mkOutOfStoreSymlink "${opencodeProfile}/${path}";
  opencodeActivate = pkgs.writeShellApplication {
    name = "opencode-profile";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    runtimeEnv = {
      OPENCODE_PROFILE = opencodeProfile;
      OPENCODE_BUNDLE = "${opencodeBundle}";
    };
    text = builtins.readFile ./scripts/opencode-profile.sh;
  };
  packages = builtins.mapAttrs (name: value: pkgs.callPackage value { }) (import ./packages.nix);
  echoerr = pkgs.writeShellScriptBin "echoerr" ''
    echo "$@" 1>&2
  '';
  vpn_connect = pkgs.writeShellScriptBin "vpn_connect" ''
    sudo sh ${./scripts/vpn_connect.sh}
  '';
  vpn_connect_gui = pkgs.writeShellScriptBin "vpn_connect_gui" ''
    sh ${./scripts/vpn_connect_gui.sh}
  '';
  load_gpg_key = pkgs.writeShellScriptBin "load_gpg_key" ''
    sh ${./scripts/load_gpg_key.sh}
  '';
  importGpgPublicKey = pkgs.writeShellScript "import-gpg-public-key" ''
    set -eu

    "${pkgs.gnupg}/bin/gpg" --batch --no-tty --import-options keep-ownertrust --import "${./gpg-pubkey.asc}"
    # Ownertrust value 6 marks the primary key as ultimately trusted.
    "${pkgs.coreutils}/bin/printf" '%s:6:\n' '3A6A21D81C481690AE281812E2D709340CE26E78' \
      | "${pkgs.gnupg}/bin/gpg" --batch --no-tty --import-ownertrust
  '';
  homeDir = config.home.homeDirectory;
in
{
  imports = [
    ./dotfiles.nix
  ];
  _module.args.opencodeBundle =
    lib.mkDefault
      inputs.opencode.packages.${pkgs.stdenv.hostPlatform.system}.bundle;
  # Home Manager needs a bit of information about you and the
  # paths it should manage.
  home.username = lib.mkDefault "qsdrqs";
  home.homeDirectory = lib.mkDefault "/home/qsdrqs";
  home.packages = with pkgs; [
    htop
    iotop
    lazygit
    echoerr
    vpn_connect
    vpn_connect_gui
    load_gpg_key
  ];

  # add some bin to ~/.local/bin
  home.file."editor-wrapped" = {
    source = "${packages.editor-wrapped}/bin/editor-wrapped";
    target = ".local/bin/editor-wrapped";
  };
  home.file.".local/bin/opencode".source = opencodeLink "bin/opencode";
  home.file.".local/bin/opencode2".source = opencodeLink "bin/opencode2";
  home.file.".config/opencode/nix-plugins".source = opencodeLink "plugins";
  home.file.".local/libexec/opencode-profile".source = lib.getExe opencodeActivate;

  # This value determines the Home Manager release that your
  # configuration is compatible with. This helps avoid breakage
  # when a new Home Manager release introduces backwards
  # incompatible changes.
  #
  # You can update Home Manager without changing this value. See
  # the Home Manager release notes for a list of state version
  # changes in each release.
  home.stateVersion = "25.11";
  home.enableNixpkgsReleaseCheck = false;

  # enable direnv
  programs.direnv.enable = true;
  programs.direnv.nix-direnv.enable = true;
  programs.direnv.enableZshIntegration = false; # self enable

  programs.zsh = {
    enable = true;
    dotDir = "${config.xdg.configHome}/zsh";
    initContent = lib.mkBefore ''
      if [ -e $HOME/.zshrc ]; then
        ZSH_CUSTOM="$HOME/.zsh"
        # source grc
        source ${pkgs.grc}/etc/grc.zsh

        source $HOME/.zshrc
      fi
    '';
    history = {
      size = 500000;
      save = 500000;
      expireDuplicatesFirst = true;
      saveNoDups = true;
      path = "${config.home.homeDirectory}/.zsh_history";
    };
    completionInit = ""; # define in my own zshrc
  };
  programs.ssh = {
    enable = true;
    includes = [ "ssh-config" ];
    enableDefaultConfig = false;
  };
  programs.gpg = {
    enable = true;
    scdaemonSettings = {
      # scdaemon's internal CCID driver conflicts with pcscd (pulled in by
      # yubikey-manager); force PC/SC access so gpg can talk to the YubiKey.
      disable-ccid = true;
    };
  };
  systemd.user.services.import-gpg-public-key = {
    Unit = {
      Description = "Import personal GPG public key";
      Requires = [ "gpg-agent.socket" ];
      After = [ "gpg-agent.socket" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = importGpgPublicKey;
      Environment = "GNUPGHOME=${config.programs.gpg.homedir}";
      RemainAfterExit = true;
    };
    Install.WantedBy = [ "default.target" ];
  };
  home.file."extra_config" = {
    source = ./private/ssh-config;
    target = ".ssh/ssh-config";
  };

  # enable fzf
  programs.fzf = {
    enable = true;
    enableZshIntegration = true;
  };

  # Let Home Manager install and manage itself.
  programs.home-manager.enable = true;

  programs.git = {
    enable = true;
    settings = {
      user.email = "qsdrqs@gmail.com";
      user.name = "qsdrqs";
      core = {
        editor = "$EDITOR";
        pager = "cat";
      };
      credential = {
        helper = "store";
        "https://github.com".helper = [
          ""
          "!${pkgs.gh}/bin/gh auth git-credential"
        ];
      };
      pull = {
        rebase = true;
      };
    };
    signing.key = "E2D709340CE26E78";
    signing.signByDefault = true;
  };

  # provide org.freedesktop.secrets

  # services.ssh-agent.enable = true;

  home.sessionVariables = {
    CREDENTIALS_FILE = "${config.home.homeDirectory}/.git-credentials";
    # Store agy (Antigravity CLI) OAuth tokens in its file store instead of the Secret Service keyring.
    AGY_CLI_FORCE_FILE_TOKEN_STORAGE = "true";
    NIX_CONFIG = ''
      $(
        github_token=$(${pkgs.coreutils}/bin/cat ${config.home.homeDirectory}/.git-credentials 2>/dev/null | ${pkgs.gnugrep}/bin/grep github.com | ${pkgs.gawk}/bin/awk -F'[:@]' '{print $3}')
        if [ -n "$github_token" ]; then
          echo "access-tokens = github.com=$github_token";
        fi
      )'';
    _ZO_FZF_OPTS = ''
      --no-sort
      --bind=ctrl-z:ignore,btab:up,tab:down
      --cycle
      --keep-right
      --border=sharp
      --height=45%
      --info=inline
      --layout=reverse
      --tabstop=1
      --exit-0
      --select-1
    '';
  };

  # Windows Fonts
  home.activation = {
    windowsFonts = ''
      mkdir -p ~/.local/share/fonts
      if [ ! -L ~/.local/share/fonts/Windows ] && [ ! -e ~/.local/share/fonts/Windows ]; then
        if [ -d /mnt/c/Windows/Fonts ]; then
          ln -s /mnt/c/Windows/Fonts/ ~/.local/share/fonts/Windows
        elif [ -d /mnt/Windows/Fonts ]; then
          # Dual-boot hosts get a copy: a link would keep the Windows volume
          # busy for as long as any program has a font open.
          cp -r --no-preserve=mode /mnt/Windows/Fonts ~/.local/share/fonts/Windows
        fi
      fi
    '';
    configs =
      let
        linkConfigs = [
          "lazygit"
          "aichat"
        ];
        touchConfigs = [ ];
      in
      ''
        mkdir -p ~/.config
        ${lib.concatMapStringsSep "\n" (cfg: ''
          if [ ! -e ${homeDir}/.config/${cfg} ]; then
            ln -s ${homeDir}/dotfiles/${cfg} ${homeDir}/.config
          fi
        '') linkConfigs}
        ${lib.concatMapStringsSep "\n" (cfg: ''
          if [ ! -e ${homeDir}/.config/${cfg} ]; then
            touch ${homeDir}/.config/${cfg}
          fi
        '') touchConfigs}
      '';
    opencode-profile = lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ] ''
      # Reapplying the same generation at boot preserves an independent switch.
      if [[ ! -e "${opencodeProfile}" || "''${oldGenPath:-}" != "$newGenPath" ]]; then
        run ${lib.getExe opencodeActivate}
      fi
    '';
    opencode-config =
      let
        files = [
          "opencode.jsonc"
          ".mcp.json"
          "oh-my-openagent.json"
          "oh-my-opencode-slim.json"
          "AGENTS.md"
          "cli.json"
          "commands"
          "plugins"
        ];
        localSkillsDir = "${homeDir}/dotfiles/opencode/skills";
        systemSkills = [
          "imagegen"
          "openai-docs"
          "skill-creator"
          "skill-installer"
        ];
      in
      lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run mkdir -p ~/.config/opencode
        ${lib.concatMapStringsSep "\n" (cfg: ''
          if [ ! -e ${homeDir}/.config/opencode/${cfg} ]; then
            run ln -s ${homeDir}/dotfiles/opencode/${cfg} ${homeDir}/.config/opencode
          fi
        '') files}
        if [ ! -e "${homeDir}/.config/opencode/opencode-quota" ]; then
          run ln -s "${homeDir}/dotfiles/opencode/opencode-quota" "${homeDir}/.config/opencode/opencode-quota"
        fi

        if [ -L "${homeDir}/.config/opencode/agents" ]; then
          run rm "${homeDir}/.config/opencode/agents"
        fi
        if [ ! -e "${homeDir}/.config/opencode/agents" ]; then
          run ln -s "${homeDir}/dotfiles/opencode/agents" "${homeDir}/.config/opencode/agents"
        fi

        if [ -L "${homeDir}/.config/opencode/skills" ] || [ -L "${homeDir}/.config/opencode/skills/.system" ]; then
          echo "OpenCode skills: migrate legacy directory links before activation" >&2
          exit 1
        fi
        run mkdir -p "${homeDir}/.config/opencode/skills" "${homeDir}/.codex"

        linkSkill() {
          local source="$1"
          local target="$2"
          if [ -L "$target" ]; then
            if [ "$(readlink "$target")" != "$source" ]; then
              echo "OpenCode skills: unexpected link at $target" >&2
              return 1
            fi
          elif [ -e "$target" ]; then
            echo "OpenCode skills: unmanaged entry at $target" >&2
            return 1
          else
            run ln -s "$source" "$target"
          fi
        }

        for skillDir in "${localSkillsDir}"/* "${localSkillsDir}"/.[!.]* "${localSkillsDir}"/..?*; do
          if [ -d "$skillDir" ] || [ -L "$skillDir" ]; then
            skillName="$(basename "$skillDir")"
            case "$skillName" in
              .system|${lib.concatStringsSep "|" systemSkills}) continue ;;
            esac
            linkSkill "$skillDir" "${homeDir}/.config/opencode/skills/$skillName"
          fi
        done
        ${lib.concatMapStringsSep "\n" (name: ''
          linkSkill ".system/${name}" "${homeDir}/.config/opencode/skills/${name}"
        '') systemSkills}
        linkSkill "${homeDir}/.config/opencode/skills" "${homeDir}/.codex/skills"
      '';
    agent-browser-config = ''
      mkdir -p ~/.agent-browser
      if [ ! -e ${homeDir}/.agent-browser/config.json ]; then
        ln -s ${homeDir}/dotfiles/.agent-browser/config.json ${homeDir}/.agent-browser/config.json
      fi
    '';
  };
}
