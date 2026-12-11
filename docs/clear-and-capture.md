# Clear after leaving ask mode, and `!clear`

Reported with a screenshot of a `~/project` tab showing `clear` entered six
times (`clear`, `clear`, `clear`, `load`, `clear`, `exec zsh`, `clear`) with the
screen never clearing. One line in that screenshot is also `load`, which is not a
command, so part of what is on screen is just commands that did nothing.

This document records what was measured, what was not, and the one mechanism
found that is worth fixing.

## What was measured

Reproduced in a pty with the real `terat.zsh` sourced, and checked by rendering
the screen through a terminal emulator rather than grepping bytes.

| scenario | result |
| --- | --- |
| plain zsh, `clear` | clears |
| after `source terat.zsh`, `clear` | clears |
| `@ question` then `clear` | clears |
| `@@` then `!clear` | clears |
| `exec zsh` then `clear` | clears |
| 20 lines of output, then `clear` ×4 | clears every time |

So **none of the reported paths reproduced here.** That is the honest headline:
I could not make `clear` fail, in the same shell, with the same file, under
`zsh -i` in a pty.

What the emulator did show is that `clear` emits the right sequence and it does
reach the terminal:

```
clear\r\n \x1b]2;clear\x07 \x1b]1;clear\x07 \x1b[3J\x1b[H\x1b[2J …
```

`\x1b[3J` (drop scrollback) + `\x1b[H` (home) + `\x1b[2J` (erase display) is a
complete clear. Any failure to clear is therefore *after* this point: either the
terminal ignored it, or something repainted the old content back.

## The mechanism that is real, and how it could produce this

`_terat_cmd` is a `preexec` hook, and for every non-TUI command it calls
`_terat_capture_on`:

```zsh
_terat_capture_on() {
	(( _terat_tee_fd )) || return 0
	_terat_resize
	exec 1>&$_terat_tee_fd 2>&$_terat_tee_fd
}
```

That points **fd 1 and fd 2 at the relay pty** for the duration of the command,
so terat can record output for the next question. `_terat_rc` (`precmd`) calls
`_terat_capture_off` to put them back.

Inside a command run under terat, fd 1 is the relay, so a child that branches on
`[ -t 1 ]` sees a non-terminal for the duration of that command. At the prompt,
`_terat_rc` has already restored it: measured `TTY_OK` after `source terat.zsh`,
and `TTY_OK` on plain zsh for comparison.

`clear` does not care, it writes escapes to stdout regardless, so `clear`
works. But anything that *branches* on stdout being a terminal, or that reads
`$(tput …)` / `-t 1`, sees a non-terminal and can behave differently from a
plain shell. Programs that decide "not a tty, so do not use escape codes" are
exactly the ones that would appear to do nothing here.

`_terat_shutdown` (called from `zshexit` and from `_terat_raw`) closes the tee fd
and resets `_terat_tee_fd=0`, but does **not** restore fd 1:

```zsh
_terat_shutdown() {
	(( _terat_tee_fd )) && exec {_terat_tee_fd}>&- 2>/dev/null
	_terat_tee_fd=0
	(( _terat_relay )) && kill $_terat_relay 2>/dev/null
	_terat_relay=0
	_terat_slv=''
}
```

If the shell is replaced by `exec zsh` while a command is still running, the
screenshot shows `exec zsh` typed right after `clear`, the new shell inherits
whatever fd 1 was at that instant. Capturing it is the risk this document is
about. It did not reproduce, because `_terat_rc` normally restores fd 1 before
the next prompt, but the window between `preexec` and `precmd` is real and is
where a break like this would live.

## The other candidate: `\x1b[J` on the `!cmd` path

The non-TUI ending is:

```zsh
print -r -- ""
zle reset-prompt 2>/dev/null
```

`reset-prompt` repaints from the edited line and emits erase-to-end-of-screen
(`\x1b[A` … `\x1b[J`). The newline above exists precisely to move the cursor off
the command's last line first, because without it `!ls` lost its final row -
already fixed in `fb04663`.

`!clear` measures clean here, with the escape reaching the terminal and the
screen ending at one row. But this is the code most likely to erase something it
should not, and it is the same code behind the mid-line holes being tracked
separately. If `clear` ever runs and the screen comes back with *old* content
reappearing, this is where to look.

## What is not known

- Sourcing the file twice was tested and is **not** the cause: `_terat_rc`
  appears exactly once in `$precmd_functions` after one source and still once
  after two, and `_terat_tee_fd` stayed stable at 15 across five commands. That
  hypothesis is withdrawn.
- Whether `clear` was a shell builtin/alias in that window, or `/usr/bin/clear`.
  An alias or function named `clear` in `~/.zshrc` would not be affected by terat
  at all, and would explain "nothing happens" better than anything above.
- Whether the tab was created before or after the last install. The screenshot's
  prompt is `~/project ❯`, but this machine's terat prompt is
  `<dir> 🟅`/`<dir> ❯`, and the screenshot also shows `~/project +` with a `+`.
  Two different prompt styles in one window means two different shells or two
  different configurations, which is itself the most suspicious thing on screen.

## Two of my own probes were wrong, and that matters

While writing this I twice concluded "fd 1 is not a tty at the prompt", and both
times the cause was my probe, not terat:

```sh
{ [ -t 1 ] && echo TTY_OK || echo TTY_LOST; } > out.txt   # WRONG
```

The redirection applies to the whole group, so `[ -t 1 ]` tests *the file it is
about to write*, not the terminal. It reports `TTY_LOST` on plain zsh with no
terat loaded at all, which is how the mistake was caught:

| shell | buggy probe | corrected probe |
| --- | --- | --- |
| plain zsh, no terat | `TTY_LOST` | `TTY_OK` |
| after `source terat.zsh` | `TTY_LOST` | `TTY_OK` |

The corrected form tests first and redirects only the message:

```sh
if [ -t 1 ]; then echo TTY_OK > out.txt; else echo TTY_LOST > out.txt; fi
```

Any future check of this must use that shape, or it will "confirm" a bug that is
not there.

## Smallest next step

The reported tab is not one of the two Rex sessions reachable from here
(`still-bay`, `quick-terminal`), so it cannot be inspected directly. In the
affected tab, before typing anything else:

```sh
whence -w clear          # is it a function or alias from ~/.zshrc?
echo ${(M)precmd_functions:#_terat_rc} | wc -w   # expect 1
echo $TERM               # a dumb TERM makes some clears no-ops
```

Those three separate "terat broke it" from "something else owns `clear`", and
none of them have been run against the real tab.

## No code changed

`git status` is clean apart from `docs/`. Nothing was installed, and
`~/.local/bin/terat.zsh` is still `fb04663`. This is a report, not a fix, because
every path I could drive passed and a patch would be a guess.
