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
      url = "https://registry.npmjs.org/@anthonyhaussman/opencode-agy-auth/-/opencode-agy-auth-1.6.4.tgz";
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
    in
    {
      inherit (upstream) devShells;

      packages = builtins.mapAttrs (
        system: hash:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          webUi = webUiFor system;
          pluginPackages = import ./plugins.nix { inherit pkgs sources patchesFor; };
          cli = upstream.packages.${system}.opencode;
          nodeModules = cli.node_modules.override { inherit hash; };
          opencode = (cli.override { node_modules = nodeModules; }).overrideAttrs (old: {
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
        }
      ) nodeModulesHashes;
    };
}
