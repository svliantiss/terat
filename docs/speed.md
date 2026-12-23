# Speed

What one question costs, what changed on 2026-12-16 through 2026-12-21, and
what the remaining floor is.

The numbers below are measured against the real `fast-acp` binary and its
`examples/fake_model` endpoint, with tracing off, no `.env`, a 485-line thread
fixture and the same machine for both sides. They are not a lab variant: the
new side includes the private run directory and the other lifecycle changes in
this pass. Old is commit `78a3b87`; new is the working tree after the changes
below. Pipe and pty are separate harnesses, 60 interleaved runs each, reported as
medians.

| path | before | after | saved |
| --- | ---: | ---: | ---: |
| terat + fast-acp (pipe) | 33.38 ms | **29.00 ms** | 4.38 ms, 13.1% |
| terat + fast-acp (pty, COLUMNS unset) | 38.38 ms | **33.74 ms** | 4.64 ms, 12.1% |

The zsh wrapper now also exports its live `COLUMNS`; that was measured
separately in the earlier lab runs and was not in this pty harness. The old
"16.17 ms" figure in this file was from a different setup and is not comparable.

The ACP handshake (initialize + session/new + a cancel notification) was
measured separately at 100 interleaved runs each side: **60.43 ms old vs
60.54 ms new**, i.e. unchanged. The ACP changes in this pass are correctness
(no invalid reply to a cancel notification), not a speed claim. The extra
`mktemp` for the private run directory replaces the old ACP `mktemp`; the ACP
scratch uses the run directory itself so there is no extra `mkdir`.

## Second pass: shell activation and the question path

The first table measured `78a3b87` to the working tree before this pass. This
pass starts at the committed tree `65c437e` and compares it with the working
tree after the changes in sections 8-12. The same machine, fake endpoint,
485-line fixture, tracing off, and separate directory trees for both sides.
Question rows are 60 interleaved runs. The shell rows are medians of six
alternating batches of ten fresh pty processes each; a process includes its
exit, so the cleanup after `source` is in the number. The raw row is explicit
`_terat_raw` in an interactive shell, six alternating batches of 20 runs.

| path | before | after | saved |
| --- | ---: | ---: | ---: |
| terat + fast-acp (pipe) | 34.34 ms | **28.53 ms** | 5.81 ms, 16.9% |
| terat + fast-acp (pty, COLUMNS unset) | 40.87 ms | **34.86 ms** | 6.01 ms, 14.7% |
| zsh bare, interactive `-c :` | 8.19 ms | **8.06 ms** | baseline |
| source terat.zsh (capture enabled) | 66.98 ms | **18.85 ms** | 48.13 ms, 71.9% |
| source terat.zsh (`TERAT_RAW=''`) | 24.11 ms | **18.55 ms** | 5.56 ms, 23.1% |
| source terat.zsh + terat-hints.zsh | 72.70 ms | **20.01 ms** | 52.70 ms, 72.5% |
| explicit raw relay setup | 40.31 ms | **19.84 ms** | 20.47 ms, 50.8% |

The old default started the capture relay at source time; the new default does
not, which is the bulk of the 48 ms. The remaining 5.6 ms under `TERAT_RAW=''`
is the `mkdir`, `find`, and two command substitutions that used to run at every
interactive shell start. Hints now add about 1.2 ms over terat.zsh alone, where
they added 5.7 ms. A real question still pays the agent's own startup, which
dominates the table; the startup comparisons here only isolate terat.

## Second-pass changes (8-12)

### 8. Question path cleans up once (2026-12-16)

A private run directory was removed three times on every question: once after
the attachment list, once in `tmp_files`, and again in the EXIT trap. `run_cleanup` is now
idempotent (it clears `run_dir` after the one `rm -rf`), the separate `rm` of
the attachment list is gone, and the measured pipe run went from **34.34 ms to
28.53 ms** and the pty run from **40.87 ms to 34.86 ms**. `test/check.sh` now
shims `rm` and fails if one answer spawns more than one.

### 9. zsh activation does not start capture or spawn at source

Sourcing was 66.98 ms with capture enabled, 24.11 ms with it disabled,
and 72.70 ms with hints. The new path is 18.85 ms, 18.55 ms, and 20.01 ms.

- `_terat_raw` (the pty + `tee` relay) is no longer called at source time. On
  the first normal command, `_terat_raw_ensure` starts it. `terat ...` and TUI
  commands do not need the relay, and the test covers both.
- `mkdir` and `find` are gone from source time. The thread directory is created
  when a command writes to it, and old threads are selected with the glob
  qualifier `(N.mh+48)` so there is no process at all when there is nothing to
  prune.
- `zsh/stat`, `zsh/files`, and `zselect` are loaded on first use. The normal
  startup path no longer loads `zsh/stat`; `zsh/files` loads when `_terat_rm` is
  first needed, including the Tab-binding capture.
