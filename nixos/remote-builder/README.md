# Remote Builder

Tooling for building part of a NixOS configuration on another machine.

| File | Purpose |
|---|---|
| `remote-build.sh` | Build the heavy derivations of a flake installable on a remote Nix store, copy their closures back, and optionally finish the remaining build locally |
| `Containerfile`, `entrypoint.sh` | Container image that runs `nix-daemon` plus `sshd`, usable as a remote builder when no NixOS machine is available |
| `remote-kernel-build.md` | One-off runbook for building the handheld kernel on a remote store |

## Prerequisites

- The remote host is reachable through an SSH host alias and runs a Nix daemon.
- The local user is listed in `nix.settings.trusted-users` on the remote host.
- Both machines use the normal `/nix/store` logical store path.
- The remote store can fetch its own substitutes; it downloads build inputs independently of this machine.

Verify the remote store:

```bash
nix store info --store ssh-ng://DESKSERVER
```

The command should print the remote Nix version and `Trusted: 1`.

Keep one SSH connection alive for the whole run so the key is unlocked once:

```bash
ssh -f -N -M -o ControlPersist=2h DESKSERVER
ssh -O check DESKSERVER
```

## Building the heavy part remotely

`remote-build.sh` evaluates the installable locally, asks Nix which
derivations the build would need, drops the cheap wiring derivations, and
builds the ones whose name matches a heavy pattern on the remote store.
Evaluation stays local, so only build traffic crosses the SSH link.

List what would be sent remote:

```bash
nixos/remote-builder/remote-build.sh --dry-run \
    --heavy '^niri-' --heavy '^waybar-' --heavy '^nodejs-24' \
    'path:.#nixosConfigurations.laptop.config.system.build.toplevel'
```

Build and copy back, then finish the rest on this machine:

```bash
nixos/remote-builder/remote-build.sh \
    --heavy '^niri-' --heavy '^waybar-' --heavy '^nodejs-24' \
    --no-check-sigs --local \
    'path:.#nixosConfigurations.laptop.config.system.build.toplevel'
```

Options:

- `--builder HOST` selects the SSH host (default `DESKSERVER`).
- `--heavy REGEX` adds a heavy pattern and can be repeated. Patterns are
  matched against derivation names from `nix build --dry-run`, with grep `-P`
  syntax.
- `--no-default-heavy` drops the built-in patterns for CUDA, browsers,
  toolchains, and kernels, when only the supplied patterns should apply.
- `--no-check-sigs` skips the store-path signature check on the copy back.
- `--local` runs the full local build after the closures are copied.
- `--dry-run` only prints the selection.

Because the config includes local patches and overrides, a derivation may be
uncached even when the corresponding upstream package is. Check the dry-run
list before choosing patterns: derivation names such as
`niri-689c1e9` or `waybar-0.16.0+date=...` differ from the plain package names.

## Signature handling

Copied paths are verified by default. A builder without a secret key produces
paths without a signature trusted here, and `nix copy` fails with:

```text
because it lacks a signature by a trusted key
```

`DESKSERVER` has no `secret-key-files`, so copying back from it needs
`--no-check-sigs`. Use that only with a builder under your control: SSH host
key verification still protects the transport, but the separate store-path
signature check is skipped. Configure Nix store signing instead when the
builder is shared or untrusted.

## Container builder

`Containerfile` packages `nixos/nix` with `sshd`, a generated host key, and the
public key passed through `SSH_PUB_KEY`:

```bash
podman build -t remote-builder \
    --build-arg SSH_PUB_KEY="$(cat ~/.ssh/id_ed25519.pub)" \
    nixos/remote-builder
```

Run it with a persistent `/nix` volume, otherwise every build starts with an
empty store:

```bash
podman volume create remote-builder-nix
podman run -d --name remote-builder \
    -p 2222:22 \
    -v remote-builder-nix:/nix \
    remote-builder
```

Add a matching SSH host entry on the machine that builds, then use the alias
with `--builder` or `nix store info --store ssh-ng://<host>`.

The image sets `sandbox = false` because it does not provide a sandboxed build
environment; treat that as build isolation loss and do not reuse the image for
untrusted sources.
