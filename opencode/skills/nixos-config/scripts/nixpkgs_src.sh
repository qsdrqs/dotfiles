#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
Usage: nixpkgs_src.sh

Print the nixpkgs source path pointed to by $NIX_PATH.
Accepts local paths and references such as nixpkgs=flake:nixpkgs.
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

nix_path="${NIX_PATH:-}"
if [[ -z "$nix_path" ]]; then
  echo "error: NIX_PATH is empty; cannot locate nixpkgs source" >&2
  exit 1
fi

nixpkgs_src="$(
  nix eval --impure --raw --expr 'builtins.toString (builtins.findFile builtins.nixPath "nixpkgs")'
)"

if [[ ! -d "$nixpkgs_src" ]]; then
  echo "error: nixpkgs source path does not exist: $nixpkgs_src" >&2
  exit 1
fi

printf '%s\n' "$nixpkgs_src"
