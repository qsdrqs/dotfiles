---
name: opencode-session-client
description: 'Drive opencode 2 sessions from the shell with the opencode2 CLI: send a prompt and wait for the reply, list/create/delete sessions, read past messages, and export a session as JSON or readable Markdown. Includes a helper to export the current session using OPENCODE_SESSION_ID. Use when the user asks to talk to / message an opencode session, send a prompt and wait, list or manage sessions, or dump/export a session. Triggers: "send message to opencode session", "talk to opencode session", "wait for opencode reply", "list opencode sessions", "export session", "dump session". Do NOT use for parallel multi-agent orchestration - use the agent-team skill.'
---

# OpenCode Session Client (V2)

Use the `opencode2` CLI for session management, prompting, waiting, reading, and
exporting. The bundled `scripts/export_session.py` wraps session export for
quick current-session JSON or Markdown output.

## When to Use

- Drive an existing opencode session from outside its TUI (shell scripts,
  cron, other automation, another LLM).
- Send a one-shot prompt to an opencode session and wait synchronously for the
  reply (`opencode2 run --session ...`).
- List sessions on the running background service and pick one.
- Create or delete sessions for ad-hoc scripted workflows.
- Export a session as JSON, or render it as a readable markdown transcript
  (with thinking/tool noise stripped) for offline analysis.

If you need to **orchestrate a team of opencode workers in parallel**, use
the separate `agent-team` skill instead. This skill is the simpler "single
session, send + wait" primitive.

## Prerequisites

- Check the installed CLI version and background service:
  ```bash
  opencode2 --version
  opencode2 service status
  ```
- Verify API connectivity and server version:
  ```bash
  opencode2 api get /api/info
  # -> {"version":"2.3.2","pid":...,"hostname":...,"urls":[...],...}
  ```

No port, host, or auth flags are needed for the local background service:
`opencode2` discovers it automatically. Use `--server URL` only for a custom
or remote server.

The examples below use the V2.3.2 contract. For a different installed version,
inspect its help and running server's OpenAPI document before adapting commands:

```bash
opencode2 api --help
opencode2 session --help
opencode2 api get /openapi.json > openapi.json
jq '.paths | with_entries(select(.key | contains("/session")))' openapi.json
```

