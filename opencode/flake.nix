{
  description = "OpenCode CLI and plugins";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    upstream = {
      url = "github:anomalyco/opencode/v2.6.7";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Supplies the web UI modules that web.nix does not compile.
    web-release = {
      url = "https://registry.npmjs.org/@opencode/cli-linux-x64/-/cli-linux-x64-2.6.7.tgz";
      flake = false;
    };

    opencode-claude-auth = {
      url = "github:griffinmartin/opencode-claude-auth/v3.0.1";
      flake = false;
    };
    opencode-quota = {
      url = "https://registry.npmjs.org/@slkiser/opencode-quota/-/opencode-quota-6.7.1.tgz";
      flake = false;
    };
    opencode-agy-auth = {
      url = "https://registry.npmjs.org/@anthonyhaussman/opencode-agy-auth/-/opencode-agy-auth-1.6.5.tgz";
      flake = false;
    };
    opencode-vim = {
      url = "https://registry.npmjs.org/opencode-vim/-/opencode-vim-0.0.30.tgz";
      flake = false;
    };
    opencode-scoped-notifications = {
      url = "github:joelmoss/opencode-plugins?dir=scoped-notifications";
      flake = false;
    };
  };

  outputs =
    {
      nixpkgs,
      upstream,
      web-release,
      ...
    }@inputs:
    let
      inherit (nixpkgs) lib;
      sources = removeAttrs inputs [
        "self"
        "nixpkgs"
        "upstream"
        "web-release"
      ];
      # Use the CLI release version without the build revision.
      version = (lib.importJSON "${upstream}/packages/cli/package.json").version;
      webVersion = (lib.importJSON "${web-release}/package.json").version;
      patchesFor =
        name:
        let
          dir = ./patches + "/${name}";
        in
        lib.optionals (builtins.pathExists dir) (
          builtins.filter (lib.hasSuffix ".patch") (lib.filesystem.listFilesRecursive dir)
        );

      # Both Linux builds differ from the hashes in upstream nix/hashes.json.
      nodeModulesHashes = {
        x86_64-linux = "sha256-sEpEq1jjM71fbwWG5+zAj7if8V97k7hrPAZiTOAGBcA=";
        aarch64-linux = "sha256-g2bsH3xaUUNgqKTRsEZBaoGyFwaI4y/VxrCE25p6YQU=";
      };

      webUiFor =
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        assert lib.assertMsg (
          webVersion == version
        ) "web-release is ${webVersion}, but upstream is ${version}";
        import ./web.nix {
          inherit pkgs upstream version;
          patches = patchesFor "web";
          releaseAssets =
            pkgs.runCommand "opencode-web-release-${version}" { nativeBuildInputs = [ pkgs.nodejs ]; }
              ''
                node ${./extract-web-ui.mjs} ${web-release}/bin/opencode "$out"
              '';
        };

      # Packages for `system`, with the web UI and the CLI built on `buildSystem`, which is
      # much faster than emulating `system`. Plugins and runtime dependencies stay native.
      packagesFor =
        buildSystem: system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          buildPkgs = import nixpkgs {
            localSystem = buildSystem;
            crossSystem = system;
            overlays = [ upstream.overlays.default ];
          };
          webUi = webUiFor buildSystem;
          pluginPackages = import ./plugins.nix { inherit pkgs sources patchesFor; };
          cli = buildPkgs.opencode.override {
            inherit (pkgs) ripgrep stdenv wayland;
            inherit (nixpkgs.legacyPackages.${buildSystem}) models-dev;
          };
          nodeModules = cli.node_modules.override { hash = nodeModulesHashes.${system}; };
          patchedCli = (cli.override { node_modules = nodeModules; }).overrideAttrs (old: {
            inherit version;
            __intentionallyOverridingVersion = true;
            patches = (old.patches or [ ]) ++ patchesFor "opencode";
            env = old.env // {
              OPENCODE_WEB_DIR = webUi;
            };
            buildPhase =
              assert lib.assertMsg (lib.hasInfix " --skip-web-ui" old.buildPhase)
                "upstream no longer passes --skip-web-ui; check whether web.nix is still needed";
              lib.replaceStrings [ " --skip-web-ui" ] [ "" ] old.buildPhase;
          });
          crossCli = patchedCli.overrideAttrs (old: {
            env = old.env // {
              OPENCODE_TARGET = with pkgs.stdenv.hostPlatform.node; "${platform}-${arch}";
            };
            # Bun embeds the CLI in this executable, which it would otherwise download.
            postPatch = old.postPatch + ''
              substituteInPlace packages/cli/script/build.ts \
                --replace-fail 'await compileExecutable(item)' '"${lib.getExe pkgs.bun}"'
            '';
            # Upstream generates the completions by running the CLI, which a cross build cannot do.
            postInstall = ''
              cp -R ${(packagesFor buildSystem buildSystem).opencode}/share "$out/share"
            '';
          });
          opencode = if buildSystem == system then patchedCli else crossCli;
          # OpenCode's directory watcher rejects symlinks at the plugin root.
          plugins = pkgs.runCommand "opencode-plugins" { } ''
            mkdir "$out"
            ${lib.concatMapAttrsStringSep "\n" (name: plugin: ''cp -R ${plugin} "$out/${name}"'') (
              sources // pluginPackages
            )}
          '';
        in
        pluginPackages
        // {
          inherit opencode plugins webUi;
          default = opencode;
          bundle = pkgs.linkFarm "opencode-bundle-${opencode.version}" {
            bin = "${opencode}/bin";
            inherit plugins;
          };
        };
    in
    {
      inherit (upstream) devShells;

      packages = builtins.mapAttrs (system: _: packagesFor system system) nodeModulesHashes;

      # legacyPackages.<build system>.<system> holds the same packages, built on another system.
      legacyPackages = builtins.mapAttrs (
        buildSystem: _: builtins.mapAttrs (system: _: packagesFor buildSystem system) nodeModulesHashes
      ) nodeModulesHashes;
    };
}
