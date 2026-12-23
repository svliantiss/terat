# Automating a flow over ACP

For a program driving terat, not a person typing at it. Every command and number
below was run on this machine; where something is not supported it says so rather
than leaving it to be discovered.

## One task without ACP: `terat exec`

When a swarm worker only needs one answer and no continuing session, use the
headless one-shot form:

```sh
terat exec 'question'
terat exec --json --agent pi -C /repo 'question'
terat exec --model some/model 'question'
```

It runs the normal one-shot harness with no UI, spinner, label or ask-mode
history; the answer is the only thing on stdout (stderr carries diagnostics).
Exit status is 0 on success and nonzero on failure. `--json` prints NDJSON events
(`run.started`, then `run.completed` with `answer`, or `run.failed` with
`exit_code`) for a driver to branch on. `--schema` is not implemented; validate
structured data in the driver. Use ACP (`terat acp`) when you need concurrent
sessions, task ids, idempotent retries or worktrees; `exec` is the lightweight
one-task path.

## Does the protocol need fixing first? No.

Two bugs were found by an app doing exactly this, and both were fixed in terat
(`3f16ae8`) rather than worked around in the client:

- a method name written `session\/new` (legal JSON, and what Foundation emits by
  default) used to return `-32601`. It is unescaped now, so a client needs no
  `JSONSerialization` flags.
- an agent installed in `~/.local/bin` was invisible under a launchd `PATH`, and
  the first turn failed with "pi is not installed" on a machine where pi existed.
  terat now appends `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin` when
  the agent is otherwise not found, and an explicit `PATH` still wins.

Both bugs only bite automation. A person's shell has the right `PATH`, and no
person types `\/`. That is the whole reason this document exists.

## The shape that works

One `terat acp` process per **flow**, not per question, and not one per app.
Within it: one session per step, or one session reused. Sessions can be
sequential, or several can be in flight at once.

```
spawn terat acp
  initialize          → protocol v1
  session/new  (cwd)  → sess_1
  session/prompt      → notifications … stopReason
  session/prompt      → notifications … stopReason      (same session: has history)
  close stdin         → exit 0, after active turns are cancelled
```

Turn 2 in the same session receives turn 1's exchange in its prompt. Turn 1's
answer is in the history section, so a flow can build on it without resending
it. A different session has its own empty thread; there the client extracts
turn 1's answer and includes it in the next prompt (below). Keep stdin open
until the replies you need have arrived: closing it cancels any turn still
running.

## Chaining two sessions

The pipeline is client code. terat has no routing or orchestration logic, and
there is no machine-to-machine routing inside it: each host runs its own
`terat acp` and the client connects to each host. One client loop, local or
remote, looks like this:

```
initialize
s1 = session/new {cwd: hostA/repo}          # capture _meta.terat.workspace
    set_config_option(s1, _agent/model)     # optional, per session
id1 = session/prompt(s1, "review the change")
    collect agent_message_chunk(s1) until response(id1)
    end_turn -> answer1 is that chunk's text
    cancelled -> stop; error -> stop or retry as the flow decides
s2 = session/new {cwd: hostB/repo, mcpServers: [...]}
id2 = session/prompt(s2, [
         {type:"text", text:"Address this review:\n" + answer1},
         {type:"resource_link", uri:"file://" + workspace1 + "/review.md"}
      ])
    collect agent_message_chunk(s2) until response(id2)
```

Rules that matter when building the loop:

- **Match responses by `id`; collect chunks by `sessionId`.** `session/update`
  notifications carry the session id and no request id. A successful turn emits
  its one `agent_message_chunk` *before* the response with the matching id, so
  waiting for the response also guarantees the answer text is present.
- **Pass the answer as text, JSON-escaped.** Use the content of the final
  `agent_message_chunk` and put it in the next prompt's `text` block. Multi-line
  and large prompts are carried in the request/runner files, not shell
  arguments, so quoting and backend muxes do not mangle them.
- **Sessions are independent.** Prompting `s1` again later keeps its workspace,
  thread, agent, and model; a second prompt to the same session must wait for
  the first response (the busy session is refused with `-32000` and
  `data.code=session_busy`; retry with the same `_meta.terat.idempotencyKey` to wait
  for the active task). Another session can run concurrently.
- **Carry artifacts explicitly.** A file written by stage 1 is not magically in
  stage 2's thread or worktree. Attach it with a `resource_link` whose `uri` is
  an absolute local `file://` path (use the workspace reported for `s1`), or
  include its content in the text. MCP servers are attached at session creation
  and apply to that session's prompts.
- **Cancellation and failure are per turn.** `session/cancel` returns
  `stopReason: "cancelled"`; a failed agent or timeout returns a JSON-RPC
  error (no `stopReason`). The next prompt to the same session is accepted, and
  other sessions keep running. A cancelled/timed-out agent is killed and does
  not append an answer to the thread.
- **One `terat acp` per host.** Nothing in terat forwards a prompt to another
  machine; a client that wants host A's answer to drive host B opens a second
  process there and sends the text itself.

`test/check.sh` contains a fake-agent client loop over a FIFO that performs
this chain (including the attachment, a same-session follow-up, cancel, and a
failed turn) for `direct`, `tmux`, and `rex`.

## The limit that decides your architecture

**Each session runs one turn at a time, and turns run in the background.** A
prompt to a *different* session starts immediately; a prompt to the *same*
session while its turn is active is refused rather than queued:

