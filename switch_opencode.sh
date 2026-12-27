#!/usr/bin/env bash
set -eu

activate="$HOME/.local/libexec/opencode-profile"

if (( $# > 1 )) || [[ $# == 1 && $1 != --rollback ]]; then
    echo "Usage: $0 [--rollback]" >&2
    exit 2
fi

if [[ ! -x "$activate" ]]; then
    echo "Activate Home Manager once to set up the OpenCode profile." >&2
    exit 1
fi

if (( $# == 1 )); then
    exec "$activate" --rollback
fi

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
system=$(nix config show system)
exec "$activate" "path:.#.inputs_.opencode.packages.$system.bundle"