- The two source-time command substitutions are gone. `_terat_expand` assigns
  directly, and `_terat_tab_prev` captures `bindkey '^I'` through a temp file
  and `read`, removing the substitution fork.
- The capture relay's own setup also uses the builtins: `_terat_clean`,
  `_terat_grab`, `_terat_raw`, and `_terat_accept` use `_terat_rm`/`_terat_mkdir`
  from `zsh/files`, and polling uses the `zselect` builtin sleep. Explicit relay
  setup went from **40.31 ms to 19.84 ms**. The first normal command pays this
  setup, not every new terminal.

### 10. Hints install loads the hook helper only when it is needed (H2)

`bindkey '^I'` was captured with a command substitution (~1.2 ms at startup);
it now writes to a temp file that `read` consumes and `_terat_rm` removes
(~0.3 ms once `zsh/files` is loaded). `add-zle-hook-widget` was autoloaded and
called on every install, even when the `zle-line-pre-redraw` widget was absent
and there was nothing to chain; that autoload costs about 2 ms. It is
now loaded only when the widget table actually has `zle-line-pre-redraw`
(checked through `zsh/zleparameter`, a microsecond module load); otherwise
`zle -N zle-line-pre-redraw` is bound directly. With a host hook present the
helper path is still used, so syntax highlighting still composes. Hints startup
went from **72.70 ms to 20.01 ms** in the full tree comparison; isolated against
the new terat.zsh, the hints file now adds **about 1.2 ms** instead of **about
5.7 ms**. The existing host-safety test and a new bare-install test both pass.

### 11. The prompt wrapper does not capture starship outside ask mode

`_terat_render` now runs starship directly and prints its output when
`TERAT_MODE` is unset; the old path always did `p=$(starship)` and printed `$p`,
creating a pipe or temp-file capture even when the text was unchanged. This was a
small difference per prompt (about 12.9 to 12.7 ms in a standalone pty
measurement, within variation), so the claim here is only that the capture is
gone and a test asserts starship inherits its caller's stdout. The ask-mode
path still captures the output because it has to substitute `_terat_render`'s
result.

### 12. `!cmd` reads the capture offset without a subshell

The bang path used `local off=$(_terat_bytes)`. `_terat_bytes` sets `REPLY`
and prints nothing, so `off` was always empty (zero) even when the relay file
already had bytes from earlier commands; the restructure had introduced this
subshell, which also removed the builtin benefit.
It now calls `_terat_bytes` and reads `$REPLY`, which keeps the offset correct
without a subshell. The bang-clean pty test now seeds the relay file before `!`
and fails if the new command's output block is missing or if the old marker
reappears in it; it fails on `65c437e` and passes on the working tree.

## First-pass changes (1-7)

### 1. fast-acp gets the prompt on stdin (T9)

`fast-acp -p {}` became `fast-acp -p`. fast-acp already reads the question from
stdin when the argv question is empty, so this removes terat's `prompt=$(cat)`,
the subshell and the argv rewrite. Both pipe and tty output were compared with
the old command; they match. See [harnesses.md](harnesses.md).

### 2. Plain answers are read with shell builtins (T5b)

A harness that speaks plain text used to go through `answer()`'s awk on every
question. The answer path now sets the protocol from the first line at answer
time too, and reads a plain answer with `while read` instead. JSON streams still
use the awk parser. A mixed stream now prefers the parsed structured message
over stray plain lines, which is the correct answer when a harness writes both.

### 3. One awk keeps the last 200 thread lines and cleans them (T3)

`tail -n 200 "$thread" | clean` was two processes. `clean` now reads the file,
keeps a 200-line ring in awk and applies the same DSML filter. The harness input
was byte-compared against the old pipeline on a 500-line thread.

### 4. A short tty answer does not call fold (T8)

The tty print path reads the width from `$COLUMNS`, or takes `stty size`'s
second field with shell expansion instead of `stty | awk`, and only runs
`fold` when a line is actually wider than the terminal. Output was compared for
short, long, multiline, tab and non-ASCII answers at no `COLUMNS`, 40 and 80.

### 5. Non-tty fast-acp waits directly (T1, conditional)

A non-tty fast-acp run has no spinner to draw; its one-shot child exits when the
answer is done, so terat waits on the pid and keeps the watchdog for timeouts.
The other agents keep the poll loop for early endpoint-error stop and pi keeps it
for `agent_settled`. This is deliberately narrower than the lab candidate: the
early-stop test still uses a harness that hangs after `agent_settled`, and a
general direct wait would lose it.

### 6. Architecture changes that cost or save a little

- One private `mktemp -d` run directory owns every temp file, including
  generated provider configs and ACP scratch. It costs one `mktemp` spawn on
  every question; it is included in the new numbers.
- Built-in agents pass paths and model ids through a newline argv file when an
  optional argument is present, so a path with spaces is one argument and a
  model/brace literal does not switch on `{}` mode. `TERAT_CMD` keeps its
  documented word splitting.
- The watchdog has its own change marker, so it and the display loop no longer
  hide each other's changes. Markers are created before the child starts.
