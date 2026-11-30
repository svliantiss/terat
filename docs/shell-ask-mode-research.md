# Could terat's ask mode work outside zsh?

Research note. No code changed. The question: ask mode is a zle widget in
`terat.zsh`, so `@@` is inert in fish and nushell (see
[`docs/shells.md`](shells.md)). How hard would it be to make it real?

Tested against **fish 4.9.3** and **nushell 0.117.0**, both installed on this
machine, both driven under a real pty.

## What ask mode actually does

Before comparing shells, here is the zsh implementation broken into the
primitives it needs. Every one of these is load-bearing.

| Primitive | zsh | In `terat.zsh` |
| --- | --- | --- |
| Bind a key | `bindkey '@' _terat_at` | `:248` |
| Read the current line | `$BUFFER` / `$LBUFFER` | `:241` |
| Replace the line | `BUFFER='@@'` | `:243` |
| Redraw the prompt | `zle reset-prompt` | `:226` |
| Print a line **above** the prompt | `zle -I` + cursor-up escapes | `_terat_line` `:263` |
| Run a command **without blocking** the editor | `exec {fd}< <(...)` + `zle -F $fd _terat_answer` | `_terat_run` `:431`, `zle -F` `:435` |
| Queue a second question while one runs | `_terat_q` array + `_terat_pump` | `:438`, `:448` |
| Toggle state and export it for the prompt | `TERAT_MODE` / `TERAT_ON` | `:212`, `:279` |
| Cancel on Ctrl+C | `TRAPINT` | `:480` |

The one that matters most is `zle -F`: it registers a **file descriptor with the
line editor**, so the editor stays live and calls `_terat_answer` when the
subprocess writes. That is what makes terat feel like a prompt rather than a
program that takes over the terminal.

## fish: yes, and it is not much work

Every primitive has a fish equivalent, and I verified each by hand.

| Primitive | fish | Verified |
| --- | --- | --- |
| Bind a key | `bind \@ __t_at` | fired |
| Read the line | `commandline` | yes |
| Replace the line | `commandline -r "text"` | yes |
| Redraw | `commandline -f repaint` | yes |
| Run code from a binding | ordinary function body | yes |
| **Non-blocking** | background job + `kill -USR1 $fish_pid` | yes |
| **Async callback** | `function h --on-signal USR1` | repainted the prompt with a result |

The non-blocking part is the surprise. fish has no `zle -F`, but it does not
need one — a binding can background the work and return, and a
`--on-signal` handler catches the completion and repaints:

```fish
function __terat_done --on-signal USR1
    set -l ans (cat $__terat_result)
    commandline -r $ans
    commandline -f repaint
end

function __terat_at
    set -l q (commandline)
    commandline -r "  asking..."
    commandline -f repaint
    set -l sid $fish_pid
    fish -c "terat -- '$q' > $__terat_result 2>&1; kill -USR1 $sid" &
    disown
end
bind \@ __terat_at
```

Measured: the shell stays responsive during the run (`LIVE` typed mid-run
echoed), and the handler fires and repaints (`WOKEN:` appeared). A blocking
version was also tested and confirmed to **freeze** the shell for the whole run,
so the signal path is required, not optional.

What fish cannot do:

- **Print above the prompt.** zsh's `zle -I` + cursor-up has no fish equivalent.
  fish has no API to write into the scrollback above a live prompt, so the answer
  has to go into the buffer or be printed as normal output. This is the one place
  the experience would differ.
- **`TERAT_ON` for starship.** Unaffected — that is an env var, so it works in
  any shell (already verified in `docs/shells.md`).

Estimated effort: **~120–150 lines** of `terat.fish`, plus an installer branch
to source it from `~/.config/fish/conf.d/`. The state machine (`_terat_accept`,
queue, `@@`/`terat` toggles, `!` passthrough) ports mechanically; only the
redraw differs.

## nushell: partially, with a real limitation

nushell's keybinding system is more capable than its docs suggest, and I found
the two pieces that make it viable:

