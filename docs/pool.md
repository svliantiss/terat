# Pool as a client for terat

[`poolsideai/pool`](https://github.com/poolsideai/pool) is ACP on both sides: it
serves as an ACP *server* (`pool acp`) for editors, and acts as an ACP *client*
(`pool --agent-server <name>`) that drives another agent. The second direction is
the interesting one, because it means **terat can be Pool's agent**.

This page records what was measured against the real binary — `v1.0.16`,
`darwin-arm64`, the 47 MB release asset — not against the README. The repository
itself is only `README.md`, `CHANGELOG.md`, `LICENSE.md` and `third_party`; there
is no source to read, and no npm or Homebrew package. The tarball is the only way
in.

## It works, and the registration is three lines

```yaml
# ~/.config/poolside/settings.yaml
pool:
  default_agent_server: terat
agent_servers:
  terat:
    command: /Users/you/.local/bin/terat
    args:
      - acp
```

Then `pool --agent-server terat`, or just `pool` once it is the default. Measured
by tee-ing every frame Pool sent through `terat acp` and watching a turn complete:

| Frame Pool sends | terat |
| --- | --- |
| `initialize` with `clientInfo{name:"pool",version}` and `clientCapabilities.fs{readTextFile,writeTextFile}` | answers, protocol v1 |
| `session/new` with `cwd` and `mcpServers` | `sess_1` + selectors |
| `session/prompt` with a text block | `user_message_chunk`, `agent_message_chunk`, `end_turn` |

Three methods for a whole turn. Pool's other three (`session/set_mode`,
`session/set_config_option`, `session/cancel`) are also served by terat, so
nothing in the interactive path is refused.

Two traps, both measured:

**The `command` must be found on Pool's `PATH`.** With `command: "terat"` it
fails `exec: "terat": executable file not found in $PATH` — the same GUI-`PATH`
problem fixed in terat (`3f16ae8`), but here it is Pool doing the lookup. Use an
absolute path.

**`-s <name>` works alone; `-s <name> exec` does not.** Both `-s terat` and
`--agent-server terat` start the TUI correctly. Put a subcommand after them and
the name is parsed as the command instead: `pool -s terat exec -p "..."` fails with
`unknown command "terat" for "pool"`. This matters only because `exec` is the mode
you would reach for first, and it is the one that cannot take an agent server at
all — see below.

## `pool exec` cannot use terat

This is the part worth stating plainly, because the README puts all three modes
side by side and they are not interchangeable.

`pool exec` has **no agent-server option at all**. Its flags are `-p`, `-f`,
`-o/--output`, `-d`, `--sandbox`, `--unsafe-auto-allow`, `--verbose`,
`--continue` and `--api-url` — nothing that selects an ACP server. Run with an
agent server configured, it ignores it and fails with:

```
API URL not configured. Run pool login to authenticate: unable to resolve api url from environment or global user settings files
```

So `exec` is Pool's own agent against Poolside's API, or a standalone
OpenAI-compatible endpoint via `POOLSIDE_API_KEY` /
`POOLSIDE_STANDALONE_BASE_URL` / `POOLSIDE_STANDALONE_MODEL`. It is not a way to
run terat non-interactively.

**What to use instead.** For a script that drives terat, `terat` itself already is
that interface — [`docs/automation.md`](automation.md). For a headless *ACP*
client rather than Pool's agent loop, [`docs/acp-cli.md`](acp-cli.md). Pool's
value here is the interactive TUI on top of terat, not automation.

## What Pool expects that terat does not provide

Pool is a richer client than terat is an agent, so some of its features are dead
ends. Read from the binary's own strings and from what the README claims:

| Pool feature | Against terat |
| --- | --- |
| `session/list`, `session/load` (its "session persistence") | refused `-32601` — no session store |
| Mid-turn steering (`poolside/session_steer`) | no — turns are serial and atomic |
| Approval modes: Accept edits, Auto, Allow all | no — `session/request_permission` is never sent, so nothing is ever approved or refused |
| `session/set_config_option` on startup, persisted in `settings.yaml` | works — terat serves model and `_agent` |
| Slash commands advertised to the client | no — terat advertises none |
| Subagents via another ACP server | not applicable — that is Pool's own agent |
| `fs.readTextFile` / `writeTextFile` capabilities | ignored — terat never calls back into the client |

The approval row is the one to understand before trusting a Pool run: Pool will
show its approval UI and it will never fire, because terat has no tool calls to
approve. A prompt through Pool is one subprocess call to your configured CLI agent
and one text answer back. Nothing is sandboxed, steered, or interrupted by Pool —
its `Ctrl+C` becomes a `session/cancel`, which terat honours — measured, by sending
`Ctrl+C` mid-turn to a deliberately slow agent and reading `session/cancel` off the
wire.

## Verdict

Pool works as an *interactive* front end for terat — a TUI with session names on
top of the six methods terat serves — and it is the only GUI-shaped client
confirmed working here, because Zed is not installed on this machine and its
results were emulated rather than driven. Point Pool at terat and the pair works
end to end. Do not expect Pool's persistence, steering or approval flow to do
anything, and do not reach for `pool exec` to run terat in CI.

## Related

- [`docs/editors.md`](editors.md) — the same pairing from Zed, plus file mentions
- [`docs/acp-cli.md`](acp-cli.md) — a headless client that does call terat
- [`docs/automation.md`](automation.md) — exit codes, serial turns, what a script
  can rely on