- The checkout `.env` is parsed per key; a real environment value wins for that
  key, and CRLF and a final line without a newline are handled. It is opt-in
  since the fourth pass below.

### 7. Hints typo search passes the candidate array directly (H1)

The old path built the known-command list with `print -l | sort -u` in the
caller and piped it through another `print -l | awk` in `_terat_hint_closest`.
The caller now deduplicates the zsh array and passes it in the environment;
`awk` splits it itself, so neither `print` nor `sort` runs. A here-string was
tried first: it avoids the two old processes but creates a temp file, and moving
the array through the environment measured slightly faster still (`awk -v`
cannot carry the newlines). Measured interleaved on this machine (median of 9
batches of 20 runs, `zsh -f`, `gti` against the full name set): the full typo
rule went **18.5 ms → 15.7 ms** with the base PATH (1,416 command names) and
**24.7 ms → 22.2 ms** with Homebrew on PATH (2,221 names). The correction stays
`git status`.

## Third pass: the terminal renders the fast-acp stream (2026-12-18)

The answer path used to wait for the harness to exit. fast-acp was already
streaming chunks to stdout, but terat only printed the parsed answer at the end;
with `TERAT_LIVE=off` nothing was visible until exit. fast-acp now writes a
small framed stream (`L` complete line, `P` partial, `T` tool-turn end, `F`
final end) to `FAST_ACP_FRAMES`, and a tty-only terat loop renders committed
lines above the spinner as they arrive. A tool-turn preamble is retracted on
`T`; the final answer is kept on `F`. Raw stdout remains the answer of record,
and non-tty runs, other agents and `TERAT_CMD` do not set or read frames.

Measured in a 90×24 pty, 6 interleaved runs each, a stub fast-acp that writes
its first complete line at 0.3 s and its second at 1.9 s (so exit is about
2.0 s):

| path (pty, `TERAT_LIVE=off`) | first complete answer line | exit | line before exit |
| --- | ---: | ---: | ---: |
| old `414a908` | 2.00 s (1.98–2.05) | 2.01 s | 0.01 s |
| new working tree | **0.46 s** (0.44–0.47) | 2.07 s | **1.61 s** |

The old run printed the answer only at exit. The new run showed it 1.6 s before
exit at the same total duration, which is the perceived-speed win: the answer
is readable while the harness is still working.

Fast-acp pays for the framed stream only when a terminal client asks for it.
With the instant fake endpoint, 25 interleaved samples of `fast-acp -p q`:
**5.07 ms** median without `FAST_ACP_FRAMES`, **5.27 ms** with it (min 4.61 vs
4.79), a 0.20 ms cost on a tty streaming run; non-tty uses no frames. The
`terat` pty test also asserts the final grid has the header once, both lines
once, and that a tool-turn preamble is not left behind; it fails on the old
terat.

The fast-acp companion change in the same pass reuses one HTTP client across
ACP prompts. The fake endpoint counted **2 connections for 2 prompts** before,
and **1** after; `test/acp.py` asserts one. That removes a client build and a
TCP/TLS handshake from every prompt after the first in an editor session. The
one-shot startup profile is unchanged: `/usr/bin/true` 2.79 ms, `sh -c :`
5.27 ms, fast-acp with the fake endpoint 5.07 ms median. Building at
`opt-level = 3` measured 4.73 ms against 4.79 ms for `z` (noise) while the
binary grew from 2.5 MB to 4.0 MB, so the profile stays `z`.

Where `docs/issues.md` issue 0 stood: “the text arrives at 0.6 s but the
spinner runs to the end.” This pass closes it for the one-shot fast-acp path;
the pty test and the six-run measurement above are the evidence.

## Fourth pass: checkout `.env` is opt-in and output capture is bounded (2026-12-21)

Two costs were paid on paths that did not need them. Both are fixed without
changing the answer or the thread format.

### 13. The checkout `.env` no longer turns tracing on by default

A `.env` next to the checkout used to be loaded on every question, so a
developer's `TERAT_OTLP` turned tracing on for every run from the checkout.
The parse itself is cheap; the tracing it enabled is not: `trace_ask` runs
`od`, `mktemp`, an `awk` trace builder and a detached `curl` per question.
Measured with fast-acp, the fake endpoint and the 485-line thread fixture,
20 interleaved runs each side: **60.1 ms with `.env` loaded vs 30.0 ms with it
ignored** (median), about **30 ms** saved.

`.env` is now read only when `TERAT_ENV_FILE=1` (also `on`, `yes`, `true`).
When opted in, the existing rules still hold: only `TERAT_OTLP` and
`TERAT_OTLP_KEY` are taken, the file is parsed rather than sourced, a real
environment value wins per key, and CRLF plus a last line without a newline
are handled. The zsh loader uses the same opt-in. `test/check.sh` asserts that
both loaders ignore `.env` by default and load it when opted in; the default
check fails on the old code, which printed the file's values.

