# fx against terat: measured overhead and speed

Everything here was measured on this machine, an Apple M1 Pro with 8 cores, macOS,
`TERM=xterm-256color`. Every number is a median over the stated number of runs,
timed with `time.perf_counter()` around `subprocess.run`, after a warm-up of at
least 8 runs to remove first-run page cache effects.

The fx binary is the real release, not a rebuild:

```
fx-macos-aarch64.tar.gz  v0.0.18
sha256 f37eea7eaf248f7a75765fc3f71be77bcfbc43eaef5cbe76d721dadb97479cfe
         (matches the published .sha256)
fx: Mach-O 64-bit executable arm64, 7,200,112 bytes
```

terat is the installed copy at `~/.local/bin/terat`, byte-identical to the
checkout.

## The headline: what is actually being compared

These tools do not do the same work, so a single "fx is 4x faster" number would be
a lie. What can be compared meaningfully:

1. **Process startup**: from `fork` to a printed version string.
2. **Shell startup cost per command**: the thing fx engineered away.
3. **Fixed per-answer overhead**: what each adds before a model is involved.
4. **Disk footprint** and **dependency count**.

What cannot be compared: end-to-end time to an answer. That is a model's latency,
not the tool's. terat measured 179 ms against a stub agent that answers
instantly; against a real model it is seconds. No harness can separate those
honestly, so this document does not try.

## 1. Process startup

| Command | Median | Note |
| --- | --- | --- |
| `/usr/bin/true` | 2.58 ms | the floor: fork and exec of a C binary |
| `fx --version` | **4.04 ms** | 1.5 ms above the floor |
| `fx help` | **4.10 ms** | no config read, by design |
| `fx status --json` | 95.86 ms | reads config and status |
| `/bin/sh -c true` | 5.15 ms | the floor for a script |
| `terat --version` | **17.32 ms** | 12 ms above the sh floor |

fx starts in 4 ms. terat starts in 17 ms. fx is **4.3x faster to start**.

This is not because Zig is magic. It is 1.5 ms above a bare C binary, which is
about as close to the floor as a real program can get. terat is 12 ms above
`sh -c true`, and I measured what the 12 ms is:

```
sh -n tiny (1 line)                   4.99 ms
sh -n terat (1629 lines)              6.84 ms    parse cost: 1.9 ms
sh terat --version                   16.44 ms
```

So parsing 1629 lines is only 1.9 ms. The rest is the top-level work terat does
before it dispatches on `$1`, and I timed each piece:

```
sh -c 'x=1'                           4.78 ms
sh -c 'mkdir -p .../.terat'           6.67 ms    +1.9 ms
sh -c 'x=$(date +%s%N)'               8.32 ms    +3.5 ms
```

Two command substitutions and a `mkdir` happen on **every** invocation, including
`--version`:

* `terat:19`, `started=$(now_ms)`, which shells out to `date`
* `terat:20`, `mkdir -p "${thread%/*}"`, which creates `~/.terat/` before
  knowing whether this invocation needs it

That is roughly 5 ms of the 12 ms, spent before argument parsing. It is not a
bug, and for an interactive tool 17 ms is imperceptible. But it is the honest
explanation, and it is fixable if `--version` ever matters in a hot loop.

**Verdict: fx wins decisively, and the reason is architectural.** No interpreter
and no top-level work can beat a compiled binary on startup. terat cannot win
this and should not try.

## 2. Shell startup per command: the real story

This is where fx's engineering actually pays, and the single most important
number in this document.

A shell that loads your `.zshrc` pays for it every time it starts:

| Shell startup | Median | What it loads |
| --- | --- | --- |
| `/bin/zsh -f -c true` | 5.34 ms | nothing, no rc |
| `/bin/zsh -i -c true`, synthetic heavy rc | 15.83 ms | 400 aliases, 300 functions, 40 PATH edits |
| `/bin/zsh -i -c true`, your real `~/.zshrc` | **360.35 ms** | 342 lines, starship, atuin, fzf, autosuggestions, syntax highlighting |

