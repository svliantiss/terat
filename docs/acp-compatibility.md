# ACP compatibility and infra fit

Two questions, answered with measurements rather than intent:

1. **Is terat properly ACP compatible?**
2. **Is it flexible enough to run agents as infrastructure — for a dev on a laptop
   and for a box with no writable disk?**

Everything below was run against this checkout. Where something is missing, it
says so, because a compatibility doc that only lists wins is marketing.

---

## 1. ACP compatibility

### Measured result

```
$ uvx --from git+https://github.com/agentclientprotocol/acp-tck@v0.5.0 \
    acp-tck -- sh terat acp

1 failed, 68 passed, 81 skipped
```

That run predates the MCP fix below and the asynchronous-turn, mux and worktree
changes: `ACP-SESSION-004`, the **advisory** MCP test, was the single failure.
The 81 skips are almost entirely
capability-gated: the kit only runs a test when the agent advertises the
capability. That is the honest way to be compatible — an agent that claims less
is tested on less, and never on a promise it did not make.

### MCP servers are connected now

`session/new` carries `mcpServers`, and the agent is expected to connect to each
one. terat read none of it — the word did not appear in the file — so a client
configured a server, got a valid `sessionId` back, and the agent never launched
it. Nothing failed; the tools were simply absent.

The field is now parsed and handed to the agent the way that agent takes it:

| Agent | How | Per run? |
| --- | --- | --- |
| `pi` | `<PI_CODING_AGENT_DIR>/mcp.json` | yes, a generated dir per run |
| `claude` | `--mcp-config <file>` | yes, a generated file per run |
| others | not connected; a line on stderr says so | — |

Only those two accept MCP servers for a single invocation. The rest are told
plainly rather than being handed a session that quietly connects nothing.

Verified without the TCK, since it needs `uvx` and this machine has neither
`uv` nor `uvx`: a stub MCP server that writes a marker only on `initialize` was
driven through the real `sh terat acp`, with a stand-in `pi` that reads
`mcp.json` the way pi documents. The marker appears; with the fix removed it
does not. `env` values from the request also reach the server's environment
intact, which is what ACP-SESSION-006 looks for. Both are gates in
`test/check.sh` (`acp-mcp`, `acp-mcp-args`).

Passing went from 66 to 68 when a turn stopped opening a fresh thread: two
tests that the kit runs across a `session/prompt` pair only reach their
assertions once the second prompt is asked with the first one's history. Worth
saying plainly, because the kit passed for months while the feature was absent —
it checks that a second prompt is *answered*, not that it is answered *in
context*, so `test/check.sh` is where that is asserted.

### What is implemented

| Method | State |
| --- | --- |
| `initialize` | returns protocol v1, honest capabilities |
| `session/new` | requires `cwd`; offers model + agent selectors; reports `_meta.terat` workspace/mode/branch/node/agent/model |
| `session/prompt` | creates one task and runs it asynchronously; busy session returns `-32000` with `data.code=session_busy`; results carry `_meta.terat` task id/status/node/agent/model/workspace/branch |
| `session/cancel` | interrupts that session's running turn only, returns `stopReason: "cancelled"`; other sessions continue |
| `session/set_config_option` | per-session model and `_agent`, validated against what was offered |
| `session/set_mode` | accepts `ask`; also accepts a stray `modelId` the reference client sends |
| `authenticate` / `logout` | acknowledged; configuration is `terat set` |

### What is deliberately not implemented

These are refused with `-32601` (method not found) rather than faked, and none is
advertised:

| Not implemented | Why |
| --- | --- |
| `fs/read_text_file`, `fs/write_text_file` | the agent's own tools read files; a bridge that also read them would be a second, silently different view |
| `terminal/*` | the answer is produced by one process; the bridge is not a terminal host |
| `session/load`, `session/resume`, `session/list`, `session/delete`, `session/close` | no load/cleanup API. Task records and state are files on disk, but the ACP session itself is not reattached |
| MCP for the other agents | only `pi` and `claude` take MCP servers per run. The field is no longer dropped for those two; the rest get a line on stderr instead of a silent no-op |
| `session/request_permission` | no permission surface to raise: terat asks, the agent decides |

`loadSession: false`, `promptCapabilities: {}`, `sessionCapabilities: {}` — the
empty objects mean "none advertised", which is what the schema says they mean.

### Task semantics on disk

`session/prompt` is a tiny task runner, not just a turn: each prompt has a
stable `t_...` id and a record under
`${XDG_STATE_HOME:-$HOME/.local/state}/terat/sessions/<sid>/tasks/<task_id>/`
with `request`, `status` (`in_progress|completed|failed|cancelled`), `out`,
`err`, `rc` and `meta` (`node`, `agent`, `model`, `workspace`, `branch`,
`error_code`). Results add `_meta.terat` with the same fields; errors carry the
metadata in `data` plus `code`. A new process marks stale `in_progress` tasks
`failed` with `error_code=interrupted`, keeping their logs. Partial `out`/`err`
are kept on failure or cancel.