The published [API reference](https://opencode.ai/docs/api) describes the current
release; the running server's schema identifies the routes available locally.
`opencode2 api` accepts either HTTP method + path or an OpenAPI operation ID:

```bash
opencode2 api session.list --param limit=10
```

## Quick Start

### 1. List sessions and pick one

```bash
opencode2 api get "/api/session?limit=10"
# -> {"data":[{id,title,agent,model,location,...}], "cursor":{"previous":...,"next":...}}
```

Filter by working directory to find sessions for a specific project:

```bash
opencode2 api session.list --param directory=/path/to/project --param limit=10
```

Session lists are paginated (default: newest 50). Use `order=desc` or `asc`
on the first page, then pass the opaque `cursor.next` with `--param cursor=...`
to continue in that order. Stop when `cursor.next` is absent or null.

### 2. Send a prompt to a session and wait for the reply

```bash
opencode2 run --session ses_xxx "Summarize the last test run."
# -> build · provider/model ...
#    The last test run had 42 passing and 3 failing...
```

`run` blocks until the assistant finishes and prints the response text. Use
`--format json` when the output feeds a script (see below).

### 3. Create a session, use it, delete it

```bash
SES=$(opencode2 api post /api/session --data '{}' | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["id"])')
echo "$SES"  # -> ses_...
opencode2 run --session "$SES" "Hello, who are you?"
opencode2 api delete "/api/session/$SES"   # cleanup
```

An empty create body uses the caller's location. Set
`"location":{"directory":"/path/to/project"}` in the body to choose a project.
Delete only a session whose removal is requested, or a disposable session
created for the task.

## Common Tasks

### Send and wait for a response (single shot)

```bash
opencode2 run --session ses_xxx "what is in this directory?"
```

Default output includes assistant text, step headers, and tool output. Other
flags:

| Flag | Meaning |
|---|---|
| `--format json` | Machine-readable event stream (JSONL), one event per line |
| `--agent NAME` | Route through a specific agent (`build`, `explore`, etc.) |
| `--model provider/model#variant` | Override the model (`providerID/modelID[#variant]`) |
| `--file PATH` | Attach a file to the prompt |
| `--title TITLE` | Set the title of a newly created session |
| `--thinking` | Also print thinking/reasoning blocks |
| `--fork` | Fork the session before continuing |
| `--continue, -c` | Continue the last session instead of `--session` |

Examples:

```bash
opencode2 run --session ses_xxx --agent explore \
  "Find all files that reference the PaymentService class."
opencode2 run --session ses_xxx --model provider/model#variant \
  "Refactor the authentication middleware."
opencode2 run --session ses_xxx --file tests/data.csv \
  "Analyze this data and summarize trends."
```

### Parse JSON output in a script

`--format json` emits one JSON object per line. Text parts look like:

```json
{"type":"text","timestamp":0,"sessionID":"ses_xxx","part":{"type":"text","text":"..."}}
```

The CLI JSONL stream uses `.part`; projected messages read through the API use
`.content`. Check the command's exit status and any `type:"error"` events when
determining whether the run succeeded.

Extract all assistant text:

```bash
opencode2 run --session ses_xxx --format json "..." | python3 -c '
import json, sys
for line in sys.stdin:
    item = json.loads(line)
    if item.get("type") == "text":
        part = item.get("part") or {}
        text = part.get("text")
        if text:
            print(text.strip())
'
```

### Send asynchronously and wait later

Useful when you want to enqueue several prompts, or when the caller must not
block on the reply:

```bash
opencode2 api post /api/session/ses_xxx/prompt --data '{"text":"Run pytest and report results."}'
# -> {"data":{"id":"msg_...","sessionID":"ses_xxx","type":"user","payload":{"text":"..."},"delivery":...,"time":{...}}}
```

The response is an admitted inbox item, not an assistant reply. Use
`"delivery":"queue"` to queue a follow-up, or `"delivery":"steer"` to steer
active execution. `"resume":false` admits input without starting execution.

Wait for the session agent loop to become idle (HTTP 204, no response body):

```bash
opencode2 api post /api/experimental/session/ses_xxx/wait
```

`wait` observes loop idleness; it does not establish successful completion or
wait for all background jobs. Prefer `run` for a synchronous prompt that also
waits for its background work. With the asynchronous API, read messages and
their outcome/error fields after waiting.

Then read the newest messages:

```bash
opencode2 api get "/api/session/ses_xxx/message?order=desc&limit=20"
```

### Read past messages

```bash
opencode2 api get /api/session/ses_xxx/message
# -> {"data":[...], "cursor":{"previous":...,"next":...}}
```

Extract the latest assistant message's text with jq:

```bash
opencode2 api session.message.list \
  --param sessionID=ses_xxx --param type=assistant --param order=desc --param limit=1 |
  jq -r '.data[] | .content[] | select(.type == "text") | .text'
```

V2 messages use top-level `type` (not `role`). User messages have a flat `text`
field; assistant messages have a `content` array (not `parts`). Other types
include system, synthetic, compaction, and idle markers. An idle marker records
`outcome` (`succeeded`, `failed`, or `interrupted`) and may include `error`.

The message endpoint returns a page, not the whole transcript. Use
`order=asc`/`desc` on the first page; subsequent requests use `cursor.next`
without `order`, retaining the same `type` filter. For a complete transcript,
use session export below. A latest assistant message with only reasoning or
tool content yields no text in the extraction above.

### List agents and models

```bash
opencode2 api get /api/agent   # agents usable with --agent
opencode2 models               # available models (pick providerID/modelID from the list)
```

### Export a session transcript

For the current session, run the bundled helper (paths below are relative to
this skill's directory):

```bash
python3 scripts/export_session.py > session.md
python3 scripts/export_session.py --format json --sanitize > session.json
python3 scripts/export_session.py ses_xxx > another-session.md
```

The helper uses `OPENCODE_SESSION_ID` by default, or accepts an explicit session
ID. It requires Python 3 and `opencode2` on `PATH`. Markdown includes user and
assistant text and skips reasoning, tools, and control messages. JSON preserves
the complete CLI export. Output goes to stdout; CLI errors go to stderr and
return a nonzero exit status.

To export directly with the CLI:

```bash
opencode2 session export ses_xxx > session.json
# -> {"info":{...},"messages":[...]}
```

`opencode2 session export --sanitize ses_xxx` redacts sensitive transcript and
file data. The JSON shape is
`info` (metadata) plus `messages`. User messages carry a flat `text` field;
assistant messages carry a `content` array with `text`, `reasoning`
(thinking), and `tool` parts.

The API route wraps that same document in `data`:

```bash
opencode2 api get /api/experimental/session/ses_xxx/export |
  jq '.data' > session.json
```

### Find recent sessions (time-window filter)

Session export has no time filter, but session list carries `time.created`
(epoch ms), so filter each list page locally:

```bash
opencode2 api get "/api/session?limit=100" | python3 -c '
import json, sys, time
cutoff = time.time() - 2 * 86400  # last 2 days
for s in json.load(sys.stdin)["data"]:
    if (s.get("time", {}).get("created") or 0) / 1000 >= cutoff:
        print(s["id"], s.get("title") or "", s.get("location", {}).get("directory"))
'
```

Follow `cursor.next` for additional pages when the requested time window extends
beyond this page.

## Endpoint Reference

| Method | Path | Use |
|---|---|---|
| GET | `/api/info` | Server connectivity and version |
| GET | `/api/session` | List sessions (`?limit=`, `?directory=`, `?cursor=`, `?search=`...) |
| POST | `/api/session` | Create session (`--data '{}'`) |
| GET | `/api/session/{id}` | Get session |
| DELETE | `/api/session/{id}` | Delete session |
| POST | `/api/session/{id}/prompt` | Send message asynchronously (`--data '{"text":"..."}'`) |
| POST | `/api/experimental/session/{id}/wait` | Block until the session agent loop is idle (204) |
| GET | `/api/session/{id}/message` | Read messages |
| GET | `/api/experimental/session/{id}/export` | Export session (`data` wrapper; `?sanitize=true`) |
| GET | `/api/agent` | List agents |
| POST | `/api/session/{id}/interrupt` | Interrupt running work |

Query parameters can go directly in the URL (`?limit=2`) or use `--param`
with operation IDs. Prefer `--param` for paths, search strings, and opaque
cursors that need URL encoding.

## Cheat Sheet

```text
opencode2 service status                                        # is the service up?
opencode2 api get /api/info                                     # server connectivity
opencode2 api get "/api/session?limit=10"                       # list sessions
opencode2 api get "/api/session?directory=/path"                # list sessions by dir
opencode2 api post /api/session --data '{}'                     # create session
opencode2 api delete /api/session/ses_xxx                       # delete session
opencode2 run --session ses_xxx "prompt"                        # send + wait (common case)
opencode2 run --session ses_xxx --format json "prompt"          # send + wait (machine-readable)
opencode2 run -c "prompt"                                       # continue last session
opencode2 api post /api/session/ses_xxx/prompt --data '{"text":"prompt"}'  # async send
opencode2 api post /api/experimental/session/ses_xxx/wait       # wait until loop idle
opencode2 api get /api/session/ses_xxx/message                  # read messages
opencode2 session export ses_xxx                                # export transcript
opencode2 models                                                # list models
opencode2 api get /api/agent                                    # list agents
```

## Anti-Patterns

- **Do NOT** use this skill to orchestrate multiple workers - use `agent-team`.
- **Do NOT** call `opencode2 run --session` on the session your own agent is
  currently running in - you would be waiting for yourself.
- **Do NOT** wait on your own active session through the `wait` endpoint either.
- **Do NOT** poll `/api/session/{id}/message` in a busy loop to detect
  completion - use `run` (blocks until done) or `prompt` + `wait`.
- **Do NOT** treat a single message/list page as complete history, or an idle
  loop as proof that all background work succeeded.
