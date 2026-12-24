#!/usr/bin/env python3
"""Surfingkeys input guard for the chrome-devtools wrapper.

Usage:
  surfingkeys.py check <command> [args...]
  surfingkeys.py disable <pageId> [--sessionId ID]

check: for commands that send input to a page, exit 1 unless Surfingkeys is
disabled for the page's origin. Other commands pass without browser calls.
`press_key` with Alt+s is always rejected; use `disable_surfingkeys` instead.

disable: if Surfingkeys is enabled for the page's origin, press Alt+s on the
page, then confirm that the origin is disabled.

The state is read from the `blocklist` that Surfingkeys keeps in its service
worker's chrome.storage.local: an origin is disabled when it or ".*" is listed.
"""

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from urllib.parse import urlsplit

EXTENSION_ID = "gfbliohnnapiefjpjlpjnehglfpaknnc"
INPUT_COMMANDS = {
    "click",
    "click_at",
    "drag",
    "fill",
    "hover",
    "press_key",
    "type_text",
    "upload_file",
}
WRAPPER = Path(__file__).resolve().with_name("chrome-devtools")


class GuardError(Exception):
    pass


def session_args(args):
    for index, arg in enumerate(args):
        if arg == "--sessionId" and index + 1 < len(args):
            return ["--sessionId", args[index + 1]]
        if arg.startswith("--sessionId="):
            return [arg]
    return []


def run_cli(args, session):
    env = dict(os.environ, CDT_SURFINGKEYS_GUARD="off")
    result = subprocess.run(
        [str(WRAPPER), *args, *session],
        capture_output=True,
        text=True,
        env=env,
    )
    if result.returncode != 0:
        raise GuardError(f"`chrome-devtools {args[0]}` failed: {(result.stderr or result.stdout).strip()}")
    return result.stdout


def page_origin(page_id, pages):
    for page in pages["pages"]:
        if str(page["id"]) == page_id:
            url = urlsplit(page["url"])
            if url.scheme not in ("http", "https"):
                return None
            default_port = 443 if url.scheme == "https" else 80
            port = f":{url.port}" if url.port and url.port != default_port else ""
            return f"{url.scheme}://{url.hostname}{port}"
    raise GuardError(f"Page {page_id} not found in list_pages")


def surfingkeys_state(page_id, session):
    pages = json.loads(run_cli(["list_pages", "--output-format=json"], session))
    origin = page_origin(page_id, pages)
    if origin is None:
        return None, None
    workers = [
        worker["id"]
        for worker in pages.get("extensionServiceWorkers", [])
        if worker["url"].startswith(f"chrome-extension://{EXTENSION_ID}/")
    ]
    if not workers:
        raise GuardError(
            "Surfingkeys service worker not found, so its state cannot be verified. "
            "For a browser without Surfingkeys, set CDT_SURFINGKEYS_GUARD=off."
        )
    script = (
        "async () => { const b = (await chrome.storage.local.get('blocklist')).blocklist || {}; "
        f"return b['.*'] || b[{json.dumps(origin)}] ? 'disabled' : 'enabled'; }}"
    )
    output = run_cli(["evaluate_script", script, "--serviceWorkerId", workers[0]], session)
    match = re.search(r'"(enabled|disabled)"', output)
    if not match:
        raise GuardError(f"Unexpected Surfingkeys state output: {output.strip()}")
    return origin, match.group(1)


def check(args):
    if not args or args[0] not in INPUT_COMMANDS or "--help" in args:
        return 0
    command = args[0]
    if command == "press_key" and len(args) > 2 and args[2].lower() in ("alt+s", "alt-s"):
        raise GuardError("Do not toggle Surfingkeys with press_key; run `chrome-devtools disable_surfingkeys <pageId>`.")
    if len(args) < 2 or not args[1].isdigit():
        raise GuardError(f"`{command}` needs a numeric pageId as its first positional argument.")
    page_id = args[1]
    origin, state = surfingkeys_state(page_id, session_args(args))
    if state == "enabled":
        raise GuardError(
            f"Surfingkeys is enabled for {origin} on page {page_id}; `{command}` was not run. "
            f"Run `chrome-devtools disable_surfingkeys {page_id}` first."
        )
    return 0


def disable(args):
    if not args or not args[0].isdigit():
        raise GuardError("Usage: chrome-devtools disable_surfingkeys <pageId> [--sessionId ID]")
    page_id = args[0]
    session = session_args(args)
    origin, state = surfingkeys_state(page_id, session)
    if state is None:
        print(f"Page {page_id} is not an http(s) page; Surfingkeys guard does not apply.")
        return 0
    if state == "disabled":
        print(f"Surfingkeys is already disabled for {origin}.")
        return 0
    run_cli(["press_key", page_id, "Alt+s"], session)
    for _ in range(5):
        time.sleep(0.5)
        _, state = surfingkeys_state(page_id, session)
        if state == "disabled":
            print(f"Surfingkeys disabled for {origin}.")
            return 0
    raise GuardError(
        f"Alt+s did not disable Surfingkeys for {origin}. "
        "The key may have reached a frame with another origin; take a snapshot before retrying."
    )


def main():
    if len(sys.argv) < 2 or sys.argv[1] not in ("check", "disable"):
        print(__doc__, file=sys.stderr)
        return 2
    try:
        return check(sys.argv[2:]) if sys.argv[1] == "check" else disable(sys.argv[2:])
    except GuardError as error:
        print(f"Surfingkeys guard: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