**360 ms.** Not 15 ms. The shell is not slow; the plugins are. The synthetic rc
with 700 aliases and functions costs 10.5 ms, but the real one with starship and
atuin costs 360 ms, 34x more. Every fresh login shell in your environment costs a
third of a second.

Now the two designs:

* **fx** runs the startup files **once per process** and reuses a snapshot. CI
  asserts this: `.rc_loads == 1` across **100** shell calls
  (`.github/workflows/bench.yml:216`). So 100 commands cost 360 ms of shell
  startup in total, about 3.6 ms each.
* **terat** is one process per question, and ask mode `exec`s a login shell
  (`terat:1261`, `exec "${TERAT_SHELL_BIN:-/bin/zsh}" -l`). But that is the bare
  shell path, not the question path. The question path does not start a shell per
  command, because terat runs no commands of its own; the agent it talks to does.

So the honest reading: **fx's 360 ms saving applies to the agent's tool calls,
not to fx's own startup.** For terat the equivalent cost is paid by whichever
harness runs the commands, which is why terat's own overhead is only 179 ms
against a stub. terat never needed this optimisation because it never runs shell
commands itself.

**Verdict: fx is dramatically faster at the thing it does, and terat never had
that thing to do.** If terat ever gains a "run this command" mode, this is the
design to copy, and the cost of not copying it is 360 ms per call in this
environment.

## 3. Fixed per-answer overhead

The number that matters for "how long does terat take to answer". I stubbed the
agent with `TERAT_CMD` so no network and no model is involved.

| Run | Median | Breakdown |
| --- | --- | --- |
| `terat hello`, stub agent that answers instantly | **178.1 ms** | see below |
| `terat hello`, stub agent that sleeps 150 ms | **300.1 ms** | +122 ms, tracks the agent |
| `terat --version` | 17.3 ms | no agent |

Instrumenting the front and back of the agent call with timestamps:

```
terat wall total:       177.33 ms
time before agent ran:   59.60 ms
agent itself:             3.73 ms
tail after agent:       114.01 ms
```

**114 ms after the agent has finished.** That is not the model, and it is not
network. It is `spin()` (`terat:1326`), which redraws a progress spinner and
polls with `sleep 0.1`:

```sh
while kill -0 "$pid" 2>/dev/null; do
    for f in $frames; do
        sleep 0.1 2>/dev/null || sleep 1
        kill -0 "$pid" 2>/dev/null || return 0
        spin_draw "\r\033[K$f "
        if done_yet; then
            : >"$tmp.stopped"
            stop_child
            return 0
        fi
    done
done
```

The proof that this is poll granularity rather than real work: an instant agent
gives 178.9 ms and a 150 ms agent gives 300.1 ms. The difference is 121 ms for
150 ms of agent sleep, because a fast finish still waits for the next 100 ms
tick.

And it happens even when nothing is drawn. `spin` is called unconditionally at
`terat:1454`, with stdout redirected to a pipe in my test, so a non-interactive
run pays the full 100 ms for a spinner no one can see.

That is a real cost. Removing it took three attempts, and the first two were
wrong.

**Attempt 1, poll 10x faster when there is no terminal to draw on.** Faster
polling does not work here at a 10ms interval: `sleep 0.01` actually sleeps 15ms
on this machine because process spawn dominates, and `done_yet` runs three
`grep` calls per iteration.

```
100 x sleep 0.01      1660 ms   (16.6 ms each)
100 x grep (22 bytes)  234 ms
100 x wc -c            187 ms
```

**Attempt 2, `[ -t 1 ] && spin`.** Looked like a one line win: 176 ms to 74 ms
against a stub that exits immediately. It is wrong, and the suite caught it.
`spin` is not only an animation; it is the supervisor that notices `agent_end`
and stops a harness that lingers after answering. With the guard in place, a
harness that printed `agent_end` and slept 5s took 5085 ms instead of 1066 ms.

**Attempt 3, which works: do not sleep before the first check.** The loop was

```
sleep 0.1
kill -0 "$pid" || return
spin_draw ...
done_yet && stop
```

so the first thing it did was sleep, and an answer that had already arrived
waited a whole frame. Polling at 20 ms for the first 1.2 s, then 100 ms, costs
nothing extra on a long turn:

```
instant answer, median of 40:   160 ms  ->  78 ms   (75 ms with no spinner at all)
10s turn, CPU:                  0.7 s   ->  1.2 s
```

That required one other change. `done_yet` used to declare an answer finished
after 40 quiet *polls*, which was 4 s at 0.1 s and became 0.4 s at 0.02 s, and
cut off a test harness that printed a line, waited 2 s, then printed another.
The grace is now `TERAT_GRACE_MS` of quiet time, so the interval can change
without changing what the grace means.

fx has no equivalent: `fx ask` writes its answer and exits, and its own overhead
in the same measurement is the 4 ms startup plus the model.

## 4. Disk and dependencies

| | fx | terat |
| --- | --- | --- |
| Shipped size | 6.9 MB binary | 81.1 KB of shell |
| Download | 4.5 MB archive | a few KB, or one `curl` of a script |
| Build time | minutes (`zig build`) | none |
| Third party deps | **0** | **0** |
| Runtime needed | none | `sh`, `awk`, `grep`, `sed`, `od` |

terat is **85x smaller**. fx needs no runtime either, which is its genuine
triumph: a 1.3 million line program with an empty `.dependencies` and no
interpreter.

The tradeoff is legibility. terat's whole program is 1629 lines a person can read
in an afternoon. fx's `src/core/` alone is 915,221 lines across 738 files, and
nine of its modules are each larger than all of terat.

## Summary

| Dimension | Winner | Margin |
| --- | --- | --- |
| Process startup | **fx** | 4.0 ms vs 17.3 ms, 4.3x |
| Shell startup per command | **fx** | 3.6 ms amortised vs 360 ms per fresh shell |
| Per-answer fixed overhead | **fx** | ~4 ms vs 178 ms (terat's 114 ms spinner poll) |
| Answer latency | neither | a model decides it |
| Install size | **terat** | 81 KB vs 6.9 MB, 85x |
| Build step | **terat** | none vs `zig build` |
| Dependencies | tie | both zero |
| Readability | **terat** | 1,629 lines vs 1,293,207 |

fx is faster on every axis that a compiled binary wins, and it earned those wins
with real engineering rather than luck. terat is not competing on that axis. Its
bet is that a person can read it, audit it, and fix it in place, and that it runs
on a machine with nothing installed.

The one performance finding terat should act on is its own: **110 ms of every
piped answer is a spinner polling in 100 ms steps while drawing nothing.**

## What terat actually changed as a result

Four changes were made. Two earlier attempts at the spinner were measured,
found wrong, and reverted.

| Change | Effect | Gate |
| --- | --- | --- |
| `--version` answered before `date` and `mkdir` | 17.3 ms to 5.4 ms, at the `sh` floor | timing under 15 ms, plus a probe that the thread directory is not created |
| `cwd` validated in ACP `session/new` | a numeric, relative, or nonexistent `cwd` is refused instead of silently ignored | five refusal cases, each asserting its own message, plus a real directory that must still work |
| `terat.zsh` calls guarded with `command` and `builtin` | a user's `alias tail='tail -r'` no longer reverses an answer | the guarded calls must still be present in the output helpers |
| the spinner poll: 20 ms while an answer is imminent, then 100 ms, and a check before the sleep | instant answer 160 ms to 78 ms | a median-of-five latency gate under 140 ms, which the pre-fix code fails |
| the spinner grace: `TERAT_GRACE_MS` of quiet time instead of 40 polls | the poll rate can change without shortening the grace | the 2 s-gap harness test, which the first attempt broke |

The spinner was the largest single number in this document, and it is the one
that took three attempts. The first two are described above because both looked
correct and both were caught by a test rather than by reasoning.

## How to reproduce

```sh
# get the same binary
curl -L -o fx.tar.gz https://github.com/vercel-labs/fx/releases/download/v0.0.18/fx-macos-aarch64.tar.gz
tar xzf fx.tar.gz

# the number that matters most
time /bin/zsh -i -c true          # your rc, per invocation
time /bin/zsh -f -c true          # no rc

# terat's fixed overhead with no model
TERAT_CMD=/usr/bin/true sh ./terat hello
```
