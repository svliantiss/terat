# Flywheel benchmark

`test/flywheel-bench.py` measures delegated worker tasks with exact attribution
from terat's task `usage.json`. Every task is one terat ACP task through the
generic `delegate` adapter on a fresh worktree; the worker uses the configured
node and agent (default `fast-acp`). Reports are retained under
`research.local/bench/flywheel/` (`latest.json`, `latest.md`, and a timestamped
pair) so before/after comparisons use the same tasks and quality gates.

## Run

```sh
# On a machine with ~/.local/bin/delegate installed; the fixture is created on
# the node (default /tmp/terat-flywheel-fixture), and worktrees stay for review.
test/flywheel-bench.py --node svlbox --agent fast-acp

# A subset or repeat, comparing before/after a worker change:
test/flywheel-bench.py --node svlbox --tasks read-only,review,long-context --repeats 2
test/flywheel-bench.py --node local --agent pi --tasks all --out /tmp/pi-bench
```

Options: `--node NAME` (empty uses `FLYWHEEL_NODE` or the terat node selection),
`--agent`, `--model`, `--tasks` (comma list or `all`), `--repeats`, `--repo`
(existing repo instead of the fixture), `--fixture-repo`, `--workspace-mode`,
`--timeout` seconds, `--out DIR`, `--no-setup`.

Environment overrides: `FLYWHEEL_DELEGATE`, `FLYWHEEL_NODE`, `FLYWHEEL_AGENT`,
`FLYWHEEL_MODEL`, `FLYWHEEL_REPO`, `FLYWHEEL_FIXTURE`, `FLYWHEEL_OUT`,
`FLYWHEEL_TIMEOUT`.

## Tasks and quality checks

| Task | Worker prompt (shortened) | Quality gate |
| --- | --- | --- |
| `read-only` | read the codename from README | answer contains `OSPREY-42` |
| `multi-file` | fix the failing test, update README, run test | `./test.sh` exits 0 and diff has ≥ 2 files |
| `debug` | find and fix the failing test with the shell | test exits 0 and tool_calls ≥ 1 |
| `review` | review the shell library without editing | answer names the bug and diff files = 0 |
| `long-context` | find the sentinel line in a 2000-line file | answer contains line `1234` |
| `concurrent` | two independent tasks in parallel worktrees | both succeed and expected answers match |

The report keeps per-task `task_id`, worktree `workspace`, `branch`, runner
wall time, task `wall_ms`/`queue_ms`/`setup_ms`, model calls, tool calls,
prompt/cached/completion tokens, retries and diff summary. A failing quality
gate makes `RESULT=FAIL` and exits nonzero; a rejected experiment is retained
as its own report file.

## Flywheel protocol

1. Pick one hypothesis and one named metric (e.g. fewer tool round trips, higher
   cache-read share, lower setup time).
2. Run the suite before and after on the same node, repo, agent and task set.
3. Keep the change only when the measured metric improves and no quality gate
   or success count regresses. Record rejected hypotheses with their report.
4. Feed the confirmed improvement into the next baseline.

The latest baseline table is in `docs/flywheel-baseline.md`; raw reports are
retained on the machine that ran them.

## Cross-harness comparison

`test/flywheel-compare.py` runs the same fixture tasks on this host through
terat's delegate adapter and external harnesses (`llx`, `hax`, OpenHands CLI)
so a speed change can be checked against real alternatives rather than only
against the previous terat run. It retains per-section timings (startup,
task wall, model, tool/other, calls, token classes) under
`research.local/bench/flywheel-compare/`.

```sh
test/flywheel-compare.py --harnesses terat,llx,hax,openhands \
  --tasks read-only,multi-file,debug,review,long-context
```

The external binaries are expected at `/tmp/comp/{llx,hax,openhands}` for the
comparison runner; the report never contains the endpoint key.

The harness matrix can include terat with every built-in agent plus a direct
fast-acp one-shot run:

```sh
test/flywheel-compare.py \
  --harnesses terat,terat-pi,terat-codex,terat-grok,terat-zerostack,terat-dsh,fast-acp,llx,hax,openhands
```

The same-harness wrapper rows (`terat-llx`, `terat-hax`, `terat-openhands`) use
the Python `TERAT_CMD` wrappers under `test/harness-wrappers/` so terat's
session/worktree/task path wraps the exact harness that is also measured
directly. The wrappers add ~20–30 ms Python startup and write exact usage/tool
events into terat's task record. For OpenHands, CLI initialization happens
inside the wrapped worker's task wall (it is counted in the total runner, not
in terat's small startup/client column); compare total runner for fairness.
Direct harness runs execute in a fresh copy prepared outside the measured
interval, while terat creates its worktree inside the task interval.

```sh
test/flywheel-compare.py \
  --harnesses terat,terat-zerostack,terat-dsh,terat-llx,terat-hax,terat-openhands,fast-acp,llx,hax,openhands
```

Reasoning is not "off" on this endpoint: it always reasons and accepts only
low/medium/high effort. The runner therefore pins `low` where a harness can
pass an effort (fast-acp, terat fast-acp/pi/codex, llx, hax) and records the
effective `thinking` value for the others. Terat adapter runs use the
persistent `delegate --serve` connection by default; set
`COMPARE_TERAT_PERSISTENT=0` to measure the per-task CLI path.
