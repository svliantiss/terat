# Headless clients: acp-cli

[`motosan-dev/acp-cli`](https://github.com/motosan-dev/acp-cli) is a Rust CLI
*client* for ACP — the mirror image of terat, which is an *agent*. It is the
thing that would drive terat in a script, so it is worth checking terat against
it rather than the other way round.

Read from the source at `main`, not from the vendored binary: it is not on
crates.io and its releases carry no prebuilt assets, so `cargo install acp-cli`
from the README does not work today, and nothing here was run against the compiled
client. What follows was measured by replaying the exact frames its source sends.

## Its agent list, verified

It ships a registry of 17 agents. Five go through npm adapters, twelve are native:

| | |
| --- | --- |
| npm adapters | `claude` (`@agentclientprotocol/claude-agent-acp`), `codex` (`@zed-industries/codex-acp`), `pi` (`pi-acp`), `kilocode`, `opencode` |
| native | `gemini --acp`, `copilot --acp --stdio`, `cursor-agent acp`, `goose acp`, `kiro-cli-chat acp`, `openclaw acp`, `kimi acp`, `qwen --acp`, `qodercli --acp`, `iflow --experimental-acp`, `droid exec --output-format acp`, `traecli acp serve` |

Two things that list does not show, both from `src/agent/registry.rs`:

**Resolution is overrides → registry → raw command.** A name that matches nothing
is executed as written, so `acp-cli terat "..."` would already try to run `terat`
with no arguments — which fails, because terat without `acp` is the CLI, not the
bridge. Register it explicitly instead.

**Which means terat is a config entry, not a patch.** There is no need to be in
anyone's registry:

```json
{
  "default_agent": "terat",
  "agents": {
    "terat": { "command": "/Users/you/.local/bin/terat", "args": ["acp"] }
  }
}
```

Being an override also means `acp-cli terat` cannot be shadowed by a future
registry entry of the same name.

## It calls exactly what terat serves

Enumerated from its source — six methods, the same six:

```
initialize  ·  session/new  ·  session/prompt  ·  session/cancel
session/set_mode  ·  session/set_session_config_option
```

That is the useful part of the comparison: a client written against the reference
SDK, aimed at 17 agents, needs no `fs/*`, no `terminal/*`, no
`session/request_permission`, no session store. **Its session persistence is its
own** — it writes a `SessionRecord` with the ACP session id to disk and never
calls `session/load`, so terat's missing session store costs it nothing. That is
the single biggest reason this pairing works.

It also reads text only from `AgentMessageChunk`, as terat sends it. A client that
needed `tool_call` streaming or token deltas would be disappointed.

## One interop bug, now fixed both ways

The spec method is `session/set_config_option` — the Rust SDK serialises
`SetSessionConfigOptionRequest` to it, and terat implemented it. acp-cli calls the
SDK method by a different name and sends:

```
session/set_session_config_option
```

so selecting an agent through it returned `-32601 method not found` while the
same request spelled the spec way worked. terat now serves both spellings
(reopening either would be silly; the request is identical), and a claim pins the
non-spec one because that is the one that broke:

| Frame | Before | After |
| --- | --- | --- |
| `session/set_config_option` | works | works |
| `session/set_session_config_option` | `-32601` | `currentValue` moves |

Replay of acp-cli's whole sequence — initialize, new, config, mode, prompt,
cancel — now returns a session, the selector, `ask`, the text chunk, `end_turn`.

## What a script would do with it

```sh
acp-cli terat -s audit "list the failing tests"
acp-cli terat -s audit "now write the smallest patch for the first one"
```

Two prompts against a named session; wait for each reply, because a second
prompt to a busy session is refused with `-32000`. The flags worth knowing for
terat specifically:

- `--format quiet` prints only the final text — the closest match to
  `terat 'question'`;
- `-f prompt.md` reads the question from a file, which is how a playbook lives;
- `--timeout` matters because a slow turn holds that session (other sessions
  can proceed); set `TERAT_TURN_TIMEOUT` as a server-side deadline too;
- `--approve-all` is inert: terat never sends `session/request_permission`, so
  nothing is ever asked or refused by the bridge. A harness's own non-interactive
  refusal (for example fast-acp's approval block) is not turned into approval.

## If it is not usable yet

Until `acp-cli` ships a binary or lands on crates.io, the same flow has no
dependency on it:

```sh
terat 'list the failing tests'
terat "given this, which is one flake? $(terat 'list the failing tests')"
```

See [`docs/automation.md`](automation.md) for the exit codes that make this safe
under `set -e`.

## Related

- [`docs/editors.md`](editors.md) — the GUI side (Zed), including file mentions
- [`docs/acp-compatibility.md`](acp-compatibility.md) — conformance numbers
