{
  pkgs,
  sources,
  patchesFor,
}:

let
  inherit (pkgs) lib;
  # OpenCode provides @opencode/plugin at runtime.
  npmDependencies =
    src:
    removeAttrs ((lib.importJSON "${src}/package.json").dependencies or { }) [ "@opencode/plugin" ];
  npmPlugin =
    pname: src:
    let
      manifest = lib.importJSON "${src}/package.json";
      deps = pkgs.importNpmLock.buildNodeModules {
        inherit (pkgs) nodejs;
        package = {
          name = pname;
          dependencies = npmDependencies src;
        };
        packageLock = lib.importJSON (./locks + "/${pname}.json");
        derivationArgs.npmFlags = [ "--ignore-scripts" ];
      };
    in
    pkgs.stdenvNoCC.mkDerivation {
      inherit pname src;
      inherit (manifest) version;
      patches = patchesFor (lib.removePrefix "opencode-" pname);
      dontBuild = true;
      installPhase = ''
        runHook preInstall
        cp -R . "$out"
        ln -s ${deps}/node_modules "$out/node_modules"
        runHook postInstall
      '';
    };
in
builtins.mapAttrs npmPlugin (lib.filterAttrs (_: src: npmDependencies src != { }) sources)
// {
  opencode-claude-auth =
    # installPhase does not ship node_modules, so a new runtime dependency would
    # build fine and only fail when OpenCode loads the plugin.
    assert npmDependencies sources.opencode-claude-auth == { };
    pkgs.stdenvNoCC.mkDerivation (final: {
      pname = "opencode-claude-auth";
      src = sources.opencode-claude-auth;
      version = (lib.importJSON "${final.src}/package.json").version;
      patches = patchesFor "claude-auth";
      nativeBuildInputs = [
        pkgs.nodejs
        pkgs.pnpm_10
        pkgs.pnpmConfigHook
      ];
      pnpmDeps = pkgs.fetchPnpmDeps {
        pname = "${final.pname}-${final.version}";
        inherit (final) src;
        pnpm = pkgs.pnpm_10;
        fetcherVersion = 5;
        hash = "sha256-hd1fLLYJNFEp+pwSqnVjC9vlTMoXQrT/c2M1nH98vCw=";
      };
      buildPhase = ''
        runHook preBuild
        pnpm run build
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        mkdir "$out"
        cp -R package.json index.js opencode-claude-auth.js dist LICENSE "$out/"
        runHook postInstall
      '';
    });
}
