# Using terat remotely and in agentic flows, safely

This is the practical threat model and checklist for running terat where the
agent, its tools and the files are on another machine, or where a program drives
terat without a person watching. It is written against the current tree and the
measured behaviour in `docs/remote.md`, `docs/svlbox.md`, `docs/automation.md`,
`docs/acp-compatibility.md`, and `docs/tracing.md`.

terat is a front door, not a security boundary. It runs one agent as the user
who started it, in the directory it was given, with the ordinary rights of that
user. SSH, the operating system, a container or a VM provide the isolation and
authentication; the model provider sees what the agent sends it. Nothing below
turns a shell script into a sandbox.

## The short version

- Put the agent host behind SSH you already trust. `terat acp` has no
  authentication and accepts any absolute existing `cwd` as that user. Never
  expose it on a network socket.
- Do not treat `terat acp` as an approval prompt. For fast-acp it runs the
  agent with tools enabled (`terat` sets `FAST_ACP_ALLOW=1`) and, by default,
  `FAST_ACP_YOLO=1`: its shell commands run without an approval gate, including
  downloads, `brew`, `sudo` and `osascript`. `FAST_ACP_YOLO=0` restores the text
  policy that refuses privilege, escape, interpreters and repository-changing
  `git` commands; neither mode is a sandbox. There is no approval UI in terat.
  `pi` can write files and run tests in a non-interactive run. fast-acp is not
  read-only either; for strict read-only work use a disposable worktree or a
  read-only filesystem. If you need per-command approval, use a client that
  speaks to fast-acp directly and implements `session/request_permission`, or a
  real sandbox.
- Keep the model key on the machine that runs the agent, in a mode-600 settings
  file or an environment variable fed from a secret manager. SSH does not copy
  it for you; do not put it in an SSH command line, `TERAT_CMD`, or a URL.
- A one-shot failure exits non-zero with the error on stderr. For a program,
  use ACP for the structured error and id, and do not wait for a `stopReason`
  after a JSON-RPC error.
- Do not retry a side-effecting agent run. fast-acp retries a model request on
  a transient 500 before tools run; that is not a licence to repeat the whole
  question after a failure or timeout.
- Run untrusted work in a disposable worktree, container or VM with no SSH keys,
  cloud credentials, Docker socket or unrelated secrets. The agent can read
  anything its OS user can read.

## What I checked on this machine

On 2026-12-21, without reading or printing the key:

| item | observation |
| --- | --- |
| `~/.config/terat/settings` | regular file, mode `600`, owner `svl` |
| `~/.config/terat` | directory, mode `700` |
| settings creation | `terat set` writes the file and calls `chmod 600`; the new code also creates the directory and temporary file privately, then renames |
| `.env` | opt-in with `TERAT_ENV_FILE=1`; it loads only `TERAT_OTLP` and `TERAT_OTLP_KEY`, not the endpoint or the model key |
| thread files | older `~/.terat` directories and `thread.*` files were created with the caller's umask; on this machine they were `755`/`644` and have been tightened. Existing files elsewhere keep their old modes until changed |
| thread creation now | a new thread directory is `700` and a new thread file is `600`; existing files keep their old modes until changed |
| ACP authentication | `authenticate` returns an empty result for any method; the transport is the trust boundary (`docs/remote.md`) |
| ACP `cwd` | any absolute existing directory is accepted as the agent user (`docs/remote.md`, `docs/acp-compatibility.md`) |
| ACP permissions | no `session/request_permission` surface; `terat acp` emits no tool or plan updates |
| ACP concurrency | independent sessions overlap in one process; one active task per session; a busy session returns `-32000` with `data.code=session_busy`; closing stdin cancels active turns and destroys their mux sessions |
| ACP mux and workspace | `TERAT_MUX=direct` by default, or `tmux`/`rex` with per-turn sessions `terat-<sid>-<turn>`; `TERAT_WORKSPACE_MODE=worktree` creates a per-session Git worktree and reports it in `_meta.terat` |
| model key passed to the harness | some receive it in a config written under the private run directory; others get `TERAT_KEY` or a provider-specific variable in the environment |
| tracing | off by default; when on, the question, answer, tool calls and results are posted to `TERAT_OTLP` |