Prompt `params._meta.terat.idempotencyKey` is optional. A retry with the same key
returns the running task when it finishes, returns the existing completed/
cancelled/failed result after completion, and returns
`data.code=idempotency_conflict` for a different prompt body. The map is
`idempotency/<key> -> <task_id>` with a 24h mtime TTL. A second prompt on a busy
session gets `session_busy`; cancelling is idempotent and leaves the session and
worktree.

### Error codes are the spec's, not approximations

This is where a bridge quietly breaks clients. Measured:

| Situation | Reply |
| --- | --- |
| anything before `initialize` | `-32600` invalid request |
| `session/new` without `cwd` | `-32602` invalid params |
| unknown `sessionId` | `-32002` + `{"data":{"sessionId":...}}` |
| unknown `configId`, unoffered value | `-32602` |
| unknown method | `-32601`, naming the method |
| unreadable frame | `-32700` |
| agent failed | `-32000`, carrying the agent's own first lines |
| prompt sent to a session with an active turn | `-32000`, `"session already has an active prompt"`, `data.code=session_busy` |

A client distinguishes a stale session from its own mistake by those codes alone.

### Protocol edges, measured

| Probe | Result |
| --- | --- |
| client asks for `protocolVersion: 2` | answers v1 — spec-correct: the client continues if it supports v1 |
| `initialize` with no `protocolVersion` | answers v1 |
| integer id `424242` | echoed bare |
| string id `"abc"` | echoed **quoted** (this was a real bug: unquoted made the frame invalid JSON) |
| blank line | ignored |
| double `initialize` | accepted; existing sessions survive |
| two `session/new` | `sess_1`, `sess_2` — distinct and monotonic |
| stderr during a session | **0 lines**. The transport is clean; diagnostics go to the client as errors |
| `stdin` closes | exits 0 |

One known wrinkle: a JSON-RPC **batch array** is not unpacked — it is read as one
frame, so the first element is served and the rest are not. ACP does not use
batches over stdio, and no client observed has sent one. Documented rather than
hidden.

---

## 2. Infra fit

### Dependencies

`#!/bin/sh` plus `awk`, `sed`, `grep`, `curl`, `od`, `head`, `tail`, `cat`. No
Node, no Python, no jq, no SDK. Verified running under **dash**, not just bash.

That is the whole reason this works where heavier bridges do not: it is a shell
script and an awk script, so a machine that can run `terat` can serve ACP.

### Configuration without a writable disk

```sh
docker run -e TERAT_URL=https://api.example.com/v1 \
           -e TERAT_KEY=sk-... \
           -e TERAT_MODEL=some-model \
           image terat acp
```

`TERAT_URL`, `TERAT_KEY`, `TERAT_MODEL` win over the settings file, so a fresh
image with no writable home and no `terat set` is configured. Measured cases:

| Environment | Result |
| --- | --- |
| `HOME` read-only (`chmod 500`), env-only config | `end_turn`, answers |
| `HOME` unset entirely (`env -u HOME`) | answers |
| normal laptop, `~/.config/terat/settings` | answers |

A key supplied by environment lands in the *generated* agent config under
`$TMPDIR`, never in a file terat wrote.

### Lifecycle

| Property | Measured |
| --- | --- |
| exits when stdin closes | yes, code 0 |
| active turns when stdin closes | cancelled, their mux sessions destroyed; no orphan `terat-*` sessions |
| leaves temp files behind | no (`mktemp -d`, removed by `trap` on EXIT/INT/TERM) |
| writes to stderr | no |
| survives a malformed frame | yes, replies `-32700` and continues |
| concurrent sessions in one process | yes, one active turn per session; different sessions overlap |

### Concurrency, cancellation and workspaces

The main loop parses and dispatches; each accepted `session/prompt` starts a
background turn with its own request id, so turns in different sessions overlap.
The turn worker does not read stdin. `test/check.sh` proves overlap with a
barrier both agents must observe, and checks that each reply carries the right
id and session id.

Consequences an infra user must plan for:

- **One turn per session.** A second prompt to the same session while it is busy
  returns `-32000 "session already has an active prompt"` with
  `data.code=session_busy` and leaves the active task alone. A client that wants
  to overlap two questions in one session needs two sessions (or two processes);
  a retry with the same `_meta.terat.idempotencyKey` waits for the active task.
- **Cancel is per session.** With `sess_1` and `sess_2` both active, a
  `session/cancel` naming `sess_2` ends only `sess_2` with
  `stopReason: "cancelled"`; `sess_1` finishes normally. The per-turn mux name is
  `terat-<sessionId>-<turn>`, so cleanup cannot kill the wrong turn.
- **Closing stdin cancels in-flight turns.** A piped client must keep stdin open
  until the responses it needs have arrived. The `terat acp` process kills active
  turns and removes their mux sessions on EOF, INT and TERM; no orphan `terat-*`
  tmux or Rex sessions are left behind.
