# The tab title: why it says "bash", and how to change it

Asked with a screenshot of Rex's Integrations pane ("Let agents name sessions"),
and the observation that a tab reads `bash` while a question runs and `zsh` when
it does not. Both halves of that are explained below, and the second half has a
one-line native answer.

## Why it already says "bash"

Nothing in terat sets a title. There is no `OSC 0`/`OSC 2` anywhere in `terat`
or `terat.zsh`, the only escapes emitted are `\033[K`, `\033[?25l/h`,
`\033[?2004h/l` and `\033[?1h/l`.

The label is Rex's inference from the **foreground process**, not a title
anybody set. Measured on this machine:

```
$ /bin/sh --version | head -1
GNU bash, version 3.2.57(1)-release (arm64-apple-darwin26)
$ head -1 terat
#!/bin/sh
```

macOS `/bin/sh` *is* bash. While an ask runs, `terat` (a `#!/bin/sh` script) is
the foreground process, so Rex reports:

```json
{"title":"…","owner":{"pid":58931,"name":"bash"}}
```

and the tab follows. When the ask finishes, zsh is foreground again and the tab
goes back to `zsh`. The `name` in `owner` is the whole mechanism.

So there is no bug here to fix: `bash` is an accurate report of what is in front
at that moment, and it flips back on its own.

## The answer that costs one line

The terminal title is a normal control sequence, so no Rex integration and no
skill is needed:

```sh
printf '\033]0;%s\007' "TERAT ASK" >/dev/tty
```

Verified against a live Rex session, twice:

| sequence | title reported by Rex | owner.name |
| --- | --- | --- |
| none | `svl@MacBookPro:~/Projects/terat` | `zsh` |
| `OSC 0` | `TERAT_ASK` | `bash` |
| `OSC 2` | `OSC2_TITLE` | `bash` |
| `OSC 0` from a shell function (live Rex pane) | `TERAT ASK` | `zsh` |

The last row is the one that matters, the sequence was written by a shell
function while a `terat` run was in the foreground, and Rex still showed the
title the function set rather than `bash`. A real title beats the inferred
process name.

Three details worth keeping:

- **`OSC 0` and `OSC 2` both work.** They differ only in whether the icon name is
  set too. Either is fine.
- **`> /dev/tty` is required from inside a widget.** zsh's own stdout is the
  capture pty in ask mode, so a sequence written to stdout is recorded in the
  trace instead of reaching the terminal. This is the same trap `_terat_capture_off`
  exists to avoid.
- **The title reverts by itself** when the foreground process changes back to
  zsh. There is no need to restore it, and an empty title (`\033]0;\007`) leaves
  the tab blank rather than restoring anything, so do not use it to clean up.

## What not to use

`rex send` is not a way to test this. Bytes written through it are consumed as
keyboard input, so an escape sequence arrives as the literal text
`0;TERAT_ASK` on screen instead of changing the title. Verified, it prints the
sequence rather than interpreting it. Drive the shell and let the shell write.

The Rex API does expose `com.superlogical.terminal.title` (read only, it returns
the current title and the process that set it) and `com.superlogical.terminal.write`
(types text into the terminal). `write` has the same problem as `rex send`, so
the OSC path is the one to use.

## The caveat: this collides with a real terat bug

The same widget that sets the title also showed the erase pattern that has been
chasing this session. With a widget bound to `accept-line`:

```
h \x08 hello \x1b]0;ASKING\x07 \x08\x08\x08\x08\x08     \x08\x08\x08\x08\x08 \x1b[?2004l\r\r\n
```

Five backspaces, five spaces, five backspaces: zle erasing as many cells as the
line it thinks it still owns, *after* the child has drawn. On a long answer that
erase lands mid-line, which is exactly the 26-character hole found in the live
scrollback:

```
Relo                          nfig reload` (that's the supported command: …
```

That reconstructs to "Reload\*\*: \`rex api call server.co" + "nfig reload\`". The
text is present in the byte stream: `before-terat-…-095612` and
`delete if you do not want them` both appear in the raw bytes, but never
reaches the screen.

So: setting a title is safe and independent, but if you add it to `_terat_run`,
do it *before* the child is spawned and do not add another repaint. The erase
above is a separate unfixed defect, tracked in this session rather than here.

## Minimal patch, if you want it

Nothing in the repo was changed for this document. The smallest version that
does not touch the existing drawing code is one line in `_terat_apply()`, so the
tab reads `🟅 ASK` only in ask mode and reverts when the mode is left:

```diff
 	if (( TERAT_MODE )); then
 		export TERAT_ON=1
+		printf '\033]0;%s\007' "🟅 ask" >/dev/tty 2>/dev/null || :
 		export TERAT_TTY=1
 	else
 		unset TERAT_ON
 		unset TERAT_TTY
+		printf '\033]0;%s\007' "zsh" >/dev/tty 2>/dev/null || :
 	fi
```

Two things to know, stated rather than hidden:

1. It wins over the `bash` label for the whole of ask mode, not per-question.
   That was measured, not assumed: with the patch sourced in a live Rex pane, the
   tab read `🟅 ask` while terat was in the foreground (`owner.name` still
   `zsh`), and went back to `svl@MacBookPro:~/Projects/terat` on leaving the mode.
   So a real title does beat the inferred process name. Per-question granularity
   would mean setting it again inside `_terat_run`, which is where the erase bug
   above lives, so this patch deliberately does not go there.
2. `_terat_apply` runs on every mode change and on every prompt repaint, so this
   line runs often. It is cheap, but it is not free, and it writes to `/dev/tty`
   on a path that is hot.

Both directions were checked in a throwaway Rex session (`rex new`), which is the
safe way to test this, it does not touch `still-bay` or `quick-terminal`.

Not installed and not committed. It is a tested patch, not a claim that it is in
the tree: `git status` is clean and `~/.local/bin/terat.zsh` is still `fb04663`.
