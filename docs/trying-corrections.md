# Trying the correction extension: a walkthrough

This is the step by step version of `extras/README.md`. It assumes nothing except
a terminal and this checkout at `/Users/svl/Projects/terat`.

`install.sh` now ships this extension and sources it, so a normal install already
has it. The manual load below is still the way to try it without installing, and
to see exactly what the two `source` lines do.

Every transcript below was captured from a real `zsh` running in a pty, with the
escape codes stripped. Nothing here is described from memory.

## What this extension is

It watches the command you just ran. If it failed in a way it recognises, it
paints a dimmed hint after your cursor, showing the command you probably meant.
Press `Tab` and the hint becomes your command line. Press `Return` to run it.

The hint is ghost text, not text in your buffer. It is drawn in the same grey as
your `zsh-autosuggestions` ghost, and pressing any key other than `Tab` makes it
disappear. An earlier version of this file drew it in the normal foreground with
no colour at all, which made it look like a command already typed onto your line.
That was wrong and is fixed; the section at the end records the measurement.

If it does not recognise the failure, it says nothing. There is no model, no
network, no delay, and no token cost.

## Step 1: install it once, next to terat

This is meant to live in your normal shell, exactly like terat does. You load it
once, in `~/.zshrc`, and then forget about it. No flags, no special session.

You already have terat sourced at `~/.zshrc:342`. Put this extension on the line
after it.

```sh
cp /Users/svl/Projects/terat/extras/terat-correct.zsh ~/.local/bin/
```

Then add one line to `~/.zshrc`:

```sh
source $HOME/.local/bin/terat-correct.zsh
```

Open a new terminal. That is the entire setup.

It goes **after** the terat line, because it reads terat's record of what ran and
what it exited with. Both orders were measured and both work, but after terat is
the supported one.

If you would rather not copy the file, you can point the line straight at the
checkout:

```sh
source $HOME/Projects/terat/extras/terat-correct.zsh
```

## Step 2: check that it is active

In the new terminal, there is nothing to type. Confirm it loaded:

```sh
functions _terat_correct_precmd
```

If that prints the function, it is active. If it prints
`_terat_correct_precmd: no such function`, the `source` line is missing, after the
wrong line, or you are in an old terminal that has not reloaded.

That is the difference from what this document used to say: no `zsh -f`, no
sourcing by hand each time. It is part of your shell now.

## Step 3: the first test, in any directory

Type this and press `Return`:

```sh
mkdir a/b
```

`a` does not exist, so `mkdir` fails and prints:

    mkdir: a: No such file or directory

Now look at your prompt. On the empty line you should see, dimmed:

    [tab] mkdir -p a/b

That is the hint. It is not text you typed, and it will not run by itself. To
accept it:

1. Press `Tab`. The dimmed hint becomes a normal command line.
2. Press `Return`.

Then check the result:

```sh
ls -d a/b
```

If that prints `a/b`, the whole path worked: the failure was detected, the rule
fired, the hint was painted, `Tab` accepted it, and the shell ran it. This row is
in the doc because it is the only one you can verify without trusting the screen.

## Step 4: more things to type

Each of these is: type it, press `Return`, look at the hint. Cursor keys and
history are not needed.

| Type this | The hint should say | What it recognised |
| --- | --- | --- |
| `gti status` | `[tab] git status` | a transposition |
| `ture` | `[tab] true` | one letter wrong |
| `lsit` | `[tab] ls` | a transposition |
| `lsit /tmp` | `[tab] ls /tmp` | a transposition, with arguments |
| `sl` | `[tab] ls` | two letters swapped |
| `cat /tmp` | `[tab] ls /tmp` | `cat` was given a directory |
| `grep foo /tmp` | `[tab] grep -r foo /tmp` | `grep` needs recursion |

All seven were measured. Two need a condition to be true:

* `cat /tmp` and `grep foo /tmp` only match when `/tmp` really is a directory and
  the output contains `Is a directory`.
* The `git push` case from `extras/README.md` only fires when a remote exists. In
  a repo with no remote, git says `No configured push destination`, which is a
  different failure, and this extension correctly stays quiet.

## Step 5: the cases that must stay silent

These matter more than the successes, because a wrong suggestion is worse than
none. After each of these you should see **no hint at all**:

| Type this | Why it must be silent |
| --- | --- |
| `echo hello` | it succeeded |
| `ls /tmp` | it succeeded |
| `false` | it failed, but no rule matches a bare failure |
| `ls /nonexistent-path-xyz` | a real error with no obvious correction |
| `xyzzy` | too far from any real command |
| `mkdir -p a/b` | already correct |

All six were measured and all six stayed silent.

If you do see a hint on one of these, that is a real bug worth reporting, and the
log in step 6 will say which rule misfired.

## Step 6: when nothing appears

Turn on the decision log before you start a shell:

```sh
export TERAT_CORRECT_LOG=/tmp/terat-correct.log
```

Then every prompt appends either a skip reason or the rule that fired. A real
capture of a `ture` failure:

    skip: no failure
    failed rc=127 cmd=[ture] head=[ture]
      _terat_rule_command_not_found -> [true]
    fix=[true]

The first line is the prompt before the command ran. The rest is the prompt after.

One thing that looks like a bug and is not: `skip: no failure` on a command that
clearly failed. That means the command ran **before** `terat.zsh` was sourced.
The extension reads the failure from terat's own record, not from the shell, so it
cannot see anything that happened before terat was loaded.

