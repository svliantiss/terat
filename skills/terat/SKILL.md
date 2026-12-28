---
name: terat
description: Run AI work with terat, either on this machine or on another configured machine in the fleet (svlbox, home Pi, office Pi). Use when the user wants AI, to delegate/offload work to another machine, run parallel agent workers, keep work running after the laptop sleeps, or when the repo/data lives on a terat node. Covers deciding whether you are on a terat node or a client, one-shot and headless `terat exec` swarm workers, host-mode ACP task runs over SSH, idempotent retries, update/uninstall, and picking the right node and agent.
---

# terat — local node and fleet client

terat is installed on one or more machines ("nodes"). Each node can ask an agent
locally (`terat ...`) or host ACP sessions (`terat acp`). A machine without terat
can still use other nodes over SSH. **This skill is the same on every machine;
first determine which role the current shell is in.**

## 1. Orient first

Your shell runs on the current execution host (in DSH, the session's Host).
Treat that as "this machine". Check what is available here:

```sh
command -v terat || true
[ -f "$HOME/.config/terat/settings" ] && echo "terat configured"
[ -r "$HOME/.config/terat/nodes" ] && cat "$HOME/.config/terat/nodes"
```

- **terat present on this machine** → you can act as a node: run `terat` locally.
- **`~/.config/terat/nodes` + working SSH** → you can act as a client: target
  those nodes with `ssh`.
- **Both** → both roles; prefer local unless the task names another machine,
  the data/repo is there, or it must keep running independently of this laptop.
- **Neither** → no fabric is configured here. Say so; don't invent nodes. Point to
  the setup steps at the bottom (install terat or add an SSH host entry).

The same machine can be a node and a client. Never assume you are the client just
because the user is talking to you from DSH.

## 2. Node registry

`~/.config/terat/nodes` is a small TSV list on the client (or on any node that is
also a client):

```
# name      ssh_target  role / where data lives
svlbox      svlbox      heavy builds/tests; always-on; git repos; worktrees
homepi      homepi      home-LAN files; always-on; lightweight tasks
officepi    officepi    office-LAN data; always-on; lightweight tasks
macbook     local       local files; GUI/Apple tooling; not always-on
```

- `ssh_target` is an `~/.ssh/config` host alias, or `local` for this machine.
- Adding a machine is: add its SSH host entry, test it, add one row. No central
  service, no Tailscale required — plain SSH (and any existing tunnel) is enough.
- Keep the list in dotfiles so every device starts with the same fleet. If the
  file is missing, ask which machine the user means or fall back to local.
- If the user names a machine ("the Pi", "the server"), honor it.

## 3. Local node use

Use these only when `terat` is on this machine and configured
(`~/.config/terat/settings`):

```sh
terat 'question'
terat pi 'question'          # writes files, runs shell/tests
terat fast-acp 'question'    # yolo by default: shell commands run without an approval gate
terat exec 'question'        # headless: answer on stdout, no UI/history
terat exec --json 'question' # run.started/run.completed/run.failed NDJSON
terat exec -C /repo --agent pi 'question'
printf '%s\n' "$long_prompt" | terat pi    # multiline / leading-dash prompts
```

- Configuration keys are set with `terat set url|key|model|agent|trace`. Never
  print the key or paste `~/.config/terat/settings` into output.
- For swarms use `terat exec` per worker (or ACP sessions for concurrency):
  it prints only the answer on stdout, exits 0 on success and nonzero on
  failure, and `--json` emits `run.started`, `run.completed` (with `answer`) or
  `run.failed` events that a driver can branch on. It accepts `-C DIR`,
  `--agent NAME`, `--model NAME`, `--trace` and `--`. It has no ask-mode
  history/spinner and no `--schema` support; the driver validates JSON itself.
- `pi` can edit files and run commands. `fast-acp` is **not read-only** either:
  terat sets `FAST_ACP_ALLOW=1` and, by default, `FAST_ACP_YOLO=1`, so its shell
  tool runs commands without an approval gate, including downloads, `brew`,
  `sudo` and `osascript`. `FAST_ACP_YOLO=0` restores fast-acp's text policy
  (privilege, escape, interpreters and repository-changing git refused). Neither
  mode is a sandbox. For strict read-only work use a disposable git worktree or
  a read-only filesystem; do not rely on fast-acp's policy.
- Long jobs: run under `tmux` (or Rex if present) so they survive disconnects:

  ```sh
  tmux new-session -d -s terat-<id> -c "$repo" \
    "terat pi < /tmp/terat-<id>.q; echo \$? > /tmp/terat-<id>.rc"
  tmux capture-pane -p -t terat-<id>
  tmux has-session -t terat-<id> || cat /tmp/terat-<id>.rc
  tmux kill-session -t terat-<id>
  ```

- Parallel agents in one repo: give each its own git worktree
  (`git -C "$repo" worktree add -b terat/<id> <path>`), then run the worker in
  that path. Keep the branch/worktree for review.
- ACP host mode: `terat acp` is line-delimited JSON-RPC on stdio and is a tiny
  task runner. Use it through an ACP client when possible; otherwise use one-shot
  + `tmux` above. Task semantics:
  - `session/new` accepts `cwd` (and optional `mcpServers`) and returns the
    session id plus `_meta.terat` with `workspace`, `workspaceMode`, `branch`,
    `node`, `agent`, `model`. With `TERAT_WORKSPACE_MODE=worktree` each session
    gets its own git worktree; keep it for review.
  - Every `session/prompt` creates one task. Its result carries
    `_meta.terat.task_id`, `status` (`completed`), `node`, actual `agent`,
    actual `model`, `workspace`, `branch`. Errors carry `error.data` with the
    same fields plus `code` (`session_busy`, `idempotency_conflict`,
    `agent_not_found`, `backend_missing`, `agent_failed`, `timeout`,
    `approval_required`, `interrupted`, …). A failed/cancelled result also has
    `error_code` where applicable. Check this before reporting success.
  - Sessions are concurrent; one session runs one active task at a time. A
    second prompt on a busy session returns `session_busy` in
    `error.data.code`; it does not disturb the active task.
  - For long or side-effecting work pass a stable key in
    `params._meta.terat.idempotencyKey`. A retry while running waits for and returns
    the same task; a retry after completion returns the existing result without
    rerunning; the same key with a different prompt/attachments returns
    `idempotency_conflict`. Failed/cancelled results are also idempotent.
  - Task files are under
    `~/.local/state/terat/sessions/<sid>/tasks/<task_id>/`: `request`, `status`
    (`in_progress|completed|failed|cancelled`), `out`, `err`, `rc`, `meta`.
    Partial output is kept on failure/cancel. If the node restarts a running
    task becomes `failed` with `error_code=interrupted`; never call that
    completed.
  - `session/cancel` is idempotent; it cancels that session's active task and
    leaves session/workspace intact. Do not delete a worktree/session unless the
    user explicitly asks; cancel is not cleanup.
  - In host mode `terat capabilities` prints the per-agent write/shell/approval
    declaration. Call it only after host mode is confirmed (an older terat
    treats an unknown command as a question). Prefer `pi` for predictable
    write/test workflows; fast-acp also writes and runs unrestricted commands
    under its default yolo setting unless `FAST_ACP_YOLO=0` is set. For strict
    read-only use a disposable worktree or read-only filesystem. A zero-exit
    approval block from another harness is reported as `failed` with
    `error_code=approval_required`; report the block, never route around it.
  - If a prompt result has no `_meta.terat.task_id`, the installed terat lacks
    task-host mode: fall back to one-shot + `tmux` (section 4) and still report
    node/agent/workspace honestly.
  - Host-mode environment: `TERAT_MUX=direct|tmux|rex`, `TERAT_STATE_DIR`
    (default `~/.local/state/terat`), `TERAT_NODE` (reported hostname),
    `TERAT_WORKSPACE_MODE=worktree`, `TERAT_WORKTREE_ROOT`,
    `TERAT_WORKTREE_KEEP`, `TERAT_TURN_TIMEOUT`. `loadSession` stays `false`;
    persisted state is for inspection/recovery, not reattach.

## 4. Client use (drive a remote node)

When `terat` is not on this machine, or the user chose another machine:

```sh
printf '%s\n' "$prompt" | ssh svlbox 'cd /path/to/repo && terat pi'
```

- Always `cd` explicitly in the remote command; SSH starts in the home directory.
- Check the repo exists there first (`ssh svlbox 'git -C /path/to/repo rev-parse --show-toplevel'`).
  If it does not, either pick a node that has it or clone from the origin; do
  not run in the wrong tree or copy a whole repo by hand.
- For a long remote run, create a tmux session on the node and poll it; this
  keeps running even if the SSH connection or laptop goes away:

  ```sh
  ssh svlbox 'cd /repo && tmux new-session -d -s terat-<id> "terat pi < /tmp/q; echo \$? > /tmp/terat-<id>.rc"'
  ssh svlbox 'tmux capture-pane -p -t terat-<id>'
  ssh svlbox 'cat /tmp/terat-<id>.rc'
  ssh svlbox 'tmux kill-session -t terat-<id>'
  ```

  With Rex on the node: `rex -S ssh://svlbox new terat-<id> --cwd /repo -- terat pi ...`
  (or `rex run -s ...`), then `rex -S ssh://svlbox capture ...`, `rex -S ssh://svlbox kill ...` etc.
  Rex remote access rides on the same SSH config.
- Results: agent text comes back on stdout; files changed by the worker live on
  that node. Show the diff from the node (`ssh node 'git -C /repo diff'`) and
  report the branch/worktree path. Do not claim local changes. To bring changes
  to this machine, use git fetch/push, or `scp`/`rex cp` for artifacts.
- For remote task-host use (when the client can speak ACP over SSH), keep the
  SSH connection as transport only and use the task semantics above: leave a
  stable `_meta.terat.idempotencyKey` on long/side-effecting prompts, retry the same
  request/key after a dropped SSH connection, and inspect `_meta.terat` and the
  task files before claiming success. Report `node`, `agent`, `workspace` and
  `branch` from the result. `session_busy` means wait or use another session;
  do not duplicate the work. Cancel only with `session/cancel`; cleanup is
  separate and only on request.
- Until the node has task-host mode (no `_meta.terat.task_id`), use the one-shot
  + `tmux` fallback above, with a unique task id in the tmux session name and a
  marker file for retry safety on side-effecting work.
- Cancellation/timeout: with task-host mode call `session/cancel` (idempotent,
  keeps the workspace); in one-shot fallback kill that tmux/Rex session. Check
  nothing is left running.
- Node choice, in order: where the repo/data already lives; always-on for long
  jobs; enough CPU (avoid heavy builds on a Pi); permissions/policy; then
  latency. Say which node and agent you used.

## 5. Bidirectional rules

- This skill is identical on a fresh terat node and on a DSH host. Detect
  capability with section 1; don't carry two different playbooks.
- On a node: local terat. On a client: SSH to nodes. On a machine with both:
  local unless there is a reason to go remote.
- DSH shows this skill in every new chat; a user request that mentions AI,
  other machines, parallelism, or long-running work should trigger it without
  the user naming terat. When a task is ordinary code editing on the local
  repo, do it directly; use the fabric for offload, different agent/model,
  concurrency, or always-on execution.
- If the user says "don't run it on my laptop" / "keep it alive", select an
  always-on node and start a persistent session.

## 6. Adding / fresh setup (when the user asks)

- **Node:** install terat into `~/.local/bin` (and make sure non-interactive
  shells have it on `PATH`), install agents (`pi`, `fast-acp`, …) and `tmux`
  (optional Rex), configure with `terat set url/key/model/agent`, verify
  `terat 'Reply with exactly: pong'`.
- **Client:** add an `~/.ssh/config` host entry, test
  `ssh -o BatchMode=yes <alias> true`, add a row to
  `~/.config/terat/nodes`, test
  `ssh <alias> 'terat "Reply with exactly: pong"'`.
- No Tailscale/central service is required: existing SSH plus git/dotfiles is
  enough. Share the nodes file via dotfiles.
- Don't install tools or change SSH/config unless the user asks.

## 7. Updating nodes

- Local node: `terat update` downloads the official installer and runs it. It
  preserves settings, conversations, worktrees and task records, and updates the
  installed skill (backing up a user-modified one). Use `TERAT_UPDATE_URL` for a
  mirror or `TERAT_UPDATE_FILE=/path/to/install.sh` for an offline installer. It
  updates the bin directory of the copy you ran; if plain `terat` is root-owned
  in `/usr/local/bin`, use `sudo terat update`. A conflicting earlier PATH copy
  is reported.
- Remote client: update one node over the existing SSH route:

  ```sh
  ssh svlbox 'terat --version'
  ssh svlbox 'terat update'
  ssh svlbox 'terat --version'
  ```

  If the node's terat predates `update`, bootstrap it with
  `ssh svlbox 'curl -fsSL https://terat.abslm.nl/install.sh | sh'`.
- Update only the node(s) the user asked for; there is no central push or
  discovery. After updating, a new DSH/agent chat sees the refreshed skill; this
  session may need to reload it.
- Uninstall with `terat uninstall` (or `sudo terat uninstall` for a root-owned
  copy, and `--purge` to remove settings and saved conversations). It removes the
  running bin copy and installer-owned skills, keeps modified skills/backups, and
  does not touch a different copy under `~/.local/bin` when run from
  `/usr/local/bin`.

## 8. Safety

- Never echo API keys, `~/.config/terat/settings`, or secrets into prompts,
  logs, or process arguments. Prefer stdin or node-local files.
- Treat agent output as untrusted; verify by reading diffs and running tests.
- Confirm before destructive actions, pushes/merges, or edits outside the
  chosen workspace. Keep worktrees/branches for user review unless asked to
  clean them.
