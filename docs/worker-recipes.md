# Worker recipes: scheduling, adapters, PR handoff and configuration

This page turns the field review of terat as a worker layer into concrete
recipes. terat deliberately has no daemon or built-in scheduler
(`docs/remote.md`); it supplies one-shot `terat exec`, ACP task mode, exact task
records and worktrees. The scheduler, adapters and PR opener stay caller-owned
processes or small shell scripts.

## 1. Scheduling one-shot and weekly work

### Semantics to decide before choosing a scheduler

| question | default / recipe |
| --- | --- |
| node reboot | systemd user timer + `loginctl enable-linger`; cron `@reboot`; on macOS launchd or an external login hook. A bare tmux loop does **not** restart by itself. |
| missed occurrence | systemd timer `Persistent=true` runs one missed occurrence after boot; cron does not replay missed runs (use anacron or a startup catch-up hook); tmux loops skip missed runs unless they check a state file. |
| overlap | take a lock before running (`mkdir` lock or `flock -n` where available); `terat acp` also deduplicates the same prompt with `_meta.terat.idempotencyKey`. A scheduler should use a new key per occurrence and reuse the key only for retries of the same occurrence. |
| failed run | command exits nonzero and writes a report/error; systemd `Restart=on-failure` retries a failed service invocation; keep stderr and the task id, never credentials. |
| deadline | `turn_timeout` in terat settings (`TERAT_TURN_TIMEOUT`) for ACP turns; `TERAT_MAX` for idle/stuck plain-text runs. A scheduler's own timeout is still useful as a backstop. |
| reporting | keep stdout structured (`terat exec --json` or the adapter's JSON) and write it to a dated report; send only the report summary to a chat destination. |

### Portable one-shot script

`terat exec` is the lightest form when one answer and no worktree is enough:

```sh
#!/bin/sh
set -eu
LOCK="${TMPDIR:-/tmp}/terat-weekly.lock"
if ! mkdir "$LOCK" 2>/dev/null; then
	printf 'already running\n'
	exit 0
fi
trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT INT TERM

TERAT_TURN_TIMEOUT=900 terat exec --json --agent fast-acp -C /path/to/repo \
	"Run the weekly read-only check in docs/weekly-check.md and report findings." \
	>/var/tmp/terat-weekly-"$(date +%Y%m%d).json"
```

For worktree isolation, task ids, usage records and PR preparation, invoke the
companion adapter instead of `terat exec` (section 2). The scheduler command is
then `delegate --node <node> --repo <repo> --harness scheduler -- "task"` or a
persistent `delegate --serve` job.

`extras/terat-weekly.sh` packages the lock, dated JSON report and one-shot vs
companion-adapter choice:

```sh
extras/terat-weekly.sh --repo /path/to/repo --agent fast-acp \
  --task-file /path/to/task.md --report-dir /var/tmp/terat-weekly
```

It reclaims a stale lock left by a dead process, writes `latest.json` and the
stderr log next to the dated report, and uses `delegate` when installed;
pass `--exec` to force `terat exec --json` on a node without adapters.

### systemd user timer (Linux, recommended where available)

`~/.config/systemd/user/terat-weekly.service`:

```ini
[Unit]
Description=terat weekly worker

[Service]
Type=oneshot
WorkingDirectory=/path/to/worker
ExecStart=/path/to/weekly-worker.sh
TimeoutStartSec=1800
```

`~/.config/systemd/user/terat-weekly.timer`:

```ini
[Unit]
Description=Run terat weekly worker

[Timer]
OnCalendar=Mon 08:00
Persistent=true
RandomizedDelaySec=120
Unit=terat-weekly.service

[Install]
WantedBy=timers.target
```

Enable without staying logged in:

```sh
systemctl --user daemon-reload
systemctl --user enable --now terat-weekly.timer
loginctl enable-linger "$USER"
systemctl --user list-timers terat-weekly.timer
```

`Persistent=true` is the missed-run guarantee. Overlap is normally avoided by
the lock in the script; add `ExecStartPre`/a lock wrapper if the command itself
is not guarded.

### cron fallback

```cron
0 8 * * 1 /bin/sh -c 'mkdir /tmp/terat-weekly.lock 2>/dev/null || exit 0; trap "rmdir /tmp/terat-weekly.lock" EXIT; /path/to/weekly-worker.sh' >>/var/log/terat-weekly.log 2>&1
```

Cron does not replay a missed Monday; for that use systemd `Persistent=true`,
anacron, or an explicit startup catch-up check based on the dated report file.
On macOS cron is often disabled; launchd or a rex/tmux loop with a startup hook
is more reliable, but neither replays a missed occurrence unless the script
checks the last successful date.

### tmux / rex loop fallback

Use only where neither systemd nor cron is available. The loop is not durable
across reboot; install a startup hook or let a reachable caller start it:

```sh
while sleep 60; do
	# Run once per occurrence; the dated marker prevents re-running the same day.
	if [ "$(date +%u%H%M)" = "10800" ] && [ ! -e /tmp/terat-weekly.done.$(date +%F) ]; then
		/path/to/weekly-worker.sh && touch /tmp/terat-weekly.done.$(date +%F)
	fi
done
```

A missed run while the node was down is skipped with this shape. If missed runs
must be caught up, compare the last report date with the expected schedule on
startup.

## 2. Companion adapters

The harness-facing adapters live in the Zevo repository under
[`integrations/`](https://github.com/svliantiss/zevo/tree/main/integrations):

| caller | adapter | notes |
| --- | --- | --- |
| shell, cron, systemd | `integrations/subagent-flywheel/delegate.mjs` installed as `delegate` | JSON result with task id, workspace, branch, exact usage; `--serve` keeps one ACP connection for repeated jobs. |
| generic MCP host | `integrations/subagent-flywheel/mcp-delegate.mjs` | stdio MCP tool `delegate`; uses the persistent connection by default. |
| DeepSeek Harness | `integrations/dsh-terat-delegate` | registers `terat_delegate`, guards native local `subagent`/`subagent_fork` unless `DSH_TERAT_ALLOW_LOCAL_SUBAGENT=1`, supports `DSH_TERAT_SHADOW=1`. |
| Passy | `mcp-delegate.mjs` + `passy-agent-instructions.md` | MCP connection carries Passy org/agent/conversation/turn ids as attribution. |

Adapter environment highlights:

- `TERAT_DELEGATE_BIN` overrides the delegate path; `DELEGATE_HARNESS` sets the
  caller label; `DSH_TERAT_PERSISTENT=0` / `MCP_DELEGATE_PERSISTENT=0` disable
  the persistent connection fallback.
- Attribution env values are `DELEGATE_PARENT_*` or the caller-specific
  `PASSY_*` / `DSH_SESSION_ID` / `MCP_SESSION_ID`.
- Terat host mode accepts `TERAT_ACP_AGENT` and `TERAT_ACP_MODEL` (also in the
  README env table), plus the adapter-only `TERAT_ACP_SKIP_MODELS=1` (skip the
  interactive `/models` catalog) and `TERAT_ACP_SESSION_PREFIX` (unique
  session/worktree/mux prefix for concurrent fresh processes).
- `fast-acp` reads `TERAT_URL`/`TERAT_KEY`/`TERAT_MODEL` (or
  `FAST_ACP_BASE_URL`/`FAST_ACP_API_KEY`/`FAST_ACP_MODEL`); terat sets
  `FAST_ACP_ALLOW=1` and defaults `FAST_ACP_YOLO=1` for its one-shot row.
  `FAST_ACP_YOLO=0` restores its text policy; it is not a sandbox.
  `FAST_ACP_REASONING_EFFORT`, `FAST_ACP_EVENTS_FILE` and
  `FAST_ACP_USAGE_FILE` are documented in fast-acp's README.
- Per-agent write/shell/approval declarations are exposed by
  `terat capabilities`; `docs/harnesses.md` explains the observed quirks and
  the 7 harnesses' commands.

Example one-shot calls:

```sh
terat exec --json --agent fast-acp -C /repo 'Fix the failing test and run it'
terat exec --json --agent pi       -C /repo 'Review the change without editing'
terat exec --json --agent claude   -C /repo 'Explain the failure'
terat exec --json --agent codex    -C /repo 'Inspect the build error'
terat exec --json --agent opencode -C /repo 'Summarise the repository'
terat exec --json --agent dsh      -C /repo 'Check the docs'
```

`fast-acp` is not a sandbox; `TERAT_WORKSPACE_MODE=worktree` (in an ACP client)
is the isolation boundary. An interactive or custom `TERAT_CMD` wrapper can
write `TERAT_EVENTS_FILE` / `TERAT_WORKER_USAGE_FILE` as described in
`docs/harnesses.md`.

## 3. Read-only default and PR handoff

Terat's task mode creates a worktree and branch under `worktree_root` and
returns the workspace, branch and task id. It does **not** commit, push, open a
PR, merge or deploy. This is the safe default: a candidate stays reviewable
until an operator or calling harness names the next step.

A generic handoff after a task completes:

```sh
# 1. Inspect and test in the task's fresh worktree, not the main checkout.
git -C "$workspace" status --short
sh "$workspace/test.sh"

# 2. Commit only intended files, with an explicit author.
git -C "$workspace" add lib/math.sh README.md
git -C "$workspace" -c user.name="terat worker" -c user.email="worker@example.invalid" \
	commit -m "fix: make add use addition"
git -C "$workspace" push -u origin "$branch"
```

Pushing needs a write-enabled deploy key or token on the worker node; read-only
checks need only read access. The calling harness opens the PR and owns merge
and deployment approval. A portable PR request written by the worker can carry
`branch`, `base`, `title`, `body`, `version` and the task id; the Zevo weekly
playbook uses `/home/svlbox/.local/state/zevo-cliproxy-updates/pr-request.json`
with `branch`, `base`, `version`, `title` and `body`.

`extras/terat-handoff.sh` performs only the explicit optional steps: it stages
the named files, commits with a supplied message, pushes only with `--push`,
and writes the PR-request JSON. It refuses `main`, `master` and `staging`
branches and never merges or deploys:

```sh
TERAT_TASK_ID="$task_id" extras/terat-handoff.sh --workspace "$workspace" \
  --base staging --title "chore: update dependency" --version 1.2.3 \
  --files "Dockerfile docker-compose.yml docs/update.md" \
  --message "chore: update dependency" --push \
  --request-file /var/tmp/terat-pr-request.json
```

Cleanup after review:

```sh
# Remove the worktree and its branch once the PR is reviewed or rejected.
git -C "$repo" worktree remove "$workspace"
git -C "$repo" branch -D "$branch"
```

`worktree_keep=1` keeps worktrees and branches (default). `worktree_keep=0`
(`TERAT_WORKTREE_KEEP=0`) removes the worktree when the ACP process exits,
discarding its uncommitted contents; use it only for disposable work.
Never remove a worktree while its task is `in_progress`; removing a worktree
containing uncommitted changes requires `git worktree remove --force` and
loses the review candidate.

## 4. ACP client and diagnostics

`docs/automation.md` documents the request/notification shape and a complete
two-session loop. The trap to avoid: match JSON-RPC responses by `id`, collect
`agent_message_chunk` notifications by `sessionId`, and keep stdin open until
the turn's response arrives — the final chunk is written **before** the
response, so a client that reads only the response text loses the answer.
`session/cancel` cancels the active turn and returns `stopReason: "cancelled"`;
failed or cancelled task directories keep the request, status, partial output,
stderr, rc, meta and final `usage.json`/`events.jsonl` for inspection.
Cancellation is per ACP connection (`session/cancel` notification with the
session id); `extras/terat-wait.sh TASK_ID` is the reference status/wait command
for callers that already hold a task id:

```sh
extras/terat-wait.sh --timeout 900 "$task_id"
```

`extras/terat-acp-client.py` is an optional Python reference client (not part
of the sh+awk product) that demonstrates the full loop: initialize, worktree
session, streaming chunks, attribution/idempotency metadata, timeout
`session/cancel`, and the final task/usage JSON.

Task failure classification is in `meta`/`usage.json` (`error_code`, status) and
the agent's `err`; if an agent exits 127 or says it is not installed, the task
is classified `agent_not_found`; an approval block becomes
`approval_required`. Mismatched or unattributed provider usage should be
treated as a telemetry gap, not inferred silently.

`usage.json` now also carries `provider` (the endpoint host terat actually
called), `endpoint` (credentials/query/fragment stripped), `total_tokens`
(prompt + completion), `execution_ms` (wall minus queue and setup),
`failure_phase` (`setup`, `turn`, `agent`, `recovery` or `run`),
`last_tool` (last tool_call event when the agent emits events) and
`error_excerpt` (the first line of the task error file, when present). The
agent's full stderr remains in the task's `err` file.

## 5. Setup checklist

1. Install terat (`install.sh`), restart the shell, and run
   `terat set url ...`, `terat set key ...`, `terat set model ...`, then
   `terat capabilities`.
2. Install one agent binary and run `terat exec --json --agent <name> -C /repo
   "Answer only READY"` before scheduling work.
3. Configure the worker node's `~/.config/terat/settings` with mode 600;
   keep keys out of prompts, reports, logs and command arguments.
4. For remote work, allow non-interactive SSH (`BatchMode=yes`), record host
   keys in `known_hosts`, and give the node read access to the repository.
5. For PR preparation only, add a write-enabled deploy key limited to the
   update branch; leave merge and deployment approval with the operator.
6. Run the weekly command by hand once, verify the task directory and report,
   then enable the scheduler and inspect `systemctl --user list-timers` /
   the launchd/cron status.

## 6. Trust and security model

Terat has no central service or network listener. Anything with the invoking
user's local shell or SSH access can launch an ACP session, cancel a turn on
its own connection, read task records, and (with filesystem/git permission)
remove a worktree. There is no built-in identity or ACL layer; use OS users,
SSH keys/`known_hosts`, filesystem modes (`umask 077` for task state) and
GitHub deploy-key scope as the boundary. Provider keys live in the worker's
`~/.config/terat/settings` (mode 600) or process environment and must not be
copied into prompts, reports, task metadata or CLI arguments. A write deploy
key should be limited to the update branch; PR creation belongs to the calling
harness and merge/deployment approval stays with the operator. `worktree_keep=0`
deletes uncommitted work on exit, so use it only for disposable runs.
