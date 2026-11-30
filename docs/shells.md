# Shell compatibility: what actually works

Measured, not assumed. Every row below was run on this machine against the
checkout, with a stub agent (`TERAT_CMD`) so no network or model was involved.

Shells: `sh` (bash 3.2 in POSIX mode), `zsh` 5.9, **fish 4.9.3** (installed for
this test), **nushell 0.117.0** (release binary).

## The matrix

| Capability | sh/bash/zsh | fish | nushell |
| --- | --- | --- | --- |
| `terat --version` | yes | yes | yes |
| `terat <question>` (argv form) | yes | yes | yes |
| piped stdin (`echo q \| terat`) | yes | yes | yes |
| bare `terat` stays in **your** shell | yes | **no** | **no** |
| `@@` ask-mode widget | yes | **no** | **no** |
| installer configures your shell | yes | **no** | **no** |
| installer PATH advice applies | yes | partially | **no** |

The README's claim — *"The `terat` command works in `sh`, `bash`, `zsh`, `fish`,
in a container, over SSH. Ask mode is zsh"* — is **accurate as written**. The
command works. Ask mode does not, and the README says so.

## What a fish or nushell user actually experiences

### 1. The command works

```
$ fish -c 'terat --version'
terat 1.0.0
$ fish -c 'echo "piped q" | env TERAT_CMD=/tmp/stub.sh terat'
STUB-ANSWER
$ fish -c 'env TERAT_CMD=/tmp/stub.sh terat "what is this"'
STUB-ANSWER
```

Same for nushell (`^terat` for the external command; `with-env` for the stub).
No shell-specific code is involved: `terat` never reads `$SHELL`, `$ZSH_VERSION`
or `$BASH_VERSION`, and its shebang is `#!/bin/sh`.

### 2. Bare `terat` replaces their shell with zsh

`terat:848` sets `bare_shell=1` when there are no arguments and both stdin and
stdout are ttys; `terat:945` then does:

```sh
exec "${TERAT_SHELL_BIN:-/bin/zsh}" -l
```

Verified under a pty in both shells. From fish:

```
=svl@MacBookPro /tmp> terat
%                                            <- zsh prompt, fish is gone
```

From nushell, the same. This is by design — bare `terat` is "start me a shell
with the agent wired in" — but it means a fish user loses fish, its config and
its history for that session, with no warning first.

`TERAT_SHELL_BIN` overrides it, and works:

```
$ TERAT_SHELL_BIN=/opt/homebrew/bin/fish ...
=svl@MacBookPro /tmp> terat
Welcome to fish, the friendly interactive shell   <- stayed in fish
```

It is not documented anywhere (`grep -rn TERAT_SHELL_BIN docs/ README.md` → 0
hits), so nobody will find it.

### 3. No ask-mode widget outside zsh

`terat.zsh` binds `@` through zle (27 `zle`/`bindkey` lines). fish and nushell
have their own line editors, and `fish -c 'bind | grep -c "@"'` → 0 bindings, so
`@@` is inert text to them. Only `terat.zsh` ships; there is no `.fish` or `.nu`
file in the published set:

```
$ git ls-files | grep -vE '^docs/|^test/|\.md$'
.gitignore  LICENSE  install.sh  terat  terat-trace.awk  terat-trace.js
terat.lua  terat.zsh
```

This is the honest limit of the design. A fish binding is possible
(`bind \@ ...` + `commandline`); a nushell one would need its own hook. Neither
exists.

### 4. The installer says nothing useful to a fish or nu user

`install.sh` only ever writes to `${ZDOTDIR:-$HOME}/.zshrc` (line 6). A fish user
running it is told:

```
ask mode added to /tmp/fishu/.zshrc
ask mode is not live in THIS shell yet; it is read at startup.
to use @@ right now, run:  exec zsh
```

All three lines are zsh instructions shown to someone who does not run zsh.

Worse, the PATH hint is emitted unconditionally when `$bindir` is not on PATH:

```
note: /tmp/fishu/.local/bin is not on PATH; add it with
  echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc
```

- In **fish**, `export PATH=…` happens to work (fish maps it to `set -x`), but
  writing it to `~/.zshrc` does nothing for a fish user. The correct form is
  `fish_add_path ~/.local/bin`.
- In **nushell**, the line is not merely misplaced, it is a syntax error:

  ```
  $ nu -c 'export PATH="$HOME/.local/bin:$PATH"'
  Error: nu::parser::unexpected_keyword
    x Unexpected keyword.
  ```

The `on_path` check at `install.sh:238-244` also only inspects `.zshrc`, so a
fish user who *has* already added the path is still warned.

### 5. In a container with no zsh, bare `terat` fails loudly

The README's own image installs `gawk coreutils curl` and no zsh. Running bare
`terat` there gives:

```
terat: line 945: /bin/zsh: No such file or directory
RC=126
```

Loud and non-zero, which is the right failure — but it is a dead end for the
`docker run -it … terat` case a new user is most likely to try.

## What is worth fixing, cheapest first

| # | Change | Effort |
| --- | --- | --- |
| 1 | Document `TERAT_SHELL_BIN` in the README and `--help`-ish output | 2 lines |
| 2 | Detect fish/nushell in the installer and print *their* PATH form | ~10 lines |
| 3 | Skip the `.zshrc` PATH note entirely when the login shell is not zsh | ~4 lines |
| 4 | Say, in the installer's ask-mode note, that `@@` needs zsh | 1 line |
| 5 | A `terat.fish` with a `@` binding | ~30 lines |
| 6 | A nushell hook | ~40 lines |

Items 1–4 remove every misleading message without adding a shell backend. Items
5–6 are the only way to make the `@@` gesture real outside zsh, and are a
product decision rather than a bug fix.

## How this was measured

- fish 4.9.3 via `brew install fish`; nushell 0.117.0 from the official
  aarch64-apple-darwin release tarball.
- Interactive behaviour under a real pty (`pty.fork`), with terminal capability
  queries answered, because fish's init blocks on them and a naive pty run
  produces a blank transcript.
- `TERAT_CMD=/tmp/stub.sh` for every turn so results are deterministic and cost
  nothing.
- Exit code for the missing-zsh case read from the shell itself (`terat; echo
  RC=$?`) → `126`.