### 14. Large command output is captured from a bounded tail

`_terat_grab`, the hints failure-output reader, and the `!cmd` path streamed
the whole slice from its capture offset with `tail -c +offset`, then split and
stripped all of it before keeping the last 40 lines. A 5 MB output (80,000
lines) cost, max of 3 runs on this machine:

| helper | old | new |
| --- | ---: | ---: |
| `_terat_grab` | 3,144 ms | **15 ms** |
| `_terat_hint_output` | 215 ms | **8 ms** |
| `!cmd` capture | 792 ms | **15 ms** |

All three now read only the last `TERAT_GRAB_BYTES` (default 65536) with
`tail -c N`, which seeks from the end. If that window has fewer lines than
needed (very long lines), they fall back to the full slice so the selection
stays exact. A bounded window can start mid-line, so that fragment is dropped
before the tail is kept. `_terat_grab` reports `(last N lines)` for a bounded
read and `(last N of M lines)` only for the full-slice fallback. The `!cmd`
path no longer writes a separate `.out` temp file: `_terat_bang_grab` writes
straight to the thread.

`test/check.sh` builds the 5 MB fixture and asserts all three helpers keep the
correct tail under 50 ms, plus a fixture whose bounded window starts
mid-line. Removing either mid-line drop makes the test fail. The old
`_terat_grab` keeps `(last 40 of 80000 lines)` and misses the 50 ms cap.

## Fifth pass: real-model tasks, turn cost and two false prompt facts (2026-12-21)

The owner asked for speed at every level for `zevo2/deepseek-v4.1-flash` on the
local router, including the model and prompt side; that is a deliberate
exception to the leaf-only scope in Plan 12 for this pass. These are real-model
measurements, not the fake endpoint: `TERAT_URL=http://localhost:3201/v1`,
`TERAT_MODEL=zevo2/deepseek-v4.1-flash`, the key in the environment, a fresh
HOME, thread and working directory per trial, `TERAT_TRACE=0`,
`TERAT_ENV_FILE=0`, the checkout `terat`, and `fast-acp` built from the working
tree. The six tasks were the ones asked for: reply OK; weather in Brackenfell
tomorrow; internet speed in Mb/s; create `w.txt` with 20 random words, one per
line; capitalise the first letter of each word in it; remove it. Wall time is
from launch to exit.

The local router sometimes returned HTTP 500. The task harness retried an
infrastructure failure from a clean directory; it did not retry a wrong or
missing task answer. One such retry occurred (the third `terat-low` weather
run); all other runs succeeded on the first attempt. The endpoint's latency
moved by many seconds between identical runs, so only medians over 3 or 10 runs
are quoted here, never one sample. Raw rows and the harness are in the
gitignored `research.local/bench/results-2026-12-21/` and
`research.local/bench/model-tasks.sh`.

### 15. The policy refused ordinary redirections; now it checks them

The create task exposed the cost. The model generated
`awk '...' > w.txt && wc -l < w.txt && cat w.txt` (or the first two commands).
`>` was allowed inside the working directory; `<` and `>>` were refused
outright, and the old check looked only at the first `>`. The model then retried
with `tee`, costing a whole model round trip: a verbose single probe took 3
turns and 67.5 s before the policy change, and 2 turns and 8.5 s after it. The
wall times are illustrative on a noisy router; the turn count is the
deterministic part. In the 3-run task matrix every create run took exactly 2
turns and succeeded, both through `terat` and directly, and no run needed
another command to work around a refusal.

`classify` now splits on unquoted `;`, newline, `&&`, `||` and `|`, refuses a
single `&` as backgrounding, checks every redirection target, and permits
`>`/`>>`/`<` only when the target is inside the working directory or
`/dev/null`. It still refuses here-documents and process substitution. The
command word is unquoted before it is checked; leading environment assignments
are treated as data and the real command after them is checked; wrappers,
reserved words, leading redirections and writes outside the working directory
are refused. This also closes the shell-level escapes listed in Plan 07:
`"touch" /tmp/x`, `command touch /tmp/x`, `. ./script.sh`,
`echo x >> /tmp/outside`, `echo x > a > /tmp/outside`, `cat < /etc/passwd`,
`PATH=. touch /tmp/x`, newline-separated commands, `if ...; then ...`,
`> out touch /tmp/x`, and backgrounding. The 27 fast-acp unit tests also keep
the false refusals fixed: `curl "...?a=1&b=2"`, `ls 2>&1`, `echo hi &>/dev/null`,
`wc -l < w.txt`, `LC_ALL=C sort notes.txt` and `touch a > /dev/null` are
allowed. This is still text inspection, not a sandbox; interpreters such as
awk, perl and make can execute code, as fast-acp's README says.

### 16. The speed hint was off by ten and asked for too much data

