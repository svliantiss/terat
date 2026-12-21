# Using svlbox as a remote endpoint

This is the concrete setup for the AI box `svlbox` (SSH alias `svlbox`,
hostname `svlbox.abslm.nl`). It separates two things that are both called
"endpoint" in terat:

* **the model endpoint** — `url`, `key`, and `model` in
  `~/.config/terat/settings`, sent to an agent such as fast-acp or pi;
* **the agent host** — the machine where the agent, its shell commands, and the
  files it reads actually run.

`svlbox` is already an agent host. It is **not** currently a model server: on
2026-12-21 it had terat, fast-acp, and pi installed, its own settings file with
an endpoint and key, and no OpenAI-compatible server listening. The rest of
this page is what works against that box today, with the exact paths the
repository actually ships.

## What was observed on the box

Checked with `ssh -G svlbox` and read-only commands over SSH on 2026-12-21:

| item | observation |
| --- | --- |
| SSH | `ssh -G svlbox` resolves to hostname `svlbox.abslm.nl`, user `svlbox`, port 22; the alias uses a `ProxyCommand` |
| OS / machine | Ubuntu 24.04.5, Linux 6.1 x86_64, 8 CPUs, 31 GiB RAM, no NVIDIA GPU visible |
| installed | `/usr/local/bin/terat` (1.0.0), `/usr/local/bin/fast-acp`, `/usr/local/bin/pi`, `zsh`, `tmux`, `curl` |
| remote settings | `/home/svlbox/.config/terat/settings` exists and has agent, url, key, model; the key was not read out or copied |
| listening TCP | SSH on 22 and a `wstunnel` server on 8080 restricted to `127.0.0.1:22` |
| port 8080 | HTTP GET returned `400 Invalid protocol request`: it is the SSH tunnel, not an AI API |
| model server | no Ollama, vLLM, llama-server, or other model API was observed on the box |

The remote box is a container (`/sbin/docker-init` as PID 1) with an
entrypoint; the `wstunnel` process is how SSH is reached through the proxy.
The SSH alias is the only supported entry point used below.

## 1. Run terat on svlbox (remote workspace)

This is the shortest correct setup when you want the terminal interaction
locally and the agent, tools, and files on `svlbox`. It is the model described
in the README's SSH section: the agent runs where terat runs.

```sh
ssh svlbox
cd /path/to/checkout/on/svlbox
terat 'why did the build fail?'
```

One-shot without an interactive shell:

```sh
ssh svlbox 'terat "why did the build fail?"'
```

The question can also arrive on stdin; without a prompt argument terat reads
the first line as the question and the rest as context:

```sh
printf '%s\n' 'summarise /var/log/app.log' | ssh -T svlbox -- terat --
```

This uses svlbox's own settings, key, agent, working directory, shell history,
and files. Nothing from your local checkout is uploaded. If the task depends on
local files, copy them or use a checkout on `svlbox`; do not expect the remote
agent to see the laptop's working tree.

Ask mode is a zsh integration; the remote box has zsh, but one-shot commands do
not depend on ask mode. For a script, use the one-shot or stdin form.

## 2. Use remote `terat acp` over SSH

`terat acp` is already the server-side mode: JSON-RPC over stdin and stdout, no
`--port`, no listener. SSH is the transport. This is the design in
[`remote.md`](remote.md) without the unshipped `terat serve` convenience
command:

```sh
ssh -T svlbox -- terat acp
```

Use `-T`: a pseudo-terminal would remap CR/LF and break JSON line framing.
The initialize and session handshake through the alias returned the expected
`initialize` result and a `sessionId`:

```sh
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"fs":{"readTextFile":false,"writeTextFile":false}}}}' \
  '{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/home/svlbox","mcpServers":[]}}' \
  | ssh -T svlbox -- terat acp
```

