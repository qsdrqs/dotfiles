#!/usr/bin/env python3
"""Export the current OpenCode session as Markdown or JSON.

Usage:
    python3 export_session.py > session.md
    python3 export_session.py --format json --sanitize > session.json
    python3 export_session.py ses_xxx > session.md

The session ID defaults to OPENCODE_SESSION_ID. Markdown includes user and
assistant text; JSON preserves the complete opencode2 session export.
"""

import argparse
import json
import os
import subprocess
import sys


def render_markdown(document: dict) -> str:
    blocks = []
    for message in document["messages"]:
        if message["type"] == "user":
            role = "user"
            text = message["text"]
        elif message["type"] == "assistant":
            role = message.get("agent") or "assistant"
            text = "\n\n".join(
                part["text"]
                for part in message["content"]
                if part["type"] == "text"
            )
        else:
            continue
        if text.strip():
            blocks.append(f"## {role}\n\n{text}".rstrip("\n"))
    return "\n\n".join(blocks) + ("\n" if blocks else "")


def main() -> int:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument(
        "session",
        nargs="?",
        default=os.environ.get("OPENCODE_SESSION_ID"),
        help="Session ID (default: OPENCODE_SESSION_ID)",
    )
    parser.add_argument("--format", choices=("markdown", "json"), default="markdown")
    parser.add_argument("--sanitize", action="store_true", help="Redact sensitive data")
    args = parser.parse_args()
    if not args.session:
        parser.error("Set OPENCODE_SESSION_ID or pass a session ID")

    command = ["opencode2", "session", "export", args.session]
    if args.sanitize:
        command.append("--sanitize")
    try:
        result = subprocess.run(command, stdout=subprocess.PIPE, text=True, check=True)
    except FileNotFoundError:
        parser.error("opencode2 was not found on PATH")
    except subprocess.CalledProcessError as error:
        return error.returncode

    output = (
        result.stdout
        if args.format == "json"
        else render_markdown(json.loads(result.stdout))
    )
    sys.stdout.write(output)
    return 0


if __name__ == "__main__":
    sys.exit(main())