- **Turn limits and muxes.** `TERAT_TURN_TIMEOUT` (or `turn_timeout`) bounds a
  turn and returns an ACP error after killing it. `mux` / `TERAT_MUX` selects
  `direct` (default background child), `tmux`, or `rex`; each backend is covered
  by the same fake-agent tests in `test/check.sh`.
- **Workspaces.** `workspace_mode=worktree` allocates a Git worktree per session
  under `TERAT_WORKTREE_ROOT` with branch `terat/<sessionId>`, runs there, and
  reports `_meta.terat.workspace` / `workspaceMode`. A non-Git cwd or a failed
  `git worktree add` falls back to cwd with `workspaceMode: "cwd"` and no
  half-created worktree. Worktrees and branches remain by default;
  `TERAT_WORKTREE_KEEP=0` removes them on exit.
- **Chaining is client-side.** terat has no pipeline store or cross-host
  routing; each host runs its own `terat acp`. The turn's final
  `agent_message_chunk` is emitted before its response, so a client can match
  the response id, read the chunk, and pass that text into a later session's
  prompt. A session keeps its workspace, thread, agent, and model across
  sequential prompts; a different session starts with an empty thread and
  consumes earlier artifacts through `resource_link` attachments. A
  cancelled/timed-out turn's agent is killed before the response and leaves no
  answer in that thread, and the session accepts later prompts. `test/check.sh`
  drives this chain with a fake agent across all three mux backends.

### Agent selection at runtime

`configOptions` carries two selectors:

```jsonc
{"type":"select","id":"model",   "category":"model",   "name":"Model", ...}
{"type":"select","id":"_agent",  "category":"_agent",  "name":"Agent", ...}
```

`_agent` uses the spec's reserved `_` prefix for extensions, so it travels as
ordinary config: a client that renders config options shows it without knowing
terat exists. A client that ignores unknown categories still gets a working
session on the saved agent.

Verified: one process, `pi` answers, client switches, `opencode` answers — both
`end_turn`. So a dev can compare two harnesses on one question without restarting
anything.

The model list behind that selector is fetched once per ACP process per endpoint
and reused for every `session/new`, and the request carries the configured key
(an authenticated router used to answer 401, leaving the picker with only the
saved model). The selector merges the fetched models with the current model
without dropping or corrupting either side. `TERAT_URL`, `TERAT_KEY` and
`TERAT_MODEL` override the settings file in ACP as they do in one-shot mode.

### Adding an agent (the OSS path)

Three edits, no ACP work, because the bridge asks `terat` rather than knowing any
harness:

```sh
agents='pi claude codex opencode grok dsh newthing'   # 1. the list
newthing) echo 'newthing --prompt {}' ;;              # 2. how to ask it
newthing) echo Newthing ;;                            # 3. display name
```

An unknown agent now receives configuration through `TERAT_URL`, `TERAT_KEY`,
`TERAT_MODEL` and `OPENAI_BASE_URL`/`OPENAI_API_KEY`. Before that fallback existed
a contributed agent ran and **silently ignored every setting** — the worst way to
be misconfigured.

`TERAT_CMD` is *not* the way to add an agent: it bypasses the agent table and the
config switch entirely. It is for testing a command.

---

## Scorecard

| Question | Answer |
| --- | --- |
| Passes the official TCK? | **68 pass** on the recorded run; the 1 fail was MCP, now fixed but not re-run against the kit |
| Implements the core protocol? | **yes** — initialize, session/new, prompt, cancel, config, modes |
| Honest about what it refuses? | **yes** — refused methods return `-32601`, not silence |
| Spec-correct error codes? | **yes**, all seven in use, measured |
| Runs on a bare box? | **yes** — `sh` + `awk`, no interpreter |
| Configurable with no writable disk? | **yes** — three env vars |
| Concurrent turns? | **yes per session** — different sessions overlap; a busy session gets `-32000` with `data.code=session_busy`; one active task per session |
| Session persistence? | **task records only** — sessions/tasks/state files persist on disk, but no `loadSession`/resume API |
| MCP client? | **no** — the agent's own MCP config applies |

**Verdict on compatibility:** compatible with the protocol it claims, and
deliberately incompatible with the parts it cannot honestly serve. The one gap a
client cannot work around is MCP; everything else is either implemented or
explicitly refused.

**Verdict on infra flexibility:** it is a better fit for a multi-session flow
than the earlier serial bridge: independent sessions overlap, cancel is isolated,
and optional tmux/Rex muxes and per-session worktrees make turn lifecycle and
workspace isolation explicit. It is still not a multi-tenant server (no
authentication, persistent sessions or permission surface); add those with a
supervisor or an ACP client that provides them.

---

## Reproducing this

```sh
# conformance
uvx --from git+https://github.com/agentclientprotocol/acp-tck@v0.5.0 \
  acp-tck -- sh terat acp

# the suite (stages tracked files only; a developer checkout may hold
# gitignored reference clones that break cp -R on a second run)
sh test/check.sh
```

`terat` is one file. The ACP bridge, turn workers and mux helpers are embedded
rather than shipped beside it, and its JSON helper is embedded too.
