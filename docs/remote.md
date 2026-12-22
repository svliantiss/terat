# A remote terat: one machine asks, another answers

The question this answers: could terat have something like a Rex server, so you
can leave it running on a machine and prompt it from somewhere else, while
staying a plain extension that installs with `curl` and needs nothing new?

The short answer is **yes for the protocol, no for the socket**, and the reason
is worth reading before the design, because it decides the design.

For the concrete `svlbox` box, including which parts below are shipped and
which are still design, see [`svlbox.md`](svlbox.md).

## What Rex actually is, read from the installed app

Not guessed. `rex --help` and `rex whoami --json` on this machine (`rex 1.0.1`,
`api_revision 31`) show the shape:

```sh
endpoint: unix:///Users/svl/Library/Application Support/rex/server.sock
transport: unix
host_id / instance_id / pid / session_count
```

So Rex is a **long-lived daemon on a Unix socket** with a versioned control API
(`rex api list`, `rex api call server.status`), a client that finds the socket,
and a separate CLI process that talks to it. Remote machines are reached by
**ssh or a host label** (`rex -S studio session ls`, `rex hosts add`), and the
remote case can also be served over a tailnet (`rex server tailscale on`).

Three properties make that work, and each one is a deliberate cost: a daemon
that must survive you, a socket path that must be discovered, and a wire protocol
with a revision number. terat has none of those today.

## What terat already has, which changes the answer

`terat acp` is already a server-side mode, and it already speaks a real
protocol. It is not a terat invention: it is the Agent Client Protocol, JSON-RPC
over **stdin/stdout**, and it is what editors like Zed and Neovim drive.

It works right now, from the checkout, with no install:

```sh
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"fs":{"readTextFile":false,"writeTextFile":false}}}}' \
  '{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp","mcpServers":[]}}' \
  | sh ./terat acp
```

That prints an `initialize` result, a `sessionId`, the `_agent` option listing
`pi claude codex opencode grok dsh`, and the `ask` mode. A full prompt works the
same way, measured with a stub agent:

```sh
{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"sess_1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"the answer is 42"}}}}
{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}
```

**The protocol is already done.** What is missing is only the transport, and a
transport is a much smaller thing than a daemon.

Chaining sessions across hosts is client-side too: run one `terat acp` on each
host and feed the previous answer (and any artifact) into the next
`session/prompt` yourself. terat has no machine-to-machine routing and keeps no
pipeline state; see `README.md` and `docs/automation.md` for the client loop.

## The one finding that decides the design

Before the transport, the security question, because it changes what the
transport is allowed to be. Measured against `terat acp` on this machine:

1. `authenticate` returns `{"result":{}}` for **any** `methodId`. It does not
   check anything. Its own `authMethods` advertises `terat-config`, described as
   "Configure the endpoint with terat set url/key", which is configuration, not
   authentication.
2. `session/new` accepts **any absolute existing** `cwd`. Asking for `/Users/svl`
   is accepted; a wrong type, a relative path and a nonexistent directory are
   refused with `-32602`. `terat` then does
   `cd "$acp_where" 2>/dev/null || cd .` before running the agent. The check is
   type, absolute path and existence, not a workspace-root restriction.

Put together: whoever can reach the socket can run an agent **in any directory,
as the user who started it**, and the agent can run commands. That is correct
behaviour for ACP, because ACP assumes the client is already trusted with your
files, and every real editor is. It is **not** safe as a public network service.

So the rule this document follows, and the rule any implementation must follow:

> The transport carries stdin and stdout over a channel that the operating
> system already authenticates. terat does not invent an authentication layer,
> and must never listen on an address a stranger can reach.

`ssh` is that channel. It is already installed, already authenticates with keys,
already encrypts, and already exists on any machine that has terat.

## The design: `terat serve` as an adapter, not a daemon

The whole thing is one extra case in `terat`, roughly this shape:

```sh
serve)
    shift
    # No --listen, no host, no port. Deliberately.
    exec ssh -T "$@" -- terat acp
```

and on the asking side, one function that runs the same JSON-RPC bytes over an
ssh pipe instead of over stdin. Nothing else changes: same methods, same
`session/new`, same `session/prompt`, same events.

```sh
# the client half, conceptually
ask_remote() {
    host=$1; shift
    printf '%s\n' "$json" | ssh -T "$host" -- terat acp
}
```

That is the entire feature. It is a **pipe**, which is what "an extension" means
here: it runs when you run it, it exits when the answer is done, and nothing
survives on either machine between questions.

### Why ssh and not a socket

| | Rex | terat with `serve` |
| --- | --- | --- |
| Daemon | required, survives you | none |
| Discovery | socket path, host list, home | ssh config, already there |
| Auth | its own, plus tailnet | ssh keys, already there |
| Wire format | versioned control API | ACP, already implemented |
| New runtime deps | its own binary | none: `ssh` is already present |
| Survives disconnect | yes, by design | no, by design |
| Forensic surface | a listening process | a process that exits |

`ssh` gives away the one real advantage of a daemon, which is surviving the
client going away. That is the right trade for terat: a question and an answer
are short, and a surviving process is exactly the thing that turns an extension
into an estate.

### Why not `nc` as the listener

Tempting, because `nc` is on the machine. Two things were measured. A plain
`mkfifo` pair does carry `terat acp` bytes correctly, because that is just a
pipe: a request written to one side came back answered on the other, with the
right `id`. `nc -l 127.0.0.1 PORT < out.fifo > in.fifo` also receives
connections, but the full round trip through it returned nothing, twice, with
both processes alive and empty stderr. The cause was not chased down, because it
does not change the decision.

It was not chosen because it fails the rule above: it listens on an address and
it authenticates nobody. There is also a lifecycle problem, measured both ways:
`nc -l` stays alive while its stdin keeps delivering, and exits as soon as that
stdin closes, so whether it survives a second connection depends on what is
feeding it. A two-line adapter would therefore need a supervisor to restart it,
and would still have no way to tell "idle" from "dead". `ssh` does all of that
already, better, and without a new dependency.

If a socket is ever genuinely wanted, the supported answer is to keep
`terat acp` on stdio and let something else carry it. `ssh` is the first choice;
a systemd socket unit or `socat` is the second, and both belong outside terat.

## What the user actually types

Local, unchanged and still the common case:

```sh
terat what changed here
```

Remote, asking a machine that has terat:

```sh
terat serve studio: what changed here
```

Where `studio` is a Host in `~/.ssh/config`, so the addressing is ssh's, not
terat's. No new config file, no host list, no label registry.

Batch, already documented for automation and unchanged:

```sh
printf '%s\n' 'summarise /var/log/app.log' | ssh -T studio -- terat --
```

## What stays exactly the same

This is the part that makes it an extension rather than a second program:

* `terat acp` keeps speaking stdio only. It does not learn `--port`.
* The agent list, key handling, `terat set`, the thread file, tracing, the
  spinner, and `TERAT_CMD` are untouched. The remote side runs the same code.
* The zsh half is not involved. Ask mode stays local and interactive. A remote
  answer arrives where any piped answer arrives.
* No new files ship. `install.sh` already puts `terat` in `~/.local/bin`, and
  `ssh` is already in `/usr/bin`.
* It degrades to nothing. If `ssh` is missing or the host is unreachable, the
  error is ssh's, not a terat failure mode.

## Costs, stated honestly

* **Your key must be on the remote machine**, or the remote agent must use a key
  it holds. `terat set key` is local state; `ssh studio` does not copy it. The
  honest answer for now is to run `terat set key` on that machine too, once.
  Agent keys live per machine, so this is the same rule the README already
  states for anyone with two laptops.