The settings file is plaintext whether or not its mode is 600. Mode 600 stops
other local users from reading it; it does not stop root, backups, a synced home
directory, or anyone who compromises your account. On a shared or untrusted
host, use a short-lived key and a dedicated account, or keep the key on a
trusted machine and tunnel the model endpoint.

## Secrets

### Settings file

The file is `${TERAT_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/terat/settings}`,
one `key=value` per line. `terat set` writes it. `terat config` masks the key and
`terat set key` prints `key=(set)`, but do not `cat` the file or paste it into
an issue.

To check or repair the common default:

```sh
ls -ld "$HOME/.config/terat" "$HOME/.config/terat/settings"
# expect drwx------ and -rw-------
chmod 700 "$HOME/.config/terat"
chmod 600 "$HOME/.config/terat/settings"
```

If the file may be exposed, replace the key with a new one and revoke the old
one. Permissions do not undo a leak. `terat set key VALUE` puts the value in
the process arguments and in shell history while it runs. For a valuable key,
prefer an environment variable from a secret manager, or edit the file directly
with your editor under mode 600; do not type the key after a command that
records history.

### Environment variables

`TERAT_KEY`, `TERAT_URL` and `TERAT_MODEL` override the settings file for that
run. They are the right shape for CI, a container, or a one-shot invocation
where no persistent file should exist. Feed them from a secret manager rather
than writing the value in a shell command that is saved to history:

```sh
TERAT_KEY="$(your-secret-manager read terat-router)" \
TERAT_URL='https://router.example/v1' \
TERAT_MODEL='some/model' \
terat -- 'why did the build fail?'
```

An environment variable is visible to the same user's processes, to root, and
often to child processes the agent starts; a container's environment can be
inspected too. Treat it as a short-lived secret, scope it to one run, and avoid
passing your production key to an untrusted agent. terat exports `TERAT_KEY` to
the harness it launches for the harnesses that ask for that name; others get
`ANTHROPIC_API_KEY`, `GROK_API_KEY` or similar, or a config written under the
private `$TMPDIR` run directory. The child and anything it starts can see the
key in its environment or config; keep `TMPDIR` private and let terat clean the
run directory up. A harness that logs its environment or configuration can
leak the key.

The checkout `.env` is **not** a general key store: `TERAT_ENV_FILE=1` only reads
`TERAT_OTLP` and `TERAT_OTLP_KEY`. Do not enable it on an untrusted checkout; a
repository can then point your traces at a collector you did not choose. Never
put the model key in `.env` expecting terat to load it.

Remote hosts read their own settings and environment. `ssh` does not forward
your local `TERAT_KEY` unless both sides deliberately configure `SendEnv`; the
current setup does not. Set the key once on the host that runs the agent, or
inject it on that host through its own secret manager. Do not put it in the SSH
command line, in a remote wrapper argument, or in a URL. A key in a URL ends up
in logs, shell history and proxy access logs.

For containers, do not bake a key into the image. Prefer a mounted secret file
and an entrypoint that exports it into `TERAT_KEY` only for the process, or a
secret manager; remember that the container's root and runtime user can read
anything the container can read, and the host can read the container. The same
minimal, short-lived key rules apply.

### Traces, logs and threads

- Tracing is off by default. When `TERAT_TRACE=1` or `terat set trace on` is
  used, the question, answer, tool calls and tool results are sent to the OTLP
  collector, and `TERAT_OTLP_DEBUG` may write a debug log. Use a collector you
  control, a separate collector key, and the same data-handling rules as the
  model provider. Do not enable tracing inside a process that has secrets in its
  answers or tool output.
- `~/.terat/thread.<pid>` contains questions and answers; `TERAT_THREAD` points
  at it. An agent can read a secret and print it, and the thread will keep it.
  New thread creation is private, but existing files can still be readable by
  other users. For a shared host, use a private directory and mode:

  ```sh
  umask 077
  mkdir -p "$HOME/.terat/flows"
  chmod 700 "$HOME/.terat" "$HOME/.terat/flows"
  chmod 600 "$HOME/.terat"/thread.* 2>/dev/null || true
  export TERAT_THREAD="$HOME/.terat/flows/flow-123"
  ```

  Name every flow's thread. Do not reuse one across concurrent flows. Purge
  saved conversations with `terat uninstall --purge`, or remove the chosen files
  yourself; keep the private permissions when recreating them.
