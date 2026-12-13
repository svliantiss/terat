# Speed

What one question costs, what it used to cost, and where the rest of the time
goes. Every number here was measured on this machine, interleaved (A run, B run,
A run, ... in one loop), because sequential timing on this laptop lies by up to
2x when a fan turns on.

Reproduce with `TERAT_TRACE=off` and an instant endpoint, which is what these
numbers are: the harness answers in 4ms, so what is being timed is terat.

## Before and after

| path | before | after | saved |
| --- | --- | --- | --- |
| terat + stub (`TERAT_CMD`) | 64.3 ms | **43.4 ms** | 1.48x |
| terat + fast-acp | 69.9 ms | **39.3 ms** | 1.78x |
| terat + zerostack | 142.4 ms | **102.6 ms** | 1.39x |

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

### 5. Three smaller ones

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
| `sh` startup (bash 3.2 on macOS) | ~5ms |
| parsing 1974 lines of shell | ~2.4ms |
| shell work: config, prompt, listing, answer | the rest |
| the harness itself (fast-acp) | ~4ms |

The next real win is not another spawn. It is executing fewer lines: a shortcut
for the common case that skips the ACP, attach and agent-configuration machinery
entirely when none of it applies. That is a restructure, not a tweak, and it is
the honest answer to "what is left".

## The gate

`test/check.sh` asserts an instant answer finishes in under **80ms**, measured by
the same construct as the table (median of five, after a warmup). It was 140ms
when the fixed loop measured 97-120ms; the new band is 57-63ms.

Falsified: the gate's comparison was run with the threshold set to 40 against the
new code and it failed at 52ms, and the old code measures 90-120ms, so it would
fail at 80 as well. A gate that cannot fail is not a gate.
