# Builds the web UI (packages/desktop/apps/web) from source, without the promotional tips.
{
  pkgs,
  upstream,
  version,
  # Release assets that supply the terminal, diagram, and spell-check modules.
  releaseAssets,
  patches,
}:

let
  inherit (pkgs) lib rustPlatform;
  src = "${upstream}/packages/desktop";

  locked =
    name:
    lib.findFirst (
      package: package.name == name
    ) (throw "${name} is not in the web UI's Cargo.lock") (lib.importTOML "${src}/Cargo.lock").package;

  # Same arguments as importCargoLock, which fetches this revision too.
  rune = fetchGit {
    url = "https://github.com/anomalyco/rune";
    rev = lib.last (lib.splitString "#" (locked "rune-kit-core").source);
    allRefs = true;
    submodules = true;
  };

  # Splits the main module into the chunks that the page loads on demand.
  runeCli = rustPlatform.buildRustPackage {
    pname = "rune-cli";
    inherit ((lib.importTOML "${rune}/crates/rune-cli/Cargo.toml").package) version;
    src = rune;
    cargoLock = {
      lockFile = "${rune}/Cargo.lock";
      allowBuiltinFetchGit = true;
    };
    cargoBuildFlags = [
      "-p"
      "rune-cli"
    ];
    doCheck = false;
    meta.mainProgram = "rune";
  };

  # The CLI version must equal the locked library version.
  wasmBindgen =
    pkgs."wasm-bindgen-cli_${lib.replaceStrings [ "." ] [ "_" ] (locked "wasm-bindgen").version}";

  isTip = ''test("^(rune\\.)?tips\\.")'';
in
pkgs.stdenv.mkDerivation {
  pname = "opencode-web-ui";
  inherit version src patches;
  patchFlags = [ "-p3" ];

  cargoDeps = rustPlatform.importCargoLock {
    lockFile = "${src}/Cargo.lock";
    allowBuiltinFetchGit = true;
  };

  nativeBuildInputs = [
    pkgs.binaryen
    pkgs.cargo
    pkgs.jq
    pkgs.lld
    pkgs.nodejs
    pkgs.powershell
    pkgs.rustc
    pkgs.writableTmpDirAsHomeHook
    rustPlatform.cargoSetupHook
    wasmBindgen
  ];

  env = {
    CARGO_INCREMENTAL = "0";
    CARGO_NET_OFFLINE = "true";
    OPENCODE_RUNE_BUILD_CHANNEL = "stable";
    OPENCODE_RUNE_VERSION = version;
    RUNE_CLI = lib.getExe runeCli;
    MERMAID_WASM = "${releaseAssets}/mermaid.wasm";
    SPELL_WASM = "${releaseAssets}/spell.wasm";
    TERMINAL_WASM = "${releaseAssets}/terminal.wasm";
  };

  postPatch = ''
    # Cargo links build scripts through this wrapper.
    patchShebangs apps/desktop/scripts/link-order-linux.sh

    rm -r features/tips
    mv apps/desktop/src/workspace/lifecycle/{tips,web_splits}

    # Keep the removed descriptions, in every language, for the check after the build.
    for locale in crates/opencode-i18n/locales/*/*.json; do
      jq -r 'to_entries[] | select(.key | ${isTip} and endswith(".description")).value' "$locale" >> "$NIX_BUILD_TOP/tips.txt"
      jq 'with_entries(select(.key | ${isTip} | not))' "$locale" > locale.tmp
      mv locale.tmp "$locale"
    done

    # Vendored crates are flattened, so the script cannot find the Rune repository next to them.
    # It also edits its copy of the loader, which must therefore be writable.
    install -m644 ${rune}/scripts/web-chunk-loader.mjs "$NIX_BUILD_TOP/web-chunk-loader.mjs"
    substituteInPlace scripts/web.ps1 \
      --replace-fail "Join-Path \$runeRoot 'scripts/web-chunk-loader.mjs'" "'$NIX_BUILD_TOP/web-chunk-loader.mjs'"
  '';

  buildPhase = ''
    runHook preBuild
    # Drop the removed crate from the lockfile.
    cargo update --workspace
    pwsh -NoProfile scripts/web.ps1 -NoServe -Out "$PWD/web"
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    find web -name '*.br' -delete
    cp -r web "$out"
    runHook postInstall
  '';

  dontFixup = true;

  # utm_campaign also catches promotional links that upstream adds elsewhere.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    test -s "$NIX_BUILD_TOP/tips.txt"
    if grep -raFl -e 'tips.queue' -e 'utm_campaign=' -f "$NIX_BUILD_TOP/tips.txt" "$out"; then
      echo "The files above still contain promotional tips." >&2
      exit 1
    fi
    runHook postInstallCheck
  '';

  passthru = { inherit runeCli; };
}
