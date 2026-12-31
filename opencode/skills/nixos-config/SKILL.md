---
name: nixos-config
description: Modify the user's flake-based NixOS and Home Manager configuration in ~/dotfiles while preserving the existing structure and conventions. Use when asked to enable/disable NixOS services/options, add/remove packages, adjust overlays, update flake inputs/lockfiles, create/tweak host profiles (desktop/laptop/server/rpi/WSL), or debug Nix evaluation/build errors. Always verify option/module/API correctness against the pinned nixpkgs source (via $NIX_PATH and the repo's flake.lock) because Nix/NixOS APIs change quickly and docs may lag.
---

# NixOS Config

## Overview

Modify `~/dotfiles` NixOS + Home Manager configuration safely: make minimal, structured edits, validate builds, and cross-check options/APIs by reading the pinned nixpkgs source code instead of relying on stale docs.

## Workflow (use every time)

1. Read repo rules and locate the right layer
   - Read `~/dotfiles/AGENTS.md` (and any closer `AGENTS.md` under the subdir you touch).
   - On input updates and during `rebuild-and-fix` Step 0, review `TEMP FIX:` comments in the affected modules, including gitignored host files. Follow [Recording a fix](references/build-cost-and-breakage.md#6-recording-a-fix).
   - Identify whether the change belongs to:
     - **System (NixOS)**: `~/dotfiles/flake.nix` + `~/dotfiles/nixos/*.nix`
     - **User (Home Manager)**: `~/dotfiles/nixos/home.nix` and related `*-home.nix`
     - **Dotfile linking / plugin injection**: `~/dotfiles/nixos/dotfiles.nix`
     - **Overlays / package overrides**: `~/dotfiles/nixos/overlays.nix`, `~/dotfiles/nixos/packages.nix`
     - **Host-specific overrides**: `~/dotfiles/nixos/custom/*.nix`
     - **Secrets/private material**: `~/dotfiles/nixos/private/` (do not leak)

2. Pick the correct flake output target
   - Prefer building/evaluating against the exact target you’re modifying.
   - Common targets in this repo:
     - NixOS: `~/dotfiles#nixosConfigurations.<name>` where `<name>` includes `minimal`, `basic`, `develop`, `gui-minimal`, `gui-basic`, `desktop`, `laptop`, `vulchi`, `aliyun`, `rpi`, `wsl-desktop`, `wsl-laptop`.
     - Home Manager: `~/dotfiles#homeConfigurations.<name>` where `<name>` includes `minimal`, `basic`, `standalone`, `wsl`, `termux`, `rpi`.

3. Verify the option/API exists (do not guess)
   - If you’re about to set an option (e.g. `services.foo.enable`), confirm it exists in the pinned nixpkgs.
   - Prefer **source-first verification**:
     - Extract nixpkgs source path from `$NIX_PATH` (commonly `nixpkgs=/nix/store/...-source`).
     - Search module definitions and read the module file:
       - `rg -n "options\\.services\\.foo\\." "$NIXPKGS_SRC/nixos/modules"`
       - `rg -n "services\\.foo\\." "$NIXPKGS_SRC/nixos/modules"`
   - Prefer **evaluation** when it’s faster/clearer:
     - Check that an option exists (and inspect its type/default):
       - `nix eval path:$HOME/dotfiles#nixosConfigurations.<name>.options.services.foo.enable`
     - If evaluation fails, retry with `--show-trace` and fix the root cause before editing more files.

4. Implement a minimal, structural-preserving change
   - Apply "Choosing a NixOS configuration layer" in `~/dotfiles/AGENTS.md` to each setting. Trace the target's imports in `flake.nix` and ask what a replacement machine with the same role should inherit.
     - **Shared policy**: Use the narrowest common module for behavior shared across profiles, such as irlume enablement, its TPM path and camera discovery in `gui-basic-configuration.nix`.
     - **Profile-specific**: Put role defaults in `desktop-configuration.nix` or `laptop-configuration.nix`, such as laptop lid behavior.
     - **Device-specific**: Put host identity, model-specific workarounds and other settings that differ between machines in the imported `nixos/custom/*.nix` file. When hosts repeat the same setting, lift it to their common module and override it only once a host actually differs.
   - Keep reusable implementations, scripts and packages outside `custom/` even with a single consumer.
   - Keep the existing module composition and file boundaries.
   - Mark temporary workarounds with a `# TEMP FIX:` comment directly above the change, including the condition for removing it.
   - Follow existing patterns (`lib.mkDefault`, `lib.mkIf`, `lib.mkForce`) already used in nearby code.

5. Validate (eval first; resource-gate builds)
   - **CRITICAL**: Always use the `path:` flake URI prefix (e.g. `path:$HOME/dotfiles` or `path:.` from within `~/dotfiles`). The repo contains git-ignored files required for build; without `path:`, Nix uses the git-tracked tree and the build will fail.
   - Default validation should start with eval-level checks such as:
     - `nix eval path:$HOME/dotfiles#nixosConfigurations.<name>.config.system.build.toplevel.drvPath`
     - `nix eval path:$HOME/dotfiles#homeConfigurations.<name>.activationPackage.drvPath`
   - Before any `nix build` command, inspect local resources with Python: logical CPU count, MemAvailable GiB, and 1-minute load average.
   - If logical CPUs are fewer than 4, MemAvailable is below 8 GiB, load average is higher than logical CPUs, or resource detection fails, use the `question` tool to ask for user consent before running `nix build`. The approval is per-command and does not carry over to later builds.
   - If logical CPUs are at least 4, MemAvailable is at least 8 GiB, and load average is not higher than logical CPUs, `nix build` may run without asking.
   - Before building a whole configuration, also check what it would build locally with `scripts/build_cost.py dry-run <name>`. If heavy packages that normally come from a binary cache would be built locally, the build conditions are not met: report the list and ask before building. Definitions and the cache checks are in [references/build-cost-and-breakage.md](references/build-cost-and-breakage.md).
   - If switching is explicitly requested and approved, use the user's `snr-switch` shell function:
     - `snr-switch <device>` (e.g. `snr-switch desktop`, `snr-switch laptop`)
     - This runs from `~/dotfiles`: cleans syncthing conflict files, then executes `nixos-rebuild switch --sudo --ask-sudo-password --flake path:.#<device>`.
     - Manual switch: `nixos-rebuild switch --sudo --ask-sudo-password --flake path:$HOME/dotfiles#<name>`
   - Home Manager standalone switch, only if explicitly requested and approved: `home-manager switch --flake path:$HOME/dotfiles#<name>`
   - When something breaks, keep traces visible (`--show-trace`) and fix the first failure, not the last symptom.
   - When a package fails to build, a build is too large, or you must choose between pinning packages and rolling back a nixpkgs input, read [references/build-cost-and-breakage.md](references/build-cost-and-breakage.md).

6. Provide rollback guidance when you change active state
   - Mention the standard NixOS rollback mechanisms (generations / `nixos-rebuild --rollback`) appropriate to the user’s request.

## Dotfiles + NixOS layout (this repo)

### Entry points

- `~/dotfiles/flake.nix`: defines `nixosConfigurations.*`, `homeConfigurations.*`, overlays wiring, and per-profile module stacks.
- `~/dotfiles/flake.lock`: pins nixpkgs and other inputs (use as the “what version am I targeting?” source of truth).
- `~/dotfiles/update_nix.sh`: updates sub-flake inputs and runs `nix flake update` (use when the user explicitly asks to update pins).

### Flake composition map (high level)

- `minimal`: `compat.nix` + (`custom.nix` if present, else `empty.nix`) + `minimal-configuration.nix` + `overlays.nix` + Home Manager (`home.nix`)
- `basic`: `minimal` + `basic-configuration.nix` + vscode-server + NUR + nix-index + Home Manager (`nvim-plugins.nix`)
- `develop`: `basic` + `develop-configuration.nix`
- `gui-minimal`: `minimal` + `gui-base-configuration.nix` + `gui-minimal-configuration.nix` + Home Manager (`gui-home.nix`)
- `gui-basic`: `gui-minimal` + `gui-basic-configuration.nix`
- `desktop`: `develop` + `gui-basic` + `desktop-configuration.nix` + `nixos/custom/desktop.nix`
- `laptop`: `develop` + `gui-basic` + `laptop-configuration.nix` + `nixos/custom/laptop.nix`
- `serverConfig`: shared server profile, `basic` + stable Home Manager + `server-configuration.nix`
- `vulchi` / `aliyun`: `serverConfig` + `nixos/custom/<name>.nix` (built with `nixpkgs-stable`)
- `rpi`: `basic` (aarch64) + `rpi-configuration.nix` + `nixos/custom/rpi.nix` (built with `nixos-raspberrypi`)
- `wsl-*`: `wsl-configuration.nix` + WSL home modules + `nixos/custom/wsl-*.nix` if present (flake references these files; create them when you actually need WSL targets)

### NixOS modules directory

`~/dotfiles/nixos/` contains the NixOS + Home Manager module files, plus scripts/patches/private data.

- Base/system profiles:
  - `minimal-configuration.nix`, `basic-configuration.nix`, `develop-configuration.nix`
  - `gui-minimal-configuration.nix`, `gui-basic-configuration.nix`
  - `desktop-configuration.nix`, `laptop-configuration.nix`, `server-configuration.nix`, `rpi-configuration.nix`
  - `wsl-configuration.nix` (and `wsl-home.nix`)
- Home Manager entry points:
  - `home.nix` (imports `dotfiles.nix`)
  - `gui-home.nix`, `standalone-home.nix`, `termux-home.nix`, `wsl-home.nix`
- Repo-to-$HOME linking and “dotfiles as derivations”:
  - `dotfiles.nix` links `.nvimrc.lua`, `.vim/`, `.tmux.conf*`, `.zshrc`, etc into `$HOME`, and injects zsh/tmux/yazi plugins.
- Packaging/overrides:
  - `overlays.nix`, `packages.nix`, `nvim-plugins.nix`
- Host-specific overrides:
  - `custom/desktop.nix`, `custom/server.nix`, `custom/rpi.nix`
  - Optional local override hook: `~/dotfiles/nixos/custom.nix` (included by `flake.nix` if present; otherwise `empty.nix` is used).
- Assets:
  - `patches/*.patch`, `scripts/*.py|sh`, `private/` (treat as sensitive).

## Pinned nixpkgs source (for “API is changing” reality)

Use the pinned source code to verify that an option/module/function exists and how it should be used.

- Prefer `$NIX_PATH` as a direct pointer to nixpkgs source (commonly `nixpkgs=/nix/store/...-source`).
- Use `scripts/nixpkgs_src.sh` to print the resolved nixpkgs source path.
- Use `~/dotfiles/flake.lock` to understand which nixpkgs revision your flake is actually pinned to (especially if `$NIX_PATH` differs).
- When docs disagree with code, trust the pinned code.

## Conventions (keep changes structured)

- Avoid refactors unless explicitly requested; patch the smallest correct file.
- Prefer adding new toggles/settings in the profile/module that already owns that domain.
- Keep “global defaults” in shared modules; keep “machine-specific” details in `~/dotfiles/nixos/custom/*.nix`.
- Keep errors visible: do not “silently ignore” evaluation/build failures.

## Optional local helpers

Use the scripts in `scripts/` for consistent, source-first lookups.

- Resolve nixpkgs source: `scripts/nixpkgs_src.sh`
- Find an option by source search: `scripts/find_nixos_option.sh services.openssh.enable --dotfiles ~/dotfiles`
- Summarize local builds of a target, optionally with input overrides: `scripts/build_cost.py dry-run desktop [--override-input nixpkgs github:NixOS/nixpkgs/<rev>]`
- Count real dependents of derivations in a target closure: `scripts/build_cost.py dependents desktop '^ltrace-[0-9]'`
- Check which binary caches serve a path or installable: `scripts/cache_status.sh /run/current-system`
- List channel releases inside the rollback window: `scripts/channel_revs.py [--channel 26.05] [--days 8]`
