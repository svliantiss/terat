# Testing the hints extension yourself

## Worker helper scripts

The `terat-*.sh` scripts here are optional POSIX shell helpers for scheduled or
agentic workers; the recipes and safety boundaries are in
[`docs/worker-recipes.md`](../docs/worker-recipes.md):

- `terat-weekly.sh` — crash-aware lock, dated JSON report, uses the companion
  `delegate` adapter when installed and falls back to `terat exec --json`.
- `terat-wait.sh` — reference status/wait command for a task id from the task
  records (cancellation remains an ACP `session/cancel` notification).
- `terat-acp-client.py` — optional Python reference client showing streaming,
  idempotency attribution, timeout cancellation and final task/usage output.
- `terat-handoff.sh` — explicit files, commit, optional push and portable
  `pr-request.json` writer; refuses `main`/`master`/`staging`, never merges or
  deploys.

`extras/terat-hints.zsh` is an extension. `install.sh` ships it and adds one
`source` line to `~/.zshrc`, after the terat one, so a normal install has it
loaded in the next shell. It is on by default because it is the part people ask
about before they have seen it work; leave it out with:

    TERAT_NO_HINTS=1 sh install.sh

Uninstalling removes both the file and the line, so an install/uninstall cycle
leaves nothing behind.

## Confirm it is active

    functions _terat_hint_precmd

If that prints the function body, it is loaded. The line in `~/.zshrc` has to come
after both `terat.zsh` and any `zsh-autosuggestions` line, because the two paint
the same region of the prompt and the extension has to paint last. `install.sh`
appends, so that order holds on a normal install.

## Without installing

You can source it from the checkout:

    source /Users/svl/Projects/terat/extras/terat-hints.zsh

This does not fix the ordering for you, so source it after your autosuggestions
line.

An earlier version of this page told you to `source` a `~/.local/bin` path that
`install.sh` never created, then suggested testing inside `zsh -f`. The path was
wrong and the temporary shell was the wrong idea: this is meant to be part of
your everyday shell, not a special session.

## Commands to type, and what should happen

Each of these fails, leaves a hint on the prompt, and is fixed by one Tab. Type
it, press `Return`, read the hint, press `Tab`, press `Return` again.

| Type this | You should see | Why |
| --- | --- | --- |
| `mkdir foo/bar` | `[tab] mkdir -p foo/bar` | parent directory missing |
| `gti status` | `[tab] git status` | transposition typo |
| `ture` | `[tab] true` | one letter wrong |
| `lsit /tmp` | `[tab] ls /tmp` | transposition typo |
| `cat /tmp` | `[tab] ls /tmp` | `cat` on a directory |
| `grep foo /tmp` | `[tab] grep -r foo /tmp` | `grep` needs recursion |
| `git push` on a branch with no upstream | `[tab] git push --set-upstream origin <branch>` | missing upstream |
| `sl` | `[tab] ls` | anagram of a real command |

All eight rows were verified in a real pty (a `zsh -f` driven by
`pty.fork`), by reading the painted hint out of the terminal output. The
`gti`, `ture`, `lsit`, `sl`, `cat` and `grep` rows each produced exactly the
hint shown. The evidence that matters is the first row, because it has a
side effect: after `Tab` and `Return`, `/tmp/tcparent/child` existed on disk.

Two notes on those rows, both measured rather than assumed:

* `git push` only matches when a remote exists. With no remote at all git says
  `No configured push destination`, which is a different problem and this rule
  stays quiet. Add one (`git remote add origin ...`) and it fires.
* `cat /tmp` and `grep foo /tmp` need the error text `Is a directory` in the
  output, so they only match when the path really is one.

The clearest single check is the first one, because it changes the filesystem.
After Tab and Return:

    ls -d foo/bar

If that now exists, the whole path worked: the failure was detected, the rule
fired, the hint was painted, Tab accepted it, and the shell ran it.

## What should NOT happen

These matter more than the successes, because a wrong suggestion is worse than
no suggestion. None of them should produce a hint:

| Type this | Expected |
| --- | --- |
| `echo hello` | nothing, it succeeded |
| `ls /tmp` | nothing, it succeeded |
| `false` | nothing, no rule matches a bare failure |
| `ls /nonexistent-path-xyz` | nothing, a real error with no correction |
| `xyzzy` | nothing, too far from any real command |
| `imsg send --to 1 --text hi` | nothing, a missing tool is not repaired into `mg`/`mesg` |
| `git log` then `q`, or Ctrl-C | nothing, 130 and 141 count as success |
| `mkdir -p foo/bar` | nothing, already correct |

## Removing it

For good, delete the `source` line and open a new terminal.

In the current shell:

    _terat_hint_uninstall

That removes the prompt hook, clears the flag, and puts `^I` back to
`expand-or-complete`, so completion keeps working and no hint reappears. I first
documented `unset _terat_fix` here and it was wrong: precmd rebuilds the flag on
the very next prompt, so the hint came straight back. The function exists
because of that measurement.

## If you already run zsh-autosuggestions

You do: `~/.zshrc:216` loads it from Homebrew. Both can be loaded, and the two
were measured together in a pty, three configurations side by side:

    autosuggestions alone    ghost='lo-world-unique'
    + terat                  ghost='lo-world-unique'
    + terat + extension      ghost='lo-world-unique'

The ghost is the dimmed remainder after the typed `echo hel`, so it survives
loading terat and this extension unchanged. Specifically:

* history ghosts still appear (`echo hel` offers `echo hello-world-unique`)
* a correction appears after a failure
* Tab accepts the correction
* after the corrected command succeeds, the hint goes away

The only interaction is that on an empty line after a failure, the correction
takes the ghost slot that a history match might have used. That is deliberate: a
fresh failure is more useful than a repeated command.

Load order matters. `terat-hints.zsh` must come after
`zsh-autosuggestions.zsh`, because it rebinds `^I` on load.

## Turning on the decision log

If something does not appear, this shows why, without guessing:

    export TERAT_CORRECT_LOG=/tmp/terat-hints.log

Every prompt then appends either `skip: <reason>` or the rule that fired:

    skip: no failure
    failed rc=1 cmd=[mkdir foo/bar] head=[mkdir]
      _terat_rule_no_such_dir_mkdir -> [mkdir -p foo/bar]
    fix=[mkdir -p foo/bar]

`skip: no failure` on a command that clearly failed usually means the command
was run before `terat.zsh` was sourced, because the extension reads the failure
from terat's own record rather than from the shell.

## Known limits, measured rather than guessed

* One suggestion at a time. Warp returns a list and shows one; this shows one and
  has no cycle key.
* The command-not-found rule compares against every name in `$commands`,
  `$aliases`, `$functions` and `$builtins`. With Homebrew's GNU aliases present
  there are about 1400 candidates, so a ratio-based matcher picked `gtail` for
  `gti` and this uses edit distance instead, which picks `git`.
* No rule runs a model, so nothing here costs a token or waits on a network.
* Rules only match the shapes in the table above. A failure with no rule is
  silent by design.
* The six "should not happen" rows were checked the same way and all stayed
  silent: `echo hello`, `ls /tmp`, `false`, `ls /nonexistent-path-xyz`,
  `xyzzy`, and `mkdir -p /tmp/negok`.