- ACP creates its thread files inside its private temporary run directory and
  removes that directory at exit (`docs/acp-compatibility.md`). A killed client
  can leave a dead process behind; see the ACP lifecycle notes below.
- `TERAT_OTLP_DEBUG` and any wrapper logs may contain the same sensitive
  content. Protect them or leave them off.

## What the agent can see and do

The agent runs as your user with your shell, home directory, SSH keys, cloud
credentials, browser tokens, git configuration and any mounted secrets. Moving
`HOME` is deliberately not done for most agents, because shell commands need
the real git configuration and keys. The tool policy is therefore a policy, not
a sandbox:

- fast-acp's single `sh` tool is text inspection in strict mode: reads are
  allowed, writes inside the working directory are allowed, and privilege,
  escape, substitution and some unbounded commands are refused. Named
  interpreters (`sh`, `python`, `node`, `ruby`, ...) are on the refusal list,
  but build tools can still execute code and the check is text-based, not a
  sandbox. The model can be wrong, and a crafted command can get past text
  inspection. `terat` enables the tool for fast-acp because its prompt promises
  a shell, and defaults `FAST_ACP_YOLO=1` so the tool runs every command with an
  extended tool deadline; `FAST_ACP_YOLO=0` restores the strict policy.
  fast-acp's own one-shot mode keeps tools off unless a caller sets
  `FAST_ACP_ALLOW=1`. In strict mode, commands that need approval are refused
  rather than approved; fast-acp's own message is "that needs your approval: it
  can change the machine" (or a more specific policy message), and terat exposes
  no approval prompt. fast-acp can write inside the workspace, so do not treat
  this as a read-only guarantee; use a disposable worktree or read-only
  filesystem when strict read-only is required. Use `pi` when the task needs
  file writes and test execution fast-acp refuses, or drive fast-acp's ACP mode
  from a client with a real permission UI.
- Other harnesses bring their own policies, sandboxes, approvals and
  configuration. terat does not make them uniform. ACP `session/request_permission`
  is not implemented by terat, so an approval prompt from a harness is not
  something `terat acp` will present to its client.
- Directory listing, the working directory, the thread, available output and
  explicit `@file`/`#file` attachments become part of the prompt. Text files are
  inlined up to `TERAT_ATTACH_MAX`; images go to the model as images; a folder
  is not recursively uploaded. The question and every attachment go to the
  model provider. A file read by the agent's shell can leave the machine too,
  through the provider, a network tool, or a command it runs. Do not attach
  secrets or run from a directory full of them.

Untrusted repositories, logs, tickets and attachments can contain prompt
injection: text that tells the model to read a key, call a URL, or change an
unrelated file. The model is not a security boundary. For untrusted inputs, run
in a disposable environment with only the workspace mounted, no unrelated
credentials, no SSH agent, no Docker socket and no cloud metadata access, and
review the changes before they leave it. Model output is untrusted too: do not
`eval` it, automatically run commands it suggests, or automatically merge what
it wrote.

## Remote layouts

There are two different things called "endpoint": the model endpoint (`url`,
`key`, `model`) and the agent host (where the agent and tools run). Keep them
straight when deciding where a secret and a prompt go.

| layout | where the agent runs | where the key is | what receives the prompt |
| --- | --- | --- | --- |
| Remote workspace | the remote host, with the remote files | remote settings/env | remote agent then model provider |
| ACP over SSH | the remote host, driven by a local client | remote settings/env | remote agent then model provider |
| Local terat, remote agent (`TERAT_CMD`) | the remote host | remote settings/env | local terat's prompt, then remote agent then provider |
| Model endpoint tunnel | local or remote agent, as chosen | on the side that calls the model (and on the server if it validates its own key) | provider through an SSH forward |

### 1. Remote workspace (agent and files on the host)

Run terat where the files are. Use the remote settings, key, shell and checkout.
Send the question on stdin so it never becomes part of a remote shell command:

```sh
printf '%s\n' "$question" | ssh -T host -- 'cd /srv/app && exec /usr/local/bin/terat --'
```