To watch it live in another window:

```sh
tail -f /tmp/terat-correct.log
```

## Step 7: with your real autosuggestions loaded

You run `zsh-autosuggestions` from `~/.zshrc:216`. The two can be loaded
together, and were measured side by side in a pty:

    autosuggestions alone    ghost='lo-world-unique'
    + terat                  ghost='lo-world-unique'
    + terat + extension      ghost='lo-world-unique'

The "ghost" is the dimmed remainder after typing `echo hel`, when history
contains `echo hello-world-unique`. It is identical in all three cases, so
loading terat and this extension does not break it.

You do not need to do anything: it is already loaded in your normal shell, in
the order you set in step 1. To confirm the ghost still works alongside the
extension, type a command you have run before and watch the dimmed remainder
appear.

```sh
source /opt/homebrew/share/zsh-autosuggestions/zsh-autosuggestions.zsh
source /Users/svl/Projects/terat/terat.zsh
source /Users/svl/Projects/terat/extras/terat-correct.zsh
echo hello-world-unique
echo hel
```

You should see the ghost text after `echo hel`. Then `mkdir a/b` on a fresh line
should still give the `[tab] mkdir -p a/b` hint.

Order still matters: autosuggestions first, the extension last, because it
rebinds `Tab` when it loads.

The one interaction, which is deliberate: on an empty line right after a failure,
the correction takes the slot a history ghost might have used. A fresh failure is
more useful than a repeat of your last command.

## Step 8: turning it off

In the shell you loaded it into:

```sh
_terat_correct_uninstall
```

That removes the prompt hook, clears the flag, and restores `Tab` to normal
completion, so completion keeps working and no hint reappears.

Do **not** use `unset _terat_fix`. An earlier version of the docs said that and it
was wrong: the next prompt rebuilds the flag and the hint comes straight back.
The uninstall function exists because of that measurement.

To remove it permanently, delete the `source` line from `~/.zshrc` and open a new
terminal. If you also copied the file, remove it:

```sh
rm -f $HOME/.local/bin/terat-correct.zsh
```

`terat uninstall` does **not** remove this extension, because `install.sh` never
installed it. That is a known gap, recorded in `docs/extensions.md`.

## What it cannot do

* One suggestion at a time, with no key to cycle through alternatives.
* No rule runs a model, so it never explains itself in prose and never costs money.
* It only recognises the shapes in step 4. Any other failure is silent by design,
  which is the honest trade: this is a lookup table, not judgement.

## The two minute version

One setup, once, then every terminal you open has it.

```sh
cp /Users/svl/Projects/terat/extras/terat-correct.zsh ~/.local/bin/
```

Add this line to `~/.zshrc`, after the existing terat line, then open a new
terminal:

```sh
source $HOME/.local/bin/terat-correct.zsh
```

Then type this and press `Return`:

```sh
mkdir a/b
```

Your prompt now shows a dimmed hint:

    [tab] mkdir -p a/b

Press `Tab`, press `Return`. Then check it happened:

```sh
ls -d a/b
```

If that prints `a/b`, it worked. If it prints
`ls: a/b: No such file or directory`, the hint never fired, and step 6 is the
place to look.

## If the very first command already fails

Two things make the first step look broken when it is not, both measured.

**`mkdir a/b` only fails usefully if `a` does not exist.** In a directory where
`a` is already present, `mkdir a/b` succeeds silently and there is nothing for
the extension to react to, so no hint appears and that is correct behaviour. Use
a fresh, specific path instead:

```sh
mkdir /tmp/terat-demo/a/b
```

**This extension needs terat loaded first.** Sourcing only
`extras/terat-correct.zsh` loads cleanly and then never suggests anything,
because it reads the failure from terat's own record. Sourcing it last, after
`terat.zsh`, is required.

If neither applies, turn on the log and look:

```sh
export TERAT_CORRECT_LOG=/tmp/tc.log
```

An empty log on a command that failed means the extension never saw a failure,
which almost always means `terat.zsh` was not loaded in that shell.

## Why the hint used to look like typed text

Reported from a screenshot: the hint appeared in normal colour, right after the
prompt, and looked like the command had been pasted into the buffer before `Tab`
was pressed. Both halves of that were real, for one reason.

`POSTDISPLAY` is drawn in the terminal's foreground colour unless a
`region_highlight` range covers it. `zsh-autosuggestions` sets its own range,
which is why its ghost has always been grey; this file set none, so the hint
inherited the normal text colour. Measured from the raw bytes, before the fix:

    MacBookPro% \x1b[K  [tab] mkdir -p a/b

No colour code before `[tab]`. After the fix, with the ghost colour taken from
`ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE` (`fg=#6c7086` at `~/.zshrc:225`):

    \x1b[38;2;108;112;134m  [tab] mkdir -p a/b

That is the same `38;2;108;112;134` the autosuggestions ghost uses, verified by
reading both from one session.

The second half is that the hint was never in the buffer, even when it looked
like it. Proven by binding a key that dumps `$BUFFER` while the hint was on
screen: `BUFFER` was empty. So the text was always display-only and `Tab` was
always required; it only looked otherwise.

Two things now hold it in place, both measured:

* every documented row paints with the autosuggest colour and the right text
  (all six checked in the real shell, not just in a bare one)
* typing any character makes the hint vanish, so it cannot sit in front of text
  it no longer matches