Observed result (trimmed): `"agentInfo":{"name":"terat","title":"terat",
"version":"1.0.0"}`, then `"sessionId":"sess_1"`. A full `session/prompt`
round trip was also checked with a remote stub agent
(`TERAT_CMD='echo remote-acp-answer'`): it emitted
`user_message_chunk`, then `agent_message_chunk` with
`remote-acp-answer`, then `{"stopReason":"end_turn"}`. No model tokens were
spent in that check.

An ACP client or editor that accepts a command can use
`ssh -T svlbox -- terat acp` as its agent command. If it only accepts one
program path, put that command in a local wrapper:

```sh
#!/bin/sh
# ~/.local/bin/svlbox-terat-acp
exec ssh -T svlbox -- terat acp
```

The remote side runs the agent in the `cwd` supplied by `session/new`; pass an
absolute, existing directory on svlbox. ACP is trusted-client plumbing, not an
authentication boundary: README and [`remote.md`](remote.md) record that
`authenticate` returns an empty result for any method id, and the design rule
is that SSH provides the authentication. Never expose `terat acp` on an
ordinary network socket.

This is an ACP endpoint, not a `terat serve` CLI. The local `terat` question
command is not an ACP client, and this checkout has no `serve` subcommand; see
[What is not implemented](#what-is-not-implemented) below.

## 3. Keep local terat and run the agent remotely

If the local `terat` command must remain the program you type, use
`TERAT_CMD`. Without `{}`, terat sends its already-formatted prompt to the
command on stdin; the command must read stdin and write the answer on stdout.
Put a tiny wrapper on `svlbox` so the whole prompt stays one argument to remote
terat:

```sh
# on svlbox, at /home/svlbox/terat-remote
#!/bin/sh
q=$(cat)
exec terat "$q"
```

```sh
chmod +x /home/svlbox/terat-remote
```

Then from the laptop:

```sh
TERAT_CMD='ssh -T svlbox /home/svlbox/terat-remote' terat 'what changed here?'
```

The wrapper reads the complete local prompt in one `cat`, passes it as one
argument to remote `terat`, and remote terat uses **its own** settings, key,
working directory, shell history, and files. It was verified with a remote stub
(`TERAT_CMD='echo remote-terat-answer'`): the local command printed
`remote-terat-answer`. Leave `TERAT_ACP_AGENT` unset to use the remote
default; to use the installed fast-acp for that run, put
`TERAT_ACP_AGENT=fast-acp` before `exec` in the remote wrapper.

Important limits:

* The local prompt already contains the laptop's `Where:` and directory
  listing. Remote terat then adds the remote context. That is useful for a
  quick question but can be confusing for repository work; prefer section 1 for
  a remote checkout.
* Local `TERAT_URL`, `TERAT_KEY`, and `TERAT_MODEL` are not sent over SSH by
  default. Remote terat reads its own settings. Do not put a key in the SSH
  command line or in `TERAT_CMD`; process arguments are visible.
* `TERAT_CMD` is word-split (see [`harnesses.md`](harnesses.md)), so the remote
wrapper path must not contain spaces. Without `{}`, as here, the prompt travels
on stdin.
* Do not use `TERAT_CMD='ssh svlbox terat acp'`: that sends prompt text to a
JSON-RPC endpoint. Do not use `TERAT_CMD='ssh svlbox terat --'` for arbitrary
multi-line questions either; remote terat would read only the first line as the
question. The wrapper above avoids both mistakes.

## 4. Make svlbox the model endpoint

This is the other meaning of endpoint: the URL in `url=...` that an agent calls
as an OpenAI-compatible API. On 2026-12-21 there was nothing on `svlbox` to
point at (see the port table above). The existing remote settings point at an
external endpoint, not at a server on the box.

If you start an OpenAI-compatible server on `svlbox` later, bind it to loopback
and forward it over SSH rather than opening a port:

```sh
# On svlbox: start the server on 127.0.0.1:3201, with its own auth if it has one.

# On the laptop: forward a different local port, because the laptop's own
# router may already be using 3201.
ssh -N -o ExitOnForwardFailure=yes -L 127.0.0.1:13201:127.0.0.1:3201 svlbox
```

In another local terminal:

```sh
TERAT_URL=http://127.0.0.1:13201/v1 \
TERAT_KEY='<key for that server>' \
TERAT_MODEL='<model id>' \
terat 'what is the speed test result?'
```

Or save those values locally with `terat set url`, `terat set key`, and
`terat set model`. Check the tunnel with `curl -sS
http://127.0.0.1:13201/v1/models` or `TERAT_URL=http://127.0.0.1:13201/v1
terat models`. The SSH process must stay alive; when it exits, the endpoint
disappears. If the local router is already using 3201, keep the local side
(`13201` above) different from the remote side (`3201`).

If the service on svlbox is already a public HTTPS API with proper auth, its
URL can be used directly; that is a model endpoint hosted elsewhere, not a
feature of the svlbox SSH alias. The box's port 8080 is not such an API — it is
the `wstunnel` SSH transport and answers ordinary HTTP with
`Invalid protocol request`.

`svlbox` had no GPU visible and no model server installed, so this section
describes how to wire a service you add, not a capability that is present
today.

## What is not implemented

Checked against this checkout rather than assumed:

* **No `terat serve`.** `README.md` says there is no `terat serve` and no
  daemon. The command in [`remote.md`](remote.md) (`serve) exec ssh -T "$@"
  -- terat acp`) is a design for an adapter, not a case in the current
  `terat` script. Typing `terat serve ...` today treats it as a question.
* **No listener and no port in terat.** `terat acp` is stdio JSON-RPC only;
  SSH, a systemd socket, or another supervisor carries it. A public socket is
  deliberately out of scope because ACP has no real authentication and accepts
  client-chosen directories.
* **No stored host registry and no built-in remote client.** SSH's
  `~/.ssh/config` supplies the host alias. The local `terat` CLI launches a
  local agent; it does not consume a remote `terat acp` session.
* **No automatic credential transport.** A key set with `terat set key` on the
  laptop is not copied to svlbox, and `ssh` does not forward arbitrary
  environment variables unless both sides are configured for it. Put the key
  in the settings of the machine that runs the agent.
* **No persistent remote session.** Each `ssh -T svlbox -- terat acp` process
  is one connection; the ACP implementation reports `loadSession:false`.

[`tunnel.md`](tunnel.md) is about public Cloudflare quick tunnels, not SSH
port forwarding; it is not the tool for this box.

## Verification checklist

These are the checks made for this document, with no model call:

```sh
# 1. The box has the programs this setup relies on.
ssh svlbox 'command -v terat; terat --version; command -v fast-acp; command -v pi'
# observed: /usr/local/bin/terat, terat 1.0.0, /usr/local/bin/fast-acp,
# /usr/local/bin/pi (output is one line per item).

# 2. terat acp speaks ACP through the SSH pipe.
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"fs":{"readTextFile":false,"writeTextFile":false}}}}' \
  '{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/home/svlbox","mcpServers":[]}}' \
  | ssh -T svlbox -- terat acp
# expected: initialize result with agentInfo, then a sessionId.

# 3. Local TERAT_CMD reaches a remote command and returns its stdout.
TERAT_CMD='ssh -T svlbox cat' terat 'hello remote'
# diagnostic only: cat echoes the whole formatted prompt back. The wrapper in
# section 3 turns this into a real answer.

# 4. A local forward reaches svlbox's loopback port.
ssh -N -o ExitOnForwardFailure=yes -L 127.0.0.1:18080:127.0.0.1:8080 svlbox &
# from another terminal:
curl -sS -m 3 http://127.0.0.1:18080/
# observed: HTTP 400 with body "Invalid protocol request". This proves the
# tunnel reaches wstunnel, and also that 8080 is not an OpenAI-compatible API.
```

The repository side of these conclusions is in
[`README.md`](../README.md) ("SSH, containers, and VPS use"), [`remote.md`](remote.md)
(the ACP and ssh design, and the no-public-socket rule),
[`harnesses.md`](harnesses.md) (`TERAT_CMD` stdin versus `{}`), and the
`terat` script's agent table and `acp` case.