`-T` is important for ACP and good for scripts generally; a pseudo-terminal can
remap line endings and confuse a pipe. The remote path and command are fixed
text you control; the question is data on stdin. With no argument, terat reads
the first line as the question and the rest as context. The remote host's own
settings and key are used; nothing from the local checkout is uploaded unless
you put it in the question or attach it locally. If the task depends on local
files, copy the checkout or use a layout where terat runs locally.

For an interactive remote checkout, `ssh -t host` and run terat there; the
prompt and its telemetry are on the remote host. Ask mode needs zsh on that
host; one-shot works without it.

### 2. ACP over SSH

Use the stdio server with an already-authenticated SSH pipe and no listener:

```sh
ssh -T host -- /usr/local/bin/terat acp
```

The SSH client can be wrapped in a script that keeps the pipe open. `terat acp`
speaks JSON-RPC on stdin/stdout and has no `--port`. `authenticate` is not an
authentication boundary; whoever can open the SSH connection can use any
absolute existing `cwd` the remote user can enter. The `cwd` check refuses a
wrong type, a relative path and a nonexistent directory; it does not restrict
the directory to a workspace root. That is acceptable only because the
transport is your own SSH account. Do not expose it through a TCP forward, a
public socket, or a shared account.

The remote user matters more than the protocol. Give the flow a dedicated
unprivileged account or container, keep its SSH key separate, and do not enable
agent forwarding. `terat acp` accepts the directory in `session/new`; treat
that as equivalent to giving the client a shell in that directory. The remote
agent's tool calls are not individually approved by terat. If the client needs
per-command approval, point an ACP client at fast-acp directly (its ACP mode uses
`session/request_permission`) and keep the approval UI there; that is not the
shape `terat acp` provides.

Use `-T`; do not allocate a pty. Match replies by `id`; collect text from
`session/update`; treat a JSON-RPC error as failure because no `stopReason`
follows it. Turns are asynchronous per session: prompts to different sessions
overlap, while a second prompt to a busy session returns `-32000` with
`data.code=session_busy`. Task records and state live under
`~/.local/state/terat/sessions/` with idempotent retry metadata, but there is no
streaming in the current bridge, so progress is coarse and a client timeout
must be its own (`TERAT_TURN_TIMEOUT` also bounds a turn). The full recipes and
failure shapes are in `docs/automation.md`. Closing stdin cancels active turns
and removes their mux sessions; Ctrl-C or dropping the SSH pipe can still kill
the bridge before cleanup completes, so cancel (`session/cancel`) first when a
turn is in flight and clean up on the remote side after a hard disconnect.
`TERAT_MUX=tmux|rex` leaves a per-turn session named `terat-<sid>-<turn>` while
it runs; `session/cancel` or process cleanup destroys only that turn's session.
With `TERAT_WORKSPACE_MODE=worktree`, each session gets a Git worktree and
branch `terat/<sid>`; `TERAT_WORKTREE_KEEP=0` discards them on exit, while the
default keeps them for inspection (and later cleanup).

### 3. Local terat with a remote agent (`TERAT_CMD`)

The local terat builds its context locally and runs a remote command with the
prompt on stdin. Use a fixed wrapper on the remote host:

```sh
#!/bin/sh
# /usr/local/bin/terat-remote
q=$(cat)
exec /usr/local/bin/terat -- "$q"
```

```sh
TERAT_CMD='ssh -T host /usr/local/bin/terat-remote' terat -- 'what changed here?'
```

The prompt travels on stdin; the local terat's context, directory listing and
attachments are also in that prompt and reach the remote agent. That can leak
local paths or files, so prefer the remote-workspace layout for repository work.
The remote wrapper path is word-split by terat and must not contain spaces. Do
not use `TERAT_CMD='ssh host terat {}'`: the question would become remote shell
text, and `{}` is not a quoting mechanism. Do not use `TERAT_CMD` to invoke
`terat acp`, either; prompt text is not JSON-RPC. The remote terat reads its own
settings and key; local credentials are not forwarded. A wrapper is trusted
configuration, not an untrusted input channel.

### 4. A model endpoint behind SSH

