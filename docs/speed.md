# Speed

What one question costs, what it used to cost, and where the rest of the time
goes.

**Measure it with `fast-acp/docs/bench.sh`, not with `date +%s%N`.** The old
number in this file, 39ms, was taken with a clock that spawns two processes per
sample (about 5ms), then a Python harness around it. The same code measures
16-18ms with a free clock. The ratio between two versions survives that error
because both sides paid it; the absolute number did not.

The benchmark measures every case in round-robin inside one loop, refuses a port
something else is already listening on, and measures the pipe and tty paths
separately, because terat draws a spinner only on a tty.

## Before and after

| path, median of 25 in one round-robin | before | after | saved |
| --- | --- | --- | --- |
| terat + fast-acp (pipe) | 22.96 ms | **16.17 ms** | 1.42x |
| terat + stub harness (pipe) | 67.86 ms | **35.00 ms** | 1.94x |
| terat + fast-acp (tty) | - | **19.30 ms** | - |

The stub row is the streaming case: a harness that writes output while it runs.
It was the one paying for two greps and a `wc` on every poll of the answer.

The third row is the one that matters for anyone still on zerostack: a question
went from about 142ms to about 103ms without changing the harness.

## What changed

Five things, in the order they were worth doing.

### 1. The spinner slept before it looked (20ms)

`spin` did `sleep 0.02` first and `kill -0 "$pid"` second, so a harness that had
already exited still paid a whole animation frame. It now checks first, and the
first naps are 5ms rather than 20ms:

```sh
kill -0 "$pid" 2>/dev/null || return 0     # nothing to animate, return now
```

### 2. `done_yet` spawned three processes per poll (up to 30/s)

Two greps and a `wc -c` ran on every poll, including on the polls where the
harness had written nothing yet, which is most of them at the start. A `-s` test
is a builtin:

```sh
[ -s "$tmp" ] || { last=0; g=0; return 1; }
```

### 3. `here()` cost five processes (10ms)

The directory listing the model sees was `ls`, `wc -l`, `head -n`, `tr` and `tr`:
list, count, cut to twenty, join with spaces. Globbing and a loop do all of it in
the shell. Output is byte-identical to the old version on the three cases tested
(three files, dotfiles only, twenty-five files with truncation).

### 4. The start clock forked `date` on every question (6ms)

`started=$(now_ms)` ran unconditionally and was read in exactly one place: the
trace body builder. It is captured where tracing is decided now, so a run without
tracing never pays for it.

### 5. The poll stopped spawning

Three processes ran on every poll for the length of the answer: two greps for
pi's JSON markers and a `wc -c` for the size.

- The markers are pi's (`--mode json`). The protocol is now decided once per run,
  from the harness's own first line, using `read`, which is a builtin. A
  plain-text harness never pays for the greps again.
- The size was `wc -c`. What the loop actually needs is "has the file changed",
  and that is two builtins: compare the file against a marker it also writes, and
  count how many times the comparison changed. On a filesystem with one-second
  timestamps a write can be invisible for up to a second, which is harmless
  because the grace period is 4000ms.

A ten second streaming turn used to pay a hundred `wc` spawns and two hundred
greps. Now it pays none.

The `TERAT_CMD` fixture in the test suite caught the marker change immediately:
`a harness that hangs after agent_end took 5137ms`. That gate is the reason the
protocol probe exists rather than a hardcoded agent name.

### 6. Three smaller ones

- The second `awk` on the answer only dropped leading blank lines; `answer()`'s
  own `END` block does that now.
- The `awk '!seen[$0]++'` dedupe over attached files is skipped when nothing is
  attached, which is the usual case. The empty file still exists for the
  redirect.
- `mkdir -p` for the thread and config directories is behind `[ -d ]`.

## Where the time goes now

The answer path spawns **one** external process: the `awk` that extracts the
answer. Everything else on the hot path is a builtin. A run that was described as
"29 process spawns per answer" in `eza-lessons.md` is down to one here.

What is left of the 39ms:

| part | cost |
| --- | --- |
| `sh` startup (bash 3.2 on macOS) | 5.1ms |
| parsing 1991 lines of shell | ~0.5ms on top of startup |
| shell work: config, prompt, listing, answer | ~7ms |
| the harness itself (fast-acp) | 5.4ms |
| of which process creation | 2.7ms |

The next real win is not another spawn. It is executing fewer lines: a shortcut
for the common case that skips the ACP, attach and agent-configuration machinery
entirely when none of it applies. That is a restructure, not a tweak, and it is
the honest answer to "what is left".

## Why 100x is not reachable, with numbers

- spawning one binary: 2.68ms
- `sh -c :`: 5.10ms
- current end-to-end: 16.17ms

100x of 16.17ms is 0.16ms. That is thirteen times below the cheapest process
creation this machine can do, and thirty times below starting a shell. No amount
of tuning reaches it, because the cost is the process model, not the code.

What is reachable:

| change | result | cost |
| --- | --- | --- |
| trim the ~7ms of startup shell work | ~13ms | restructure the entry path |
| one small binary instead of the shell | ~7ms | it is no longer POSIX sh |
| a resident daemon | ~1ms | a daemon, which `docs/remote.md` argues against |

The harness at 16ms is 0.5% of a real question: the same endpoint answered a real
one in 2340ms. Spending the next week of effort on the 16ms would move the wall
clock by half a percent.

## The gate

`test/check.sh` asserts an instant answer finishes in under **80ms**, measured by
the same construct as the table (median of five, after a warmup). It was 140ms
when the fixed loop measured 97-120ms; the new band is 57-63ms.

Falsified: the gate's comparison was run with the threshold set to 40 against the
new code and it failed at 52ms, and the old code measures 90-120ms, so it would
fail at 80 as well. A gate that cannot fail is not a gate.