The prompt fact used `bytes=10000000` and divided the reported bytes per second
by `1250000`. One megabit is 125,000 bytes, not 1,250,000, so a 5 Mb/s line was
reported as 0.5 Mb/s. The fact now uses `bytes=5000000` and `125000`; the
smaller transfer also leaves headroom under the 15 s cap on this link. A
verbose direct probe after the change finished in 14.1 s, 2 turns, with
6.6 s in the tool, and answered `About 6.1 Mb/s down`
(`761690 bytes/s / 125000 = 6.09`). The old
divisor would have printed 0.61 for the same measurement. In the 2-run final
internet matrix, `terat-new` took 19.7 s median and `direct-new` 15.5 s, both
at 2 turns and with no failures. A fast-acp test now fails on the old divisor.

### 17. Where the seconds actually go: model calls and turns

Three interleaved runs per cell on the policy-fix build (a later prompt and
assignment-prefix tweak changed two prompt bytes and added the assignment
handling; the internet row and text A/B below are from the final build). Every
answer was correct; one HTTP 500 retry is noted above. Median wall time and
median turns:

| task | `terat` + new fast-acp | turns | direct new fast-acp | turns | `terat-low` | turns |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| create | 15.3 s | 2 | 16.9 s | 2 | 16.2 s | 2 |
| edit | 14.7 s | 3 | 10.7 s | 2 | 26.4 s | 3 |
| remove | 7.1 s | 2 | 9.2 s | 2 | 7.7 s | 2 |
| weather | 16.1 s | 2 | 11.5 s | 2 | 30.6 s | 3 |
| internet (2 runs) | 19.7 s | 2 | 15.5 s | 2 | not run | - |

The spread between identical runs is larger than the differences between
`terat` and direct `fast-acp`; in the 5-run text sample the medians were 4.94 s
through `terat` and 4.59 s direct, while individual runs ranged from 2.4 s to
15.3 s. The context `terat` adds costs about 15 to 25 prompt tokens per call and
did not add a turn by itself. Setting `FAST_ACP_REASONING_EFFORT=low` did not
win reliably: it was slightly faster on the 5-run text sample, slower on edit
and weather, and sometimes added a turn, so the default is unchanged. Removing
the system prompt (`FAST_ACP_SYSTEM=`) also did not help: one text run then used
the shell unnecessarily and took 29.4 s.

The agent loop, not the shell wrapper, is the wall time. A useful turn is one
full model call, so saving one refused or confirmatory command matters more
than every millisecond of `terat`. Two costs remain visible. First, the model
still sometimes verifies a successful edit: a verbose direct edit probe ran a
second `awk` count and `head` after the file was already correct, taking 3
turns and 43.2 s. The system prompt already says not to confirm; changing that
behaviour safely needs another measured prompt or tool-loop change, not a
guess. Second, for a pure text question the tool schema and fact lines cost 393
prompt tokens (670 vs 277), but a 5-run sample that suggested offering no tools
was faster did not replicate: in 10 interleaved runs direct with tools had a
3.35 s median against 4.41 s without tools, both 1 turn. No keyword classifier
or tools-off default was added on that evidence.

## Sixth pass: stop cue, 2 MB sample, caps and two waits (2026-12-21)

This pass used the selected endpoint model
`ccsvl/deepseek/deepseek-v4.1-flash-ultrafast` on `http://localhost:3201/v1`,
the same fresh-directory harness and interleaved direct fast-acp runs (n=10 per
cell). No retry was needed; every run succeeded and every claim below was
checked on disk. Raw rows are in the gitignored
`research.local/bench/results-2026-12-21/stop-hint-*.tsv`.

### 18. A successful command now says when to stop, in the result itself

The system prompt already said not to confirm, yet a direct edit run still
spent a third model call on a second `awk`/`head`. The stop condition now
travels with the tool result: when `sh -c` exits 0, the result ends with
"If it already did what the user asked, write the final answer now; do not run
a verification command." A failed command gets only its error, so the model
still reads and changes the command. The wording is conditional and the model
can still make another call when the job is not done; this is a cue, not a
hard turn cap.

Interleaved direct A/B, same build with and without the cue:

| task | turns, with cue | turns, old | wall, with cue | wall, old | fails |
| --- | ---: | ---: | ---: | ---: | ---: |
| edit (n=10) | **2.0** | 3.0 | 3.63 s | 3.89 s | 0/10 both |
| weather (n=10) | 2.0 | 2.0 | 2.82 s | 3.08 s | 0/10 both |
| create (n=10) | 2.0 | 2.0 | 2.69 s | 2.56 s | 0/10 both |
| remove (n=10) | 2.0 | 2.0 | 2.64 s | 2.42 s | 0/10 both |
| text (n=10) | 1.0 | 1.0 | 0.99 s | 0.99 s | 0/10 both |

The deterministic part is the edit turn count: 2.0 versus 3.0, with completion
tokens 224 versus 266. Wall times moved by less than the router's own
multi-second spread and the other tasks did not gain a turn, but none lost
one or failed. A fast-acp test now runs `run_sh true` and `run_sh exit 1` and
asserts that only the successful result carries the cue.