If a model server listens on a remote loopback port, forward that port to a
local loopback port rather than opening it on an interface:

```sh
ssh -N -o ExitOnForwardFailure=yes -L 127.0.0.1:13201:127.0.0.1:3201 host
```

Then set `TERAT_URL=http://127.0.0.1:13201/v1` and supply the key on the calling
side from a secret manager or settings file. The SSH process must stay alive;
`ExitOnForwardFailure=yes` makes a failed bind visible. Bind the model server to
loopback, not `0.0.0.0`. If the agent is remote and only the model server is
local, a reverse forward can expose that loopback endpoint to the remote host;
do that only when you trust the remote host, because its users can then reach
your model endpoint. Prefer a public HTTPS endpoint with proper auth, verified
certificates and a scoped key when the network path is not trusted. Do not use
`curl -k` or disable certificate checks to make a tunnel work.

## SSH and host hygiene

- Verify the host key and keep `StrictHostKeyChecking` at its default or `yes`.
  Do not use `StrictHostKeyChecking=no` or `UserKnownHostsFile=/dev/null` as a
  shortcut. If a host key changes, stop and investigate.
- Use a dedicated key per purpose, with a passphrase, `IdentitiesOnly yes`, and
  no agent forwarding (`ForwardAgent no`, never `ssh -A`). A remote repository
  should not be able to use your local agent to authenticate elsewhere.
- Use a dedicated unprivileged account, not root and not your personal login.
  Remove sudo, unrelated keys, mounted credentials, the Docker socket, and cloud
  instance metadata or role access that the work does not need.
- An operator or root on the remote host can read the prompt, the files and the
  key while it is in use. Full-disk encryption, private home permissions and
  trusted backups help against theft, not against the operator. Do not send an
  untrusted host a key or data you cannot disclose.
- Network egress is part of the boundary. An agent can read a secret and send it
  to the provider or to a URL it chooses. Restrict egress where possible, use
  scoped keys with spend/rate limits, monitor, and rotate. Do not run an agent
  with production cloud credentials on the same machine.
- Do not expose a model server, `terat acp`, or a reverse-forwarded port to a
  public interface. Keep `127.0.0.1` bindings and use SSH; the `svlbox` example
  (port 8080 is its SSH transport, not a model API) and the tunnel design are in
  `docs/svlbox.md` and `docs/tunnel.md`.

## Driving terat from a program

### Prefer ACP for structured control

One `terat acp` process per flow is the shape that works. It keeps the
conversation in a thread, takes a session per step (or reuses one), and returns
JSON-RPC results. The client must:

- match responses by `id`, never by order;
- collect text from `session/update` `agent_message_chunk` items;
- treat a JSON-RPC `error` as failure and not wait for a `stopReason`;
- remember that `stopReason` only explains why a turn ended, not whether the
  work is safe;
- use an absolute, existing `cwd` on the host for every new session;
- send cancels for a turn it cannot wait for, and clean up if the pipe dies;
- treat stdout as protocol, stderr as diagnostics, and keep stdout free of the
  agent's own chatter (the bridge already keeps it clean).

The bridge has no authentication, no per-command approval, no tool or plan
updates, no `session/load`, and no streaming. Session/task state is persisted in
files (thread, task request/status/out/err/rc/meta and idempotency map); there is
no daemon and no session-load API. Prompts to different sessions overlap in one
process; a second prompt to a busy session returns `-32000` with
`data.code=session_busy`; a prompt can carry `_meta.terat.idempotencyKey` for safe
retries. Approval-blocked zero-exit work becomes a failed task with
`error_code=approval_required`.
Closing stdin cancels active turns and destroys their mux
sessions. Use separate sessions (or processes) for concurrent work and consider
`TERAT_WORKSPACE_MODE=worktree` when each flow needs an isolated checkout.

A one-shot command is simpler for a human or a small script: the answer is on
stdout and an error is non-zero with a message on stderr. Do not scrape human
progress text when you need a machine-readable status; use ACP. Check the exit
status before using the answer. The one-shot failure path does not promise the
remote side did no work before failing.

### Timeouts, cancellation and retries

