#!/usr/bin/env bash
set -eu

target="${1:-$OPENCODE_BUNDLE}"
if [[ "$target" == --rollback ]]; then
    nix profile rollback --profile "$OPENCODE_PROFILE"
elif [[ ! "$OPENCODE_PROFILE" -ef "$target" ]]; then
    mkdir -p "${OPENCODE_PROFILE%/*}"
    nix build --no-link --no-update-lock-file --print-out-paths --profile "$OPENCODE_PROFILE" "$target"
fi

# The Nix build uses the prod channel and runs the wrapped binary.
registration="${XDG_STATE_HOME:-$HOME/.local/state}/opencode/service-prod.json"
[[ -f "$registration" ]] || exit 0
if ! pid=$(jq -e '.pid | numbers | select(. > 0 and floor == .)' "$registration"); then
    echo "Warning: could not read the OpenCode service PID." >&2
    exit 0
fi

# A stale registration can refer to a reused PID.
[[ -r "/proc/$pid/cmdline" ]] || exit 0
mapfile -d '' -t args < "/proc/$pid/cmdline" || exit 0
[[ "${args[1]:-}" == serve && "${args[2]:-}" == --service ]] || exit 0
running=$(readlink "/proc/$pid/exe") || exit 0
expected=$(realpath "$OPENCODE_PROFILE/bin/.opencode-wrapped")
if [[ "$running" != "$expected" ]]; then
    echo "Warning: the OpenCode service (PID $pid) is running a different build." >&2
    echo "Run 'opencode service restart' when ready to use the active build." >&2
fi
