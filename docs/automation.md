# Automating a flow over ACP

For a program driving terat, not a person typing at it. Every command and number
below was run on this machine; where something is not supported it says so rather
than leaving it to be discovered.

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
Within it: one session per step, or one session reused, sequentially.

```
spawn terat acp
  initialize          → protocol v1
  session/new  (cwd)  → sess_1
  session/prompt      → notifications … stopReason
  session/prompt      → notifications … stopReason      (same session: has history)
  close stdin         → exit 0
```

Measured: two turns in one session take 2.30 s and 4.60 s of wall clock in
sequence, and turn 2 receives turn 1's exchange in its prompt. Turn 1's answer is
in the history section, so a flow can build on it without resending it.

## The limit that decides your architecture

**Turns are serial, and they do not run in the background.** A second
`session/prompt` sent while one is in flight is not rejected — it is serviced
after the first, so it looks like a hang in the second session:

| Sent | Result |
| --- | --- |
| two `session/new`, then two prompts | both `end_turn`, but strictly in order (2 s then 4 s) |
| prompt, then `session/cancel` 0.4 s later | `stopReason: "cancelled"` at 0.59 s |

So **concurrency is one process per concurrent step**, not one process with many
sessions in flight. The prompt that blocks is the one that costs you minutes.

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

Measured: it handshakes under a bare `env -i`, needing no Node, Python or SDK.

## Working recipes

Sequential flow, one session, failure stops it:

```sh
#!/bin/sh
set -e
out=$(terat 'summarise the failing tests')
terat "given this, which is one flake? $out"
```

Independent steps in parallel — separate processes, since turns are serial:

```sh
for svc in api web db; do
  TERAT_THREAD=/tmp/flow.$svc terat "audit $svc" > "$svc.md" &
done
wait
```

Each parallel step needs its own `TERAT_THREAD`; sharing one file interleaves the
records, measured by running three at once and reading what landed.

From an app, in ACP rather than the CLI, use one process per flow and one session
per step.

## What it cannot do

| Wanted | Status |
| --- | --- |
| stream tokens as they are generated | no — one chunk at the end |
| run several sessions concurrently in one process | no — serial turns |
| resume a session in a new process | no — no session store (`session/load` is `-32601`) |
| accept an image-only prompt | no — `-32602 "no text content in prompt"` |
| raise a permission request | no — `session/request_permission` is not implemented |
| connect MCP servers named by the client | no — accepted and ignored |

`session/load` being absent is the one that shapes a long-running flow: a flow
that spans processes must carry its own state, because the conversation lives in
`TERAT_THREAD` on disk, not in the protocol.

See also `docs/acp-compatibility.md` for the conformance numbers and the full
list of refused methods.