* **A slow link is felt twice**: once by ssh, once by the agent. `ssh -T` avoids
  a pseudo-terminal, which is required, because a pty would remap CR and LF and
  corrupt JSON line framing. This is not a guess: it is why `-T` is in the
  design rather than left to taste.
* **Ctrl-C kills the local ssh**, which closes the pipe, which ends the remote
  `terat acp`. Whatever the agent was doing is likely to keep running inside
  itself, exactly as it does locally today. Nothing new is promised here.
* **`cwd` is whatever the remote shell resolves.** Since `ssh studio` starts in
  the home directory, `session/new` should send an absolute path when the answer
  depends on the directory, or nothing more than a plain question will be asked
  in the place you meant.
* **One question per connection.** Starting `terat acp` costs a process and an
  `initialize` handshake each time. That is a few milliseconds and it is the
  price of having no daemon. If that ever becomes the bottleneck, the fix is a
  client that keeps one `terat acp` alive and sends several prompts down one
  pipe, which is a client change and no change to terat.

## What this design deliberately does not do

* No `terat serve` daemon, no `--port`, no listening socket, no tailnet.
* No authentication scheme of its own. `authenticate` returning `{}` is left
  exactly as it is, because ACP's model is "the transport already trusted you".
  Making it pretend otherwise would be worse than leaving it honest.
* No host registry. ssh already has one, is better at it, and you already
  maintain it.
* No additional restriction on what `terat acp` accepts. A remote client can
  still name any absolute existing `cwd`, which is fine when the only way in is
  a shell you already own.

## How to test it before believing it

The transport is the only new claim, so test the transport and nothing else.
On this machine `ssh localhost` is refused, but not for a general reason:
`~/.ssh/config` has a `Host localhost` block pointing at a container on port
2222 that is not running. So the loopback test needs either `ssh -p 22
127.0.0.1` (bypassing that block) or a real host.

Local client, remote-shaped path, no ssh, proves the pipe is transparent:

```sh
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"fs":{"readTextFile":false,"writeTextFile":false}}}}' \
  | sh ./terat acp
```

Then the same bytes through ssh, where `HOST` is a machine running terat:

```sh
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"fs":{"readTextFile":false,"writeTextFile":false}}}}' \
  | ssh -T HOST -- terat acp
```

Identical output means it works. This is the same falsification rule the rest of
the repo uses: if the two outputs differ, the difference is the bug, and it is in
the transport rather than in the protocol.

A full round trip, with an agent on the far side:

```sh
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"fs":{"readTextFile":false,"writeTextFile":false}}}}' \
  '{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp","mcpServers":[]}}' \
  | ssh -T HOST -- terat acp
```

`session/new` returning a `sessionId` over the wire is the whole feature working.

## Effort

Measured in the same terms as the other docs: what has to be written, not
guessed at.

| Piece | Lines | Notes |
| --- | --- | --- |
| `serve)` case, host parsing, `exec ssh -T` | ~15 | one case arm, one error message |
| client half, pipe the request over ssh | ~10 | reuses the request builder |
| `terat serve --help` text | ~5 | |
| suite gate: same answer via pipe and via ssh | ~25 | stubbed agent, no network |
| docs: README row and a paragraph | ~10 | |
| **total** | **~65** | no new files, no new dependency |

The suite gate matters more than the code. It should assert that the bytes over a
pipe equal the bytes over ssh with the same stub, so a future change to `acp`
cannot silently break the remote path.

## If the answer ever needs to be a daemon

Then it is a different document, and the honest name for it is not "a terat
extension". Three things would have to be true first, in this order:

1. `cwd` must be restricted to a root the server chooses, not one the client
   names. Today it accepts `/Users/svl` from anyone.
2. `authenticate` must mean something, or the transport must guarantee the peer.
3. Something must clean up a process that outlives its client, or the machine
   fills with forgotten agents.

Until all three are true, `ssh` plus `terat acp` gives the useful part of the
Rex experience, keeps the install a `curl` one-liner, and adds no dependency
that a bare container would not already have.