### 19. The speed sample is 2 MB, and it is conservative

The prompt now downloads `bytes=2000000` and divides by 125000, the correct
byte-per-megabit divisor. Two direct real-model probes spent 2.08 s in the
tool and both answered "7.7 Mb/s down"; the second also leaked the raw
`968423 bytes/s` before the answer, and 968423 / 125000 is 7.75, so the number
is right. The raw tool is about 2 seconds instead of the 6.6 seconds the 5 MB
sample used in the fifth pass.

Short samples are less precise, not more. Three paired raw curl runs on the
same link gave 2 MB and 5 MB rates of 0.37/0.74, 0.68/1.11 and 0.86/1.16 MB/s:
2 MB read lower every time, because the transfer pays the same TCP ramp over
fewer bytes. A 2/3/4/5 MB sweep was not monotonic at all, which is the link's
own variance. So 2 MB is the faster, conservative choice; a single number is
still an estimate. The test fails on the old 5 MB and on the old divisor.

### 20. One-shot limits are explicit and opt-in; no silent partial answer

`FAST_ACP_MAX_TURNS` (1 to 64, default 8) and `FAST_ACP_DEADLINE_MS` (positive,
capped at 24 hours; unset means off) bound a one-shot run. Previously 8 was
hard-coded and reaching it returned whatever preamble had been said, which
could be empty or a progress line. Now both limits fail with a clear error:
`stopped after 2 turns without a final answer (FAST_ACP_MAX_TURNS)` in a fake
tool-loop test, and the deadline message when the wall clock runs out. The default
turn cap was not lowered: a correct edit run has been observed at 5 turns,
so the safe speed win was the stop cue, not cutting off work. The deadline is
used by terat: it exports `TERAT_MAX` seconds as `FAST_ACP_DEADLINE_MS` before
forking fast-acp, so fast-acp enforces the limit itself. A fast-acp build
without the deadline variable still has its own per-request and tool limits;
this is not a sandbox, and older fast-acp builds will not honour the terat
deadline.

### 21. Terat does not spawn a watchdog for a fast-acp one-shot

With the deadline in the harness, the watchdog subshell and its `sleep 1` were
redundant for fast-acp. Terat now skips both for the `fast-acp` one-shot path
(other agents and `TERAT_CMD` keep the watchdog for idle detection and
timeouts). An 80-run interleaved test of the old and new terat against the fake
endpoint measured a core median of **32.0 ms -> 31.0 ms**. The suite shims
`sleep`, asserts the watchdog no longer spawns, and asserts `TERAT_MAX=7`
arrives as `FAST_ACP_DEADLINE_MS=7000`; the first version of this change
exported the variable after the fork and the test caught it.

### 22. The relay wait polls at zero timeout, then falls back

`zselect -t 1` is one hundredth of a second, and the relay loop rounded every
setup up to that tick even when script had already written the slave path and
pid. `_terat_wait_relay` now looks with `zselect -t 0` (a builtin, about
0.04 ms a look) for up to 500 looks, then falls back to the old 10 ms nap for a
slow machine; systems without zselect skip the busy part. Forty alternating
full `source terat.zsh` plus relay runs measured **33.0 ms -> 31.0 ms**. The
suite creates the files on the fifth stub look and fails if the wait calls the
old 10 ms nap.

### 23. A subshell no longer hides its command from the policy

`(touch /tmp/x)` was read as a command called `(touch` and allowed. Unquoted
parentheses are now refused as shell syntax (quoted ones stay data), closing
that shell-level hole. This is a correctness fix, not a speed claim; the
policy test now includes it, and the interpreter escapes remain the stated
out-of-scope boundary.

### 24. A scripted question with /dev/null stdin no longer forks tail

When stdin was not a tty and the question was already in argv, terat ran
`out=$(tail -n 200)` to capture the "output already on screen". Under
`</dev/null` — scripts, CI, and the benchmark above — that was one process
spawned to read nothing. The capture now runs only when stdin is not a
character device; a pipe or a regular file keeps the old behaviour. Thirty
interleaved old/new runs of `sh terat fast-acp q </dev/null` against the instant
fake endpoint measured **29.78 ms -> 26.77 ms** (medians; 3.01 ms saved). The
suite puts a recording `tail` first on PATH and fails if a /dev/null-stdin
question spawns it.

## What is left

The answer path for a plain fast-acp question no longer forks awk, tail, cat or
fold, and a tty now prints streamed lines while the agent is running. The
remaining unavoidable process cost is the shell itself and the agent: starting
the agent is the largest part, and a real model call is orders of magnitude
above both.

On this machine a process spawn is about 2.7 ms and `/bin/sh -c :` is about
5.1 ms. A 28.5 ms question cannot become 100x faster: 100x is 0.29 ms, roughly
ten times below one process spawn and twenty times below starting the shell.
The floor is the process model, not terat's shell code. The answer extraction
itself is still one awk for JSON streams, and the private run directory pays one
`mktemp`. A newly opened terminal now costs about 18.9 ms to source terat.zsh
(bare zsh is 8.1 ms), and the first normal command in it pays the relay setup
once rather than at source (the sixth pass brought a 33 ms source-plus-relay
run down to 31 ms).

