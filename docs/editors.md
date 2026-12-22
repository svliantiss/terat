# Zed and other ACP editors

How to point an ACP client at terat, what the client may assume, and the two
things that are silently dropped. Measured against the Zed `agent_servers` shape
on this machine (`zed` itself is not installed here, so the client side was
emulated with the same spawn cwd and environment map Zed uses).

## Register it

Zed → Command Palette → `zed: open settings`, then:

```jsonc
{
    "agent_servers": {
        "terat": {
            "command": "/Users/you/.local/bin/terat",
            "args": ["acp"],
            "env": {},
            "cwd": "/the/project/you/want/asked/about"
        }
    }
}
```

Then Command Palette → open the agent panel → **External Agent** → `terat`.

Both forms of the entry work: `"command": "terat"` with the binary on `PATH`, or
an absolute path. Prefer the absolute path — a GUI app does not inherit your
shell's `PATH`, which is the failure mode below.

`cwd` is not decoration: it is the only thing that tells terat what `#folder`
and `Where:` refer to, and `session/new` is refused with `-32602` without it.

## The two failure modes worth knowing

**A GUI app does not inherit your `PATH`.** Measured: spawned with a launchd-style
`PATH=/usr/bin:/bin:/usr/sbin:/sbin`, terat is not found at all; and when it *was*
found, it handshook, created a session, and then failed the first turn with
`pi is not installed` on a machine where pi existed. That bug is fixed
(`3f16ae8`): the agent lookup now also tries `~/.local/bin`, `/opt/homebrew/bin`
and `/usr/local/bin`, and an explicit `PATH` still wins. The fix means a client
need not construct a `PATH`; it does not mean `cwd` can be omitted.

**A relative `command` path fails.** `".local/bin/terat"` is resolved against the
project, not `$HOME`, and gives `No such file or directory`. Use an absolute path
or a wrapper that `cd`s to the repo first.

A wrapper is worth it while iterating, because it pins the binary, the config and
the working directory in one place and stops the editor launching a stale installed
copy:

```sh
#!/bin/sh
set -eu
exec "$HOME/.local/bin/terat" acp
```

## What terat does not do, unlike a full agent

Interaction with Zed is read-only in one direction: **terat never calls back into
the client.** `clientCapabilities` is ignored entirely — grepping the source finds
no reference to it. So, compared to the VT Code / claude-code-acp bridges:

| Client-side capability | terat |
| --- | --- |
| `fs/read_text_file` | no — a mention is read from disk by terat, not proxied |
| `fs/write_text_file` | no |
| `session/request_permission` | no — nothing is ever asked, so nothing is ever refused |
| `terminal/*` | no — commands run inside the agent, never via the editor |
| plan / `tool_call` updates | no — one text chunk per turn |
| MCP servers named by the client | accepted and ignored |

That is a deliberate trade, not an omission: terat's turn is one subprocess call
whose output is text. A client wanting plan visualisation, permission prompts or
`@file` proxying should be given `opencode acp`, `claude-agent-acp` or
`codex-acp`, all of which implement those callbacks.

## File mentions: `@src/lib.rs` in the editor

Zed sends a mention as a `resource_link` content block, not as text. terat read
only `text` blocks, so the mention vanished with no error — the prompt still had
text, and the agent answered as though the file had never been named. That is
fixed: a `resource_link` whose `uri` is a local file now becomes an
`@file` argument, which is how terat attaches, and the agent receives the file's
**contents** rather than its name:

```
Attached files:
File: /tmp/atlink/app.rs
MAGIC_MARKER_12345
```

Only `file:` URIs attach. A `zed://` or `http://` link is skipped rather than
handed over as a path the agent would fail to open.

Still true, and worth knowing:

- an image **with** text is dropped, while an image **alone** is refused with
  `-32602 no text content in prompt`;
- there is no `fs/read_text_file` proxy, so a mention is read from disk by terat,
  not served by the editor, and a file the process cannot read is not attached.

## Validate before blaming the editor

A launch failure is almost always terat's, and it is visible in one command:

```sh
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' | terat acp
```

A single JSON reply means the bridge is healthy and the editor config is the
problem. Measured under an emulated Zed spawn (own `env`, own `cwd`, wrapper):

| Step | Result |
| --- | --- |
| `initialize` | `agentInfo.name == "terat"`, protocol v1 |
| `session/new` | `sess_1` |
| `session/prompt` | `stopReason: end_turn` |

Also measured: `cwd=/` does **not** litter the filesystem — terat creates no
workspace directory in `/`, unlike the `Failed to create workspace at /.vtcode`
failure VT Code documents. With no writable `HOME` it still answers.

One thing a client must do that is easy to get wrong: **do not wait for the answer
in the `session/prompt` reply.** Text arrives as `session/update` notifications
with `sessionUpdate == "agent_message_chunk"`; the reply only carries
`stopReason`. A client that reads only the reply shows an empty answer and an
`end_turn`.

## Related

- [`docs/automation.md`](automation.md) — the same protocol for a script:
  per-session turns, no streaming, error gating
- [`docs/acp-compatibility.md`](acp-compatibility.md) — the conformance numbers
  and the full list of methods terat refuses
