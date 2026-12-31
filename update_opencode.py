#!/usr/bin/env python3
"""Run ./update_opencode.py to update OpenCode and its npm plugins.

New plugin inputs in opencode/flake.nix are resolved before updates.
Use --check to list available updates without building or writing them.
This machine's architecture must build before the new pins are written.
The other one only gets its dependency hash updated.
"""

import argparse
import json
import re
import shutil
import subprocess
import tempfile
from pathlib import Path
from urllib.request import urlopen


ROOT = Path(__file__).resolve().parent
FILES = (
    "flake.lock",
    "opencode/flake.nix",
    "opencode/flake.lock",
    "opencode/plugins.nix",
)
PACKAGES = "path:.#.inputs_.opencode.legacyPackages"
BUILD = ["nix", "build", "--no-link", "--no-update-lock-file"]
PLUGIN_CONFIGS = ("opencode/opencode.jsonc", "opencode/cli.json")
PLUGIN_REF = re.compile(r"^\./nix-plugins/([A-Za-z0-9._-]+)(?:/|$)")


def strip_jsonc_comments(text):
    out = []
    i = 0
    in_string = False
    while i < len(text):
        char = text[i]
        if in_string:
            out.append(char)
            if char == "\\" and i + 1 < len(text):
                out.append(text[i + 1])
                i += 2
                continue
            if char == '"':
                in_string = False
            i += 1
            continue
        if char == '"':
            in_string = True
            out.append(char)
            i += 1
        elif text.startswith("//", i):
            end = text.find("\n", i)
            i = len(text) if end == -1 else end
        elif text.startswith("/*", i):
            end = text.find("*/", i + 2)
            if end == -1:
                raise SystemExit("Unterminated block comment in OpenCode config")
            out.append("\n" * text.count("\n", i, end + 2))
            i = end + 2
        else:
            out.append(char)
            i += 1
    return "".join(out)


def strip_trailing_commas(text):
    out = []
    i = 0
    in_string = False
    while i < len(text):
        char = text[i]
        if in_string:
            out.append(char)
            if char == "\\" and i + 1 < len(text):
                out.append(text[i + 1])
                i += 2
                continue
            if char == '"':
                in_string = False
            i += 1
            continue
        if char == '"':
            in_string = True
            out.append(char)
            i += 1
            continue
        if char == ",":
            j = i + 1
            while j < len(text) and text[j] in " \t\r\n":
                j += 1
            if j < len(text) and text[j] in "}]":
                i += 1
                continue
        out.append(char)
        i += 1
    return "".join(out)


def load_jsonc(path):
    text = strip_trailing_commas(strip_jsonc_comments(path.read_text()))
    try:
        return json.loads(text)
    except json.JSONDecodeError as error:
        raise SystemExit(f"{path}: invalid JSONC: {error}") from None


def plugin_references(root):
    references = {}
    for relative in PLUGIN_CONFIGS:
        data = load_jsonc(root / relative)
        stack = [data]
        while stack:
            value = stack.pop()
            if isinstance(value, str):
                match = PLUGIN_REF.match(value)
                if match:
                    references.setdefault(match[1], set()).add(relative)
            elif isinstance(value, dict):
                stack.extend(value.values())
            elif isinstance(value, list):
                stack.extend(value)
    return references


def validate_plugin_references(root, inputs):
    references = plugin_references(root)
    missing = sorted(name for name in references if name not in inputs)
    if not missing:
        return
    problems = [
        f"./nix-plugins/{name} is referenced by {', '.join(sorted(references[name]))}, "
        f"but opencode/flake.nix has no input '{name}'"
        for name in missing
    ]
    raise SystemExit(
        "\n".join(problems)
        + "\nAdd the missing input to opencode/flake.nix or remove the config reference."
    )


def latest_tag(repo):
    refs = subprocess.check_output(
        [
            "git", "ls-remote", "--refs", "--tags", "--sort=-v:refname",
            f"https://github.com/{repo}.git", "v[0-9]*",
        ],
        text=True,
    )
    match = re.search(r"refs/tags/(v\d+\.\d+\.\d+)$", refs, re.MULTILINE)
    if not match:
        raise SystemExit(f"No stable tag found for {repo}")
    return match[1]


def update_hash(root, target, filename, key):
    print(f"Checking {target}...", flush=True)
    result = subprocess.run(
        [*BUILD, f"{PACKAGES}.{target}"],
        cwd=root, text=True, stderr=subprocess.PIPE,
    )
    if result.returncode == 0:
        return
    mismatch = re.search(
        r"hash mismatch in fixed-output derivation .*?-opencode-.*?\.drv':\s+"
        r"specified:\s+(sha256-\S+)\s+got:\s+(sha256-\S+)",
        result.stderr,
    )
    if not mismatch:
        raise SystemExit(result.stderr)
    old, new = mismatch.groups()
    path = root / "opencode" / filename
    text = path.read_text()
    if text.count(f'{key} = "{old}"') != 1:
        raise SystemExit(result.stderr)
    print(f"{key}: {old} -> {new}")
    path.write_text(text.replace(f'{key} = "{old}"', f'{key} = "{new}"'))