Where the rest of the measured time goes is the agent and the endpoint; a real
model answer in the same setup was in the seconds. The harness, not terat's
parsing, is the wall-clock that matters. See `docs/eza-lessons.md` for the leaf
principle behind that conclusion.

The fifth pass confirms that on the named real model the wall time is seconds
per task and is dominated by model calls and tool turns. There, a saved turn is
worth several seconds, while a saved fork or prompt token is worth milliseconds
or nothing measurable. The next speed work is therefore turn-level: stop
confirmatory tool calls after a successful write, and test any prompt or tool
schema change with interleaved runs large enough to beat the multi-second
variance. The policy fix already removed the create task's refusal turn and
closed the old shell-level escapes; the interpreter escapes remain out of scope
and are declared as such.

## The gate

`test/check.sh` keeps an instant-answer gate of under **80 ms**, measured by the
same construct as the table (median of five, after a warmup). The suite also
asserts the changes above where they are deterministic (answer precedence, T9
stdin, argv spaces, `.env` opt-in and precedence, no fold for a short tty
answer, one awk for the thread, host-safe Tab/re-redraw, and the H1 answer),
and now also that one answer spawns exactly one `rm`, startup spawns no
`mkdir`/`find`, the relay starts only for a normal command, a bare hints
install does not load the hook helper, the prompt wrapper gives starship the
caller's stdout, the first streamed line appears above the spinner before the
harness exits, a tool turn's preamble is retracted, and 5 MB command output is
kept by a bounded capture in under 50 ms (including a mid-line window start).
A regression fails the gate.

fast-acp's own 29 unit tests cover the policy changes (in-cwd `>`/`>>`/`<`,
the refusal and escape cases above), the speed-hint divisor and sample size,
the one-shot limit parsing, and the stop cue on a successful result; they live
in the sibling fast-acp repo and are not part of `test/check.sh`. The terat
suite now also asserts the fast-acp deadline is passed before the fork, no
watchdog sleep is spawned for fast-acp, and the relay wait uses the zero-timeout
look before the 10 ms fallback.

## With and without terat: fast-acp, pi and zerostack (2026-12-22)

The harness comparison in `docs/feature-routes.md` was real-model work. To see
the fixed part by itself, `test/bench-agents.sh` now runs each of these agents
directly and through terat in one loop, alternating their order every round. The
endpoint is the local fake model from the fast-acp tree (instant answer, no
network, no bill), the working directory and `TERAT_THREAD` are empty, tracing
is off, and outputs are discarded. Direct runs use each agent's own CLI with an
equivalent prebuilt config; through-terat runs include terat's generated config
and prompt context. A run includes each agent's own startup and turn.

`TERAT_URL=http://127.0.0.1:8934/v1 TERAT_KEY=sk-probe TERAT_MODEL=fake TERAT_BENCH_RUNS=15 sh test/bench-agents.sh fast-acp pi zerostack`, 2026-12-22 on the macOS arm64 machine:

| agent | direct median (min) | through terat median (min) | paired added | wrapper share | `--version` median |
| --- | ---: | ---: | ---: | ---: | ---: |
| fast-acp | 4.89 ms (4.16) | 23.89 ms (21.84) | +19.09 ms | 80% | 3.78 ms |
| pi | 269.39 ms (266.24) | 325.36 ms (303.44) | +54.32 ms | 17% | 189.37 ms |
| zerostack | 53.37 ms (47.02) | 79.64 ms (74.72) | +26.96 ms | 34% | 6.36 ms |

An earlier n=15 run on the same machine, before the tail fix in section 24, gave
fast-acp 5.25/29.21 ms, pi 298.68/363.66 ms, and zerostack 56.75/90.87 ms; the
machine was slower that run and the shares were 82%, 18% and 38%. Machine load
moves the absolute numbers. The old 9 ms fast-acp direct and 28 ms through-terat
figures in `docs/feature-routes.md` were taken with two `date` forks per sample,
which adds a fixed amount to both paths; the microsecond timer here is why its
floors are lower.

The importance follows from the three columns, not from the absolute winner:

- **fast-acp is wrapper-dominated at an instant endpoint.** Its 5 ms direct
  turn is smaller than the roughly 19 ms terat adds (prompt context, generated
  config, shell startup, pipeline). If every answer were instant, removing
  terat would be the largest single speedup for fast-acp.
- **pi is agent-dominated.** Its 189 ms `--version` floor and 269 ms direct turn
  are the cost; terat adds about 54 ms, 17% of the instant turn.
- **zerostack sits between the two.** It starts in 6 ms and answers in 53 ms
  directly; terat's roughly 27 ms is 34% of its instant turn. It is not the
  smallest harness overhead measured here; fast-acp is.