| Primitive | nushell | Verified |
| --- | --- | --- |
| Bind a key | `$env.config.keybindings \| append {...}` | fired |
| Run shell code from a key | `event: { send: executehostcommand cmd: "..." }` | ran |
| **Non-blocking** | `job spawn { ... }` returns in ~2 ms | timed |
| **Async delivery point** | `$env.config.hooks.pre_prompt` | delivered an answer |
| Read the line | `commandline` (`commandline get-cursor` etc.) | yes |
| **Write the line** | **none found** | see below |

The async pattern works:

```nu
$env.config.keybindings = ($env.config.keybindings | append {
  name: terat_at, modifier: none, keycode: char_t,
  mode: [emacs vi_normal vi_insert]
  event: { send: executehostcommand cmd: "job spawn { ^/tmp/worker.sh }" }
})

$env.config.hooks.pre_prompt = ($env.config.hooks.pre_prompt | append {||
  if ("/tmp/terat_pending" | path exists) {
    print (open /tmp/terat_pending); rm -f /tmp/terat_pending
  }
})
```

I ran this end to end: the editor returns immediately, the worker writes a file,
and the answer appears at the next prompt. (`STUB-NU-ANSWER` printed.)

**The limitation.** nushell has no edit action that puts a string into the line
buffer. `keybindings list` exposes 113 `edits` — `InsertString`-style buffer
mutation is not among them, and `executehostcommand`'s output goes to the
**screen, not the buffer**:

```
event: { send: executehostcommand cmd: "print -n INSERTED-TEXT" }
  -> printed to screen        : True
  -> landed in the BUFFER     : False   (pressing Enter ran nothing)
```

So in nushell the answer can only be *displayed*, never prefilled for editing.
For terat that is arguably fine — the answer is prose to read, not a command to
edit — but it is a genuine difference from zsh, where `_terat_accept` also
handles `!cmd` passthrough and file mentions by rewriting the buffer.

Estimated effort: **~100–140 lines** of `terat.nu`, delivered via a `pre_prompt`
hook. Cheaper than fish in some ways (no `--on-signal` plumbing) but with the
buffer limitation permanently.

## The honest comparison

| | zsh | fish | nushell |
| --- | --- | --- | --- |
| `@@` gesture | today | ~130 lines | ~120 lines |
| Answer shown | above prompt | printed / in buffer | printed |
| Answer editable in place | yes | yes | **no** |
| Editor stays live during a turn | yes (`zle -F`) | yes (signal) | yes (`job spawn`) |
| `TERAT_ON` prompt hook | yes | yes | yes |
| Queueing | yes | portable | portable |

Two thirds of the value is reachable in both shells. The thing that does not
port is the *feel*: zsh's ability to write above a live prompt and to rewrite the
buffer is what makes `@@` feel like part of the editor rather than a command that
prints a result.

## What I would actually recommend

1. **Do nothing now.** `docs/shells.md` already states compatibility accurately,
   and the README's wording is correct as written. This note exists so the
   question is answered rather than open.
2. **If one is ever built, build fish first.** It is the closer match, it has the
   larger user base, and it has no permanent capability gap — only the
   print-above-prompt difference, which can be worked around by printing
   normally.
3. **Do not build nushell's** unless prefill-without-execute becomes possible.
   A read-only version sets an expectation the shell cannot meet.
4. **The cheapest real improvement is documentation, not code.** `TERAT_SHELL_BIN`
   is undocumented and is the only thing a non-zsh user needs today to keep their
   own shell under bare `terat`.

## How this was measured

- fish 4.9.3 (`brew install fish`), nushell 0.117.0 (official release tarball).
- Every interactive test ran under `pty.fork` with terminal capability queries
  answered — fish's init blocks on them and a naive pty run yields a blank
  transcript. This bit me twice before I added the query replies.
- Non-blocking was measured by typing into the terminal *during* a known 3–4 s
  run and checking whether the bytes echoed; freeze vs live is unambiguous.
- nushell's config lives at `$HOME/Library/Application Support/nushell/config.nu`
  on macOS and ignores `XDG_CONFIG_HOME`, which cost a false negative before I
  found it.
- The buffer-vs-screen test for nushell pressed Enter after the binding fired: if
  the text had entered the buffer, it would have been executed.