def npm_dependencies(manifest):
    # OpenCode provides @opencode/plugin at runtime.
    return {name: spec for name, spec in manifest.get("dependencies", {}).items() if name != "@opencode/plugin"}


def update_inputs(root):
    print("Resolving OpenCode inputs...", flush=True)
    subprocess.run(["nix", "flake", "lock", "path:./opencode"], cwd=root, check=True)
    flake = root / "opencode/flake.nix"
    text = flake.read_text()
    nodes = json.loads((root / "opencode/flake.lock").read_text())["nodes"]
    validate_plugin_references(root, nodes["root"]["inputs"])
    changed = []
    untagged = []
    npm = {}
    for name, key in nodes["root"]["inputs"].items():
        if name == "nixpkgs":
            continue
        source = nodes[key]["original"]
        if source["type"] == "github" and "ref" not in source:
            print(f"{name}: latest commit", flush=True)
            changed.append(name)
            untagged.append(name)
            continue
        if source["type"] == "github":
            repo = f'{source["owner"]}/{source["repo"]}'
            old = f'github:{repo}/{source["ref"]}'
            version = latest_tag(repo)
            new = f"github:{repo}/{version}"
        elif source["type"] == "tarball" and source["url"].startswith("https://registry.npmjs.org/"):
            old = source["url"]
            package = old.removeprefix("https://registry.npmjs.org/").split("/-/")[0]
            with urlopen(f"https://registry.npmjs.org/{package.replace('/', '%2f')}/latest", timeout=30) as response:
                release = json.load(response)
            version = release["version"]
            new = release["dist"]["tarball"]
            npm[name] = npm_dependencies(release)
        else:
            raise SystemExit(f"{name}: unsupported OpenCode input source: {source}")
        print(f"{name}: {version}", flush=True)
        if text.count(f'"{old}"') != 1:
            raise SystemExit(f"Expected one pinned URL for {name}: {old}")
        if old != new:
            text = text.replace(f'"{old}"', f'"{new}"')
            changed.append(name)
    if changed:
        flake.write_text(text)
        subprocess.run(
            ["nix", "flake", "update", *changed, "--flake", "path:./opencode"], cwd=root, check=True
        )
    subprocess.run(["nix", "flake", "update", "opencode", "--flake", "path:."], cwd=root, check=True)
    nodes = json.loads((root / "opencode/flake.lock").read_text())["nodes"]
    for name in untagged:
        source = nodes[nodes["root"]["inputs"][name]]["locked"]
        repo = f'{source["owner"]}/{source["repo"]}'
        manifest = Path(source.get("dir", "")) / "package.json"
        with urlopen(f'https://raw.githubusercontent.com/{repo}/{source["rev"]}/{manifest}', timeout=30) as response:
            npm[name] = npm_dependencies(json.load(response))
    for name, dependencies in npm.items():
        if dependencies:
            update_lock(root, name, dependencies)


def update_lock(root, name, dependencies):
    lock = root / "opencode/locks" / f"{name}.json"
    package = {"name": name, "dependencies": dependencies}
    if lock.exists() and json.loads(lock.read_text())["packages"][""] == package:
        return
    work = root / name
    work.mkdir()
    (work / "package.json").write_text(json.dumps(package))
    if lock.exists():
        shutil.copyfile(lock, work / "package-lock.json")
    subprocess.run(
        [
            "nix", "develop", "--no-update-lock-file", "path:./opencode", "--command",
            "npm", "--prefix", name, "install", "--package-lock-only",
            "--no-audit", "--no-fund", "--ignore-scripts",
        ],
        cwd=root, check=True,
    )
    shutil.copyfile(work / "package-lock.json", lock)


def build(root):
    local = subprocess.check_output(["nix", "config", "show", "system"], text=True).strip()
    systems = subprocess.check_output(
        ["nix", "eval", "--no-update-lock-file", "--json", PACKAGES, "--apply", "builtins.attrNames"],
        cwd=root,
    )
    for system in json.loads(systems):
        update_hash(root, f"{local}.{system}.opencode.node_modules", "flake.nix", system)
    update_hash(root, f"{local}.{local}.opencode-claude-auth.pnpmDeps", "plugins.nix", "hash")
    targets = [f"{PACKAGES}.{local}.{local}.{name}" for name in ("opencode", "plugins")]
    subprocess.run([*BUILD, *targets], cwd=root, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--check",
        action="store_true",
        help="check for updates and return nonzero if changes would be written",
    )
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        for name in ("flake.nix", "flake.lock"):
            shutil.copyfile(ROOT / name, root / name)
        shutil.copytree(ROOT / "opencode", root / "opencode", symlinks=True)
        update_inputs(root)
        if not args.check:
            build(root)
        locks = [path.relative_to(root) for path in (root / "opencode/locks").glob("*.json")]
        changed = [
            name
            for name in (*FILES, *locks)
            if not (ROOT / name).exists() or (root / name).read_bytes() != (ROOT / name).read_bytes()
        ]
        for name in changed:
            if args.check:
                print(f"Would update {name}")
            else:
                shutil.copyfile(root / name, ROOT / name)
                print(f"Updated {name}")
    if args.check and changed:
        return 1
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except subprocess.CalledProcessError as error:
        raise SystemExit(error.returncode) from None