This fake endpoint deliberately pays no model latency. With a real model the
added milliseconds are unchanged, but they are a small share of seconds per
turn: `docs/feature-routes.md` has those rows. The wrapper matters most for
fast-acp, repeated one-shot calls, and ACP clients that create sessions in a
row. The suite's 80 ms instant-answer gate still guards the regression floor;
the benchmark above is for seeing the size of each term, not for pass/fail.

### Real requests

Running the same script with no fake-endpoint override uses the real endpoint
configured on this machine. Same prompt, empty thread and cwd, n=15 interleaved
runs, 2026-12-22; `added` is now the median of each round's
`through-terat - direct`, so shared model-latency drift cancels:

| agent | direct median (min) | through terat median (min) | paired added | share |
| --- | ---: | ---: | ---: | ---: |
| fast-acp | 1006.60 ms (913.73) | 1139.92 ms (948.28) | +119.40 ms | 10% |
| pi | 1449.69 ms (1221.51) | 1523.56 ms (1328.21) | +47.57 ms | 3% |
| zerostack | 1258.19 ms (1179.69) | 1311.58 ms (1132.88) | +19.34 ms | 1% |

Here the model wait is 1 to 1.5 seconds and individual requests move by hundreds
of milliseconds. The unpaired medians alone can even reverse sign: an earlier
n=9 real run had zerostack's through-terat median below its direct median. That
is why the paired column is the useful one on a real endpoint, and why the
absolute medians should be read as one sample, not a fixed promise. The fixed
wrapper cost from the fake-endpoint table is still present; it is simply a small
part of a real turn. The fast-acp gap is larger than its instant fixed cost and
includes the extra prompt context terat sends through a real model; a single
n=15 sample cannot separate those cleanly from router variance.

### Verification after the task runner, skill and update route

Re-run on 2026-12-22 after adding task records, idempotency, skill installation
and `terat update` (fake endpoint n=15, then real endpoint n=15, then ACP quick
prompt n=15 per backend):

| fake endpoint | direct median | through terat median | paired added | share |
| --- | ---: | ---: | ---: | ---: |
| fast-acp | 5.36 ms | 27.05 ms | +21.70 ms | 80% |
| pi | 281.78 ms | 350.07 ms | +67.13 ms | 19% |
| zerostack | 51.74 ms | 82.64 ms | +30.72 ms | 37% |

| real endpoint | direct median | through terat median | paired added | share |
| --- | ---: | ---: | ---: | ---: |
| fast-acp | 1007.09 ms | 1128.07 ms | +167.67 ms | 15% |
| pi | 1523.65 ms | 1539.28 ms | +1.66 ms | 0% |
| zerostack | 1279.88 ms | 1340.58 ms | +48.17 ms | 4% |

The one-shot base is unchanged within the run-to-run variance above. The ACP
task path is a separate cost: quick fake-agent prompts measured 189.42 ms direct,
234.54 ms with tmux and 340.37 ms with Rex (medians, n=15), after the escaped-JSON
fast path, single metadata read, duplicate-write removal and adaptive polling.
Those timings include the nested agent startup and task-record I/O; real model
latency still dominates. `test/bench-agents.sh` covers the one-shot rows;
`test/check.sh` covers task semantics and the update/skill routes.

### Final optimization pass

After the task/skill work, the ACP hot path and the fast-acp one-shot prompt
launch were tightened: noclobber lock instead of mkdir, source the direct runner
instead of spawning a second sh, write the prompt/args once in the main loop,
use shell builtins for status/rc and basename, skip meta/path awk when the fields
are absent, direct-write initial metadata, combine one timestamp per prompt,
5 ms early polling, and a prompt file instead of a writer subshell for non-tty
fast-acp. Re-measured on 2026-12-23:

| fake endpoint n=15 | direct median | through terat median | paired added | share |
| --- | ---: | ---: | ---: | ---: |
| fast-acp | 5.31 ms | 25.97 ms | +20.57 ms | 79% |
| pi | 274.53 ms | 316.49 ms | +42.67 ms | 13% |
| zerostack | 53.44 ms | 82.98 ms | +29.39 ms | 35% |

| real endpoint n=15 | direct median | through terat median | paired added | share |
| --- | ---: | ---: | ---: | ---: |
| fast-acp | 1029.31 ms | 1263.22 ms | +136.95 ms | 11% |
| pi | 1500.50 ms | 1546.35 ms | +44.27 ms | 3% |
| zerostack | 1300.53 ms | 1372.27 ms | +86.70 ms | 6% |

Quick ACP prompt (fake agent): direct medians ranged 167-199 ms in repeated
n=15/25 runs (min 138.6 ms), down from the pre-optimization ~363 ms median;
tmux and Rex remained load-sensitive (tmux ~187-319 ms, Rex ~270-335 ms).
The one-shot base stayed within variance and the full suite passed with
`RESULT=PASS` after this pass.
