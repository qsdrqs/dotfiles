#!/usr/bin/env bash
# Build the expensive part of a flake installable on a remote Nix store.
#
# The installable is evaluated locally, the dry-run build list is split into
# cheap wiring derivations and real builds, the real builds whose name matches
# a heavy pattern are built on the remote store, their closures are copied
# back, and the remaining build can then finish locally.
set -euo pipefail

# Mirrors the wiring heuristic in
# opencode/skills/nixos-config/scripts/build_cost.py.
wiring='^(system-path|etc|system-units|user-units|dbus-1|unit-.*|X-Restart-Triggers-.*'
wiring+='|google-chromium|linux-[0-9].*-modules(-shrunk)?'
wiring+='|activate|activation-script|dry-activate|set-environment|nixos-system-.*|etc-.*'
wiring+='|user-environment|home-manager-.*|hm_.*'
wiring+='|ensure-all-wrappers-paths-exist|hwdb\.bin|udev-rules|security-wrapper-.*'
wiring+='|.*-(wrapper|env|files|config|init|extracted|bwrap)|.*-fhsenv-.*'
wiring+='|.*\.(conf|service|socket|timer|target|path|mount|json|sh|desktop|rules|toml'
wiring+='|ini|lua|py|pl|js|yaml|yml))$'

# Packages that are slow to compile and normally come from a binary cache.
default_heavy='cuda|cudnn|nccl|tensorrt|magma|onnxruntime|opencv|openvino|ollama|llama-cpp'
default_heavy+='|torch|firefox(?!.*-bin-unwrapped).*-unwrapped|thunderbird.*-unwrapped|chromium'
default_heavy+='|electron|qtwebengine|webkitgtk|libreoffice'
default_heavy+='|^llvm-[0-9]|^clang-[0-9]|^rustc-[0-9]|^gcc-[0-9]|^linux-[0-9]'

usage() {
    cat <<'USAGE'
Usage: remote-build.sh [options] <installable>

Evaluates <installable> locally, builds the heavy derivations on a remote Nix
store over ssh-ng, copies their closures back, and optionally finishes the
remaining build on this machine.

Options:
  --builder HOST      SSH host of the remote store (default: DESKSERVER)
  --heavy REGEX       Heavy derivation name pattern, repeatable
  --no-default-heavy  Do not add the built-in heavy patterns
  --no-check-sigs     Skip store-path signature checks when copying back
  --local             Run the full local build after copying the closures
  --dry-run           Print the selected derivations and exit
  -h, --help          Show this help

Examples:
  remote-build.sh --dry-run --heavy '^niri-' \
      'path:.#nixosConfigurations.laptop.config.system.build.toplevel'

  remote-build.sh --heavy '^niri-' --heavy '^waybar-' --local \
      'path:.#nixosConfigurations.laptop.config.system.build.toplevel'
USAGE
}

builder=DESKSERVER
patterns=()
heavy=()
default_heavy_enabled=1
check_sigs=1
local_build=0
dry_run=0
installable=

while [ $# -gt 0 ]; do
    case "$1" in
        --builder) builder=$2; shift 2 ;;
        --heavy) heavy+=("$2"); shift 2 ;;
        --no-default-heavy) default_heavy_enabled=0; shift ;;
        --no-check-sigs) check_sigs=0; shift ;;
        --local) local_build=1; shift ;;
        --dry-run) dry_run=1; shift ;;
        -h | --help) usage; exit 0 ;;
        -*) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
        *) installable=$1; shift ;;
    esac
done

if [ -z "$installable" ]; then
    echo "error: missing installable" >&2
    usage >&2
    exit 2
fi

if [ "$default_heavy_enabled" = 1 ]; then
    patterns+=("$default_heavy")
fi
patterns+=("${heavy[@]}")

if [ "${#patterns[@]}" -eq 0 ]; then
    echo "error: no heavy patterns, pass --heavy REGEX" >&2
    exit 2
fi

work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT

echo "resolving build list for $installable"
nix build --dry-run --keep-going "$installable" > "$work_dir/dry-run.log" 2>&1 || {
    cat "$work_dir/dry-run.log" >&2
    exit 1
}

selected=()
while IFS= read -r drv; do
    name=${drv##*/}
    name=${name:33}
    name=${name%.drv}
    if printf '%s\n' "$name" | grep -qE -- "$wiring"; then
        continue
    fi
    for pattern in "${patterns[@]}"; do
        if printf '%s\n' "$name" | grep -qP -- "$pattern"; then
            selected+=("$drv")
            break
        fi
    done
done < <(sed -nE 's/^[[:space:]]*(\/nix\/store\/[a-z0-9]{32}-[^[:space:]]+\.drv)$/\1/p' "$work_dir/dry-run.log")

if [ "${#selected[@]}" -eq 0 ]; then
    echo "nothing to build remotely for the supplied patterns"
    exit 0
fi

echo "selected ${#selected[@]} heavy derivations:"
for drv in "${selected[@]}"; do
    name=${drv##*/}
    echo "  ${name:33}"
done

if [ "$dry_run" = 1 ]; then
    exit 0
fi

installables=()
for drv in "${selected[@]}"; do
    installables+=("${drv}^*")
done

echo "building on ssh-ng://$builder"
rc=0
nix build \
    --eval-store auto \
    --store "ssh-ng://$builder" \
    --no-link --print-out-paths --keep-going -L \
    "${installables[@]}" > "$work_dir/outputs" || rc=$?

if [ -s "$work_dir/outputs" ]; then
    mapfile -t outputs < "$work_dir/outputs"
    copy_opts=()
    if [ "$check_sigs" = 0 ]; then
        copy_opts+=(--no-check-sigs)
    fi
    echo "copying ${#outputs[@]} output paths back"
    nix copy "${copy_opts[@]}" --from "ssh-ng://$builder" "${outputs[@]}"
else
    echo "warning: the remote build produced no output paths" >&2
fi

if [ "$rc" -ne 0 ]; then
    echo "error: remote build failed with exit code $rc" >&2
    exit "$rc"
fi

if [ "$local_build" = 1 ]; then
    echo "finishing the build locally"
    nix build --no-link --print-out-paths --keep-going --show-trace -L "$installable"
fi