- `TERAT_MAX` is the idle time with no output before a plain run is treated as
  stuck (180 seconds by default); it is not a wall-clock limit on useful work.
  The `TERAT_GRACE_MS` quiet window lets a plain harness finish. A client also
  needs its own timeout for an ACP turn, because the protocol has no client-side
  wall clock; on timeout, send `session/cancel` before closing the pipe.
- If the selected harness supports it, pass its own budget. fast-acp accepts
  `FAST_ACP_MAX_TURNS` and `FAST_ACP_DEADLINE_MS`; terat passes `TERAT_MAX` to
  fast-acp one-shots as its deadline. These are limits, not a sandbox; a turn
  can still have written files or started a process before it stops.
- fast-acp retries HTTP 500/502/503/504 twice, before any stream data, with 200
  and 400 ms waits. That is a safe retry of the model request, not a retry of
  the task. Do not wrap a side-effecting run in "retry three times": the first
  attempt may have edited files, sent a request, or started a long command.
- After a failure or timeout, inspect the working tree, processes and remote
  state before deciding what to do. A disposable worktree or container is the
  easiest recovery plan.

### Worktrees and concurrency

For a flow that may edit files, give each run its own worktree and its own
conversation:

```sh
id=flow-123
git worktree add "../wt-$id" -b "terat-$id"
mkdir -p -m 700 "$HOME/.terat/flows"
cd "../wt-$id"
TERAT_THREAD="$HOME/.terat/flows/$id" terat -- 'fix the failing test'
# run tests in ../wt-$id, inspect git diff, then merge or remove explicitly
```

Run the agent with that worktree as its working directory, and set `cwd` to it
for ACP. Set a separate `TERAT_THREAD` per flow; otherwise two runs share
history and can confuse each other. Review `git status`, `git diff` and
untracked files before merging. Do not auto-merge. Remove a worktree only when
you have checked it is clean enough to lose; remove its branch deliberately.
Worktrees isolate files, not secrets, network, processes or your home
directory. A container with no unrelated credentials is the stronger isolation.

### Keep data out of the wrong places

The question, thread, attachments, listing, tool output and answer can contain
secrets, and all are candidates for the model provider, a trace collector or a
log. Use a directory containing only the task's files, keep keys and `.env` out
of it, and avoid printing environment variables in commands. Do not attach a
file merely to ask a question about its name; inline text goes to the provider.
Turn tracing off unless the collector is trusted, and remove saved threads that
contain sensitive output. If a key might have appeared in a prompt, trace,
thread or log, rotate it.

## What is not implemented

Do not assume these exist; they are deliberate limits in this tree:

- no `terat serve`, daemon, listener, host registry or authentication layer;
- no per-command permission request in `terat acp`;
- no streaming from `terat acp` (the direct fast-acp ACP mode streams);
- no session load/resume/list/delete and no session database; task records are
  plain files, not reattached sessions;
- no per-command sandbox in terat; fast-acp's policy is text inspection, and
  other agents' sandboxes are their own;
- no `_FILE` secret support, keyring, automatic credential transport, or
  credential forwarding over SSH;
- no default timeout for a running ACP turn beyond the client's own (set
  `TERAT_TURN_TIMEOUT` / `turn_timeout` to add one);
- no automatic enforcement of permissions on existing thread/settings files.

If you need a long-lived authenticated service, a per-command approval layer or
persistent sessions, those are client or supervisor features; if you expose one,
it needs its own authentication, restricted `cwd` and process-lifecycle rules.
`docs/remote.md` explains why the current design uses SSH instead.

## Related documents

- [`remote.md`](remote.md): why SSH, why no daemon, the ACP authentication and
  `cwd` findings, and the measured lifecycle costs.
- [`svlbox.md`](svlbox.md): a worked remote host, ACP over SSH, a local
  `TERAT_CMD` wrapper, and an SSH-forwarded model endpoint.
- [`automation.md`](automation.md): the ACP shape, error gating, identifiers and
  working recipes.
- [`acp-compatibility.md`](acp-compatibility.md): the exact supported and refused
  methods, permissions and configuration.
- [`tracing.md`](tracing.md): what leaves the machine when tracing is on.
- [`feature-routes.md`](feature-routes.md): the retry, streaming, session and
  worktree routes, including what is implemented and what is proposed.