| Sent | Result |
| --- | --- |
| two `session/new`, then prompts to both | both `end_turn`; the two agents are in flight at once (`test/check.sh` checks this with a barrier) |
| a second prompt to a busy session | JSON-RPC error `-32000 "session already has an active prompt"` with `data.code=session_busy`; the active turn is undisturbed |
| `session/cancel` naming one session | only that session's turn ends `stopReason: "cancelled"`; another session's turn continues |
| close stdin while a turn is active | active turns are cancelled and their mux sessions are destroyed |

A client that sends work to different sessions can use one process; a client
that must overlap two questions in the same session needs two sessions or two
processes. `TERAT_TURN_TIMEOUT` puts a deadline on a turn, and `mux` /
`TERAT_MUX` selects `direct` (default), `tmux`, or `rex` for the per-turn
process. The mux session name is `terat-<sessionId>-<turn>`, so cancel and
cleanup are isolated per turn.

`workspace_mode=worktree` (`TERAT_WORKSPACE_MODE=worktree`) makes each
`session/new` allocate a Git worktree under `TERAT_WORKTREE_ROOT` (default
`~/.local/state/terat/worktrees`) with branch `terat/<sessionId>`, and the
worker runs there. The actual path is returned in
`_meta.terat.workspace` with `_meta.terat.workspaceMode`; a non-Git cwd or a
failed worktree creation falls back to `cwd` and reports that. Worktrees are
kept by default; `TERAT_WORKTREE_KEEP=0` removes them (and their branches) on
exit.

## No streaming: the answer arrives in one chunk

This matters for anything that shows progress. terat reads the agent to
completion and then emits a single `agent_message_chunk`. A stub that prints
`one`, waits, `two`, then `three` arrives like this:

```
0.08s  user_message_chunk   "A"
2.35s  agent_message_chunk  "one\ntwo\nthree"
2.35s  stopReason=end_turn
```

So a progress bar cannot be driven from `session/update`. Use a spinner of your
own and treat the turn as atomic. There is no `tool_call` or `plan` notification
mid-turn either.

## Gating on failure

A failed step is a JSON-RPC **error**, not a short answer:

```json
{"jsonrpc":"2.0","id":3,"error":{"code":-32000,
 "message":"terat: no answer (the harness exited 3)"}}
```

- the agent's own exit status is carried in that message;
- an agent that exits 0 and prints nothing is also `-32000` ("printed nothing"),
  so silence is never mistaken for an empty success;
- the process **survives** a failed turn and accepts further sessions, so one bad
  step need not kill the flow — you choose.

A client that waits for `stopReason` and ignores `error` will hang on every
failure, because a failed turn sends no `stopReason`.

## Identifier discipline

Replies carry the id you sent. Notifications (`session/update`, no `id`) interleave
with them, and the reply to `set_config_option` is not the reply to the prompt:

- match on `id`, never on order;
- collect text from `session/update` where
  `update.sessionUpdate == "agent_message_chunk"`;
- the `session/prompt` reply only says *why* the turn stopped.

Integer and string ids are both echoed with their type intact, so either works.

## Environment, for a process with no shell

| Needs | Notes |
| --- | --- |
| `PATH` | include `~/.local/bin`; terat also tries it now, but do not rely on that |
| `HOME` | a writable one keeps the thread; without it turns still answer |
| `TERAT_URL`, `TERAT_KEY`, `TERAT_MODEL` | config with no settings file |
| `TERAT_CMD` | override the agent command outright — how flows substitute fixtures |
| `TERAT_THREAD` | the conversation file; set it per flow to isolate runs |
| `TERAT_MUX`, `TERAT_TURN_TIMEOUT` | per-turn mux backend (`direct`, `tmux`, `rex`) and deadline in seconds |
| `TERAT_WORKSPACE_MODE`, `TERAT_WORKTREE_ROOT`, `TERAT_WORKTREE_KEEP` | per-session Git worktrees and whether to keep them |

Measured: it handshakes under a bare `env -i`, needing no Node, Python or SDK.

## Working recipes

Sequential flow, one session, failure stops it:

```sh
#!/bin/sh
set -e
out=$(terat 'summarise the failing tests')
terat "given this, which is one flake? $out"
```

Independent steps in parallel — separate processes, each with its own thread:

```sh
for svc in api web db; do
  TERAT_THREAD=/tmp/flow.$svc terat "audit $svc" > "$svc.md" &
done
wait
```

Each parallel step needs its own `TERAT_THREAD`; sharing one file interleaves the
records, measured by running three at once and reading what landed. In ACP, one
process can carry several sessions; each gets its own temporary thread file, and
prompts to different sessions run concurrently.

From an app, in ACP rather than the CLI, use one process per flow and one session
per step.

## What it cannot do

| Wanted | Status |
| --- | --- |
| stream tokens as they are generated | no — one chunk at the end |
| run several sessions concurrently in one process | yes — one active turn per session; prompts to different sessions overlap |
| run two turns at once in the same session | no — `-32000` with `data.code=session_busy`; retry with the same `_meta.terat.idempotencyKey` waits for the active task |
| resume a session in a new process | no — no `session/load`; task records/state persist on disk, and stale in-progress tasks are marked `failed` with `error_code=interrupted` |
| accept an image-only prompt | no — `-32602 "no text content in prompt"` |
| raise a permission request | no — `session/request_permission` is not implemented |
| connect MCP servers named by the client | partial — `pi` and `claude`; the others warn |

`session/load` being absent is the one that shapes a long-running flow: a flow
that spans processes must carry its own state, because the conversation lives in
`TERAT_THREAD` on disk, not in the protocol.

See also `docs/acp-compatibility.md` for the conformance numbers and the full
list of refused methods.
