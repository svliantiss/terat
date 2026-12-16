# What Open Interpreter does better, and what terat should take from it

Second pass. The first version of this doc was written from Open Interpreter's
documentation and README. This one is written from its source — `install.sh` read
in full, `codex-rs/acp-server` read in full — and it tests terat against what it
found. Where the first pass was shallow, it says so.

Reviewed: [`openinterpreter/openinterpreter`](https://github.com/openinterpreter/openinterpreter)
v0.0.66, HEAD `c1723324c`, cloned read-only to `refs.local/openinterpreter/`
(gitignored, never vendored). 439 MB on disk, 329 MB of it history; 10 846
commits; 2 636 Rust test files; 29 GitHub workflows.

Companion: [`docs/acpx-review.md`](acpx-review.md).

---

## 0. What the first pass missed

The first pass called Open Interpreter's installer "tested, unlike terat's". That
is true and it is the least interesting thing about it. The interesting thing is
*what* the tests assert, and what the installer does about failure — three
mechanisms terat has no equivalent of:

1. **A staging directory and an atomic rename** (§1.1).
2. **An install lock with stale-lock recovery** (§1.2).
3. **Fail-closed digest verification** (§2).

terat has none of the three. Each is a few dozen lines. Two of them fix bugs in
terat that are reachable by pressing Ctrl+C at the wrong moment.

---

## 1. The installer: what 1 228 lines buys

`scripts/install/install.sh` is 1 228 lines against terat's 257. The ratio is not
the point; the three failure modes it handles are.

### 1.1 Stage, then rename — terat mutates in place

Open Interpreter never installs into a live directory. Every layout does the same
dance (`install_package_release`, `:816`):

```sh
stage_release="$RELEASES_DIR/.staging.$(basename "$release_dir").$$"
mkdir -p "$stage_release"
tar -xzf "$archive_path" -C "$stage_release"
# ... chmod, verify ...
if [ -e "$release_dir" ] || [ -L "$release_dir" ]; then rm -rf "$release_dir"; fi
mv "$stage_release" "$release_dir"
```

The live path is replaced by a single `mv` of a fully-populated directory. Until
that `mv`, the old install is untouched and working; after it, the new one is
whole. There is no window in which a user has a half-installed tree.

Then `update_current_link` (`:897`) swaps a symlink atomically, with
`replace_path_with_symlink` (`:621`) trying `mv -Tf`, then `mv -hf`, then
`rm && mv` — because macOS `mv` historically lacks `-T`. And
`release_dir_is_complete` (`:863`) checks the staged tree has every executable it
expects, including `bwrap` on Linux specifically, before it is promoted.

terat instead moves five files **one at a time** into the live directory
(`install.sh:175`):

```sh
mv "$tmp/terat" "$bindir/terat"
mv "$tmp/terat.zsh" "$bindir/terat.zsh"
mv "$tmp/terat.lua" "$bindir/terat.lua"
```

Between the first `mv` and the last there is a real window — a `SIGINT` during
`spin`'s `install` phase, a full disk, a `kill -9` — where `$bindir/terat` is the
new version and `$bindir/terat.zsh` is still the old one. Because `terat.zsh`
drives `terat`, that state is *between two files that must agree*: the shell
widget from one release talking to the CLI from another.

I could not win the race reliably in a test (`kill -9` at 0.4 s and 0.55 s both
landed after the last `mv` — the window is milliseconds), which is exactly why it
has never bitten. It is still the wrong shape, and the fix is OI's: install into
`$bindir/.terat.$$`, then one `mv`. That also shrinks the concurrency hazard in
§1.2 to a single rename.

### 1.2 An install lock, with stale-lock recovery

`acquire_install_lock` (`:565`) tries three mechanisms in order — `lockf` on
macOS, `flock` elsewhere, and a `mkdir` fallback with a PID file:

```sh
if [ "$os" = "darwin" ] && command -v lockf >/dev/null 2>&1; then
  : >>"$LOCK_FILE"; exec 9<>"$LOCK_FILE"; lockf 9; return
fi
if command -v flock >/dev/null 2>&1; then
  exec 9>"$LOCK_FILE"; flock 9; return
fi
while ! mkdir "$LOCK_DIR" 2>/dev/null; do
  if mkdir_lock_is_stale; then
    warn "Removing stale installer lock at $LOCK_DIR"; rm -rf "$LOCK_DIR"; continue
  fi
  sleep 1
done
```

`mkdir_lock_is_stale` (`:541`) is careful in the way that matters: if the stored
PID is alive it is *not* stale; if the timestamp is unreadable it *is*.

terat has no lock, and it is not theoretical. Two installers run concurrently:

```
$ (install.sh &) ; (install.sh &) ; wait
A done rc=0
B done rc=0
$ grep -c 'terat.zsh' ~/.zshrc
2
```

Both succeed, and the `source` line is appended **twice**. I checked the damage
before claiming it: `terat.zsh` has no double-source guard (`head -20`), but it is
idempotent — `typeset -g TERAT_MODE=0` re-runs, the `bindkey` is re-bound, the
`@` widget still works. Verified in a pty with a deliberately doubled `.zshrc`:

```
double-sourced: @@ enters ask mode: True
double-sourced: bindkey present  : True
```

So the duplicate is cosmetic today, and would stop being cosmetic the moment
`terat.zsh` gained any accumulating state. Worth fixing because the fix is free:
guard the append with `grep -qF` — the installer already does exactly that for the
Ghostty keybind.

### 1.3 Ghostty and terminal guidance, which terat already matches

OI's `print_launch_instructions` (`:735`) is the function terat's `exec zsh` note
was modelled on and now equals:

```sh
step "Current terminal: export PATH=\"$BIN_DIR:\$PATH\" then run: $start_command"
step "Future terminals: open a new terminal and run: $start_command"
```

`docs/install.md:22` says the shouter version of the same thing: "Restart your
shell after installation, then verify the binary." terat's note is one line in
`install.sh` plus the `at_added` flag; the difference is that OI separates
*current* from *future* terminal, which is the distinction users actually get
wrong. terat's phrasing already does this, so the first pass's recommendation
here is withdrawn.

### 1.4 An edge case worth stealing: self-referential install directory

`reject_self_referential_install_dir` (`:925`) resolves both paths with
`pwd -P` and refuses:

```sh
if [ -n "$managed_dir_real" ] && [ "$managed_dir_real" = "$bin_dir_real" ]; then
  echo "OPEN_INTERPRETER_INSTALL_DIR ($BIN_DIR) resolves to this release's managed
        executable directory ($managed_dir_real)." >&2
  echo "Installing here would overwrite the managed executable with a
        self-referential symlink. Choose a different ..." >&2
  exit 1
fi
```

terat accepts `TERAT_BIN` and writes into it without resolving symlinks. Setting
`TERAT_BIN` to a symlink that loops back is a narrow case, but the pattern — `pwd
-P` both sides, compare, refuse with an actionable message — is three lines and
terat has no path-realism check anywhere.

---

## 2. Download verification: terat's check is a shebang test

Open Interpreter resolves a release, reads the GitHub release metadata, and pulls
the SHA-256 for each asset out of it (`:267`), validating the shape first:

```sh
case "$digest" in
  sha256:????????????????????????????????????????????????????????????????)
    printf '%s\n' "${digest#sha256:}"; ;;
  *) return 1; ;;
esac
```

and `release_asset_digest` **fails closed** if the digest is missing (`:293`):

```sh
if [ -z "$digest" ]; then
  echo "Could not find SHA-256 digest for release asset $asset." >&2
  exit 1
fi
```

There is a second manifest check (`package_archive_digest`, `:305`) and
`verify_archive_digest` (`:352`) at the point of extraction.

terat's entire verification is three `grep`s (`install.sh:164-169`):

```sh
head -n 1 "$tmp/terat" | grep -q '^#!/bin/sh' || die "the download is not terat; check $base"
grep -q '_terat_accept' "$tmp/terat.zsh" || die "..."
grep -q 'rex.action' "$tmp/terat.lua" || die "..."
```

A two-line file beginning `#!/bin/sh` satisfies the first check:

```
$ printf '#!/bin/sh\necho partial\n' > /tmp/t3.sh
$ head -n 1 /tmp/t3.sh | grep -q '^#!/bin/sh' && echo pass
pass
```

So "is this terat" means "does it start with a shebang". Five files are fetched
independently (`get "$base" terat`, `.zsh`, `.lua`, `-trace.awk`, `-trace.js`)
with nothing tying them to one another or to a version. A truncated `terat` plus
an intact `terat.zsh` installs happily.

**The honest framing:** terat fetches from
`https://raw.githubusercontent.com/svliantiss/terat/main`
(`install.sh:4`), so an attacker who can substitute one file can substitute the
installer. Checksums would not stop a network attacker here. What they *would*
stop is **version skew**: `main` is a moving ref, so two users installing an hour
apart get different code under the same "1.0.0", and a partially-cached fetch
gives a mismatched set. That is a real, ordinary failure, and it is the argument —
not MITM theatre.

Two things make this concrete and cheap:

1. Publish `terat.manifest` with a `sha256` per file, and have the installer
   verify all five, failing closed. ~15 lines with `shasum -a 256`.
2. Pin `base` to a release tag rather than `main`. `TERAT_BASE_URL` already
   allows it, which means the mechanism exists and the default ignores it.

---

## 3. The ACP server: 1 500 lines of Rust, and what it gets right

`codex-rs/acp-server/src/lib.rs` is the closest published analogue to terat's
`acp)` branch. Two things in it are worth having.

### 3.1 A notification cannot write a response, by construction

Cancel is registered through `on_receive_notification` (`:411`), whose closure
calls `agent.cancel()` and returns `Ok(())`. `cancel()` (`:707`) returns
`Result<(), Error>` — there is no return channel. A notification *cannot*
produce a frame even if someone wanted it to.

terat's `session/cancel` is a `case` branch that calls `acp_reply` with an empty
`id` (`terat:656`):

```
{"jsonrpc":"2.0","id":,"result":{}}     <- not JSON
```

This is the single strongest argument for terat validating its own output: the
Rust server makes the bug unrepresentable, terat makes it one forgotten `if`.
**Fixed 2026-12-16**: `acp_reply` now skips an empty id, and the suite sends a
cancel notification and asserts no invalid frame. The durable fix is still the
JSON
parse claim in `docs/acpx-review.md` §4.2.

### 3.2 Capabilities are announced honestly

`grep -n "loadSession\|sessionCapabilities" codex-rs/acp-server/src/lib.rs` → **0
hits**. The Rust server does not claim capabilities it lacks, and terat does the
same (`"loadSession":false`, `"sessionCapabilities":{}`). Both are right; neither
should change. Recorded because a review that only lists faults is not measuring.

---

## 4. Shared-surface discipline: the doc terat should write

`docs/portability.md` is 60 lines and is the best strategic document in either
project. It lists the surfaces Open Interpreter shares with other agents rather
than owning:

| Surface | Location |
| --- | --- |
| Instructions | `AGENTS.md` |
| Skills | `.agents/skills/`, `~/.agents/skills/` |
| MCP | shared config |
| ACP | the protocol |
| Codex exec protocol | compatible JSON |

and then four rules before adding a product-owned format: prefer the shared file,
read in place, never fork a copy, and only own a format when nothing shared fits.

`docs/migrate.md` is the complement: a table mapping each Codex-era thing to its
Open Interpreter destination, plus a "review after import" list for the parts
that cannot migrate mechanically (MCP auth, hooks that run commands, permission
grants).

**terat has no equivalent and is starting to need one.** It owns `TERAT_CMD`,
`TERAT_GLYPH`, `TERAT_SYMBOL`, `TERAT_ON`, `TERAT_MODE`, `TERAT_THREAD`,
`~/.terat/thread.*`, `~/.config/terat/`, `~/.config/starship.toml` modules, a
Ghostty keybind, and a Rex `.lua`. That last one is already a shared-surface
mistake handled correctly: `~/.config/rex/init.lua` is owned by Rex, and terat's
installer *prints* a `dofile` line for the user to add rather than writing it —
which is right, and the reason is exactly portability.md's rule. Writing that rule
down would stop the next feature from forking someone else's config.

The concrete ask: a `docs/surfaces.md` listing every file terat reads and writes,
who owns each, and what happens on uninstall. The uninstall behaviour is already
good — it is only undocumented.

---

## 5. Where terat is deliberately simpler, and should stay so

- **No session store.** OI is a Codex fork with a full `~/.openinterpreter/`
  runtime; terat's context is a `tail -n 200` of a temp file. That is a design
  choice, not a gap, and `acpx-review.md` §3 explains why copying it would be
  wrong for a tool whose user is a person, not an orchestrator.
- **No 29-workflow CI.** OI needs `cargo-deny`, `blob-size-policy`, `codespell`,
  translation sync, and per-platform nextest matrices because it ships binaries
  for five targets. terat is 19 shell files. One workflow running
  `sh test/check.sh` on Linux and macOS would be proportionate — and is currently
  zero, which is the actual finding.
- **No install daemon, no profiles, no lockfile format.** `pick_profile` (`:431`)
  and the `codex-package.json` entrypoint resolver exist because OI ships a
  bundled Node runtime. terat has no runtime.

---

## 6. Ranked recommendations

| # | Change | Effort | Why |
| --- | --- | --- | --- |
| 1 | `fail()` must `exit 1` in `test/check.sh` | 1 char | Shared with the acpx review: the suite cannot fail CI |
| 2 | Install into a staging dir, then one `mv` | ~10 lines | Removes the mixed-version window and shrinks the concurrent-install race |
| 3 | Guard the `.zshrc` append with `grep -qF` | 1 line | Two concurrent installs currently write `source` twice |
| 4 | Publish and verify a `sha256` manifest, fail closed | ~15 lines | `main` is a moving ref; catches skew and partial fetches |
| 5 | Default `base` to a release tag, not `main` | 1 line | `TERAT_BASE_URL` already supports it |
| 6 | Refuse a `TERAT_BIN` that resolves to the install's own dir | ~3 lines | `pwd -P` both sides, as OI does |
| 7 | Add a `docs/surfaces.md` | ~60 lines | Portability discipline; the Rex precedent shows why |
| 8 | One CI workflow running `test/check.sh` | ~20 lines | The Docker matrix exists and is never invoked |

Items 1–5 are an afternoon and remove two reachable failure modes.

---

## Verification

- §1.1 — `install_package_release` `:816-835`, `release_dir_is_complete` `:863`,
  `replace_path_with_symlink` `:621`, `update_current_link` `:897`, all read in
  full. terat's `mv` sequence is `install.sh:175-186`. The mixed-version window is
  argued from statement order, not from a won race; two `kill -9` attempts at
  0.4 s and 0.55 s both landed after the last `mv`, and the doc says so.
- §1.2 — `acquire_install_lock` `:565-596`, `mkdir_lock_is_stale` `:541`. The
  concurrent-install result is a real run: two `install.sh` processes, both
  `rc=0`, `grep -c 'terat.zsh' ~/.zshrc` = 2. The harmless-ness claim is the pty
  test in §1.2, with a deliberately doubled `.zshrc`.
- §1.3 — `print_launch_instructions` `:735-749`; `docs/install.md:22`.
- §1.4 — `reject_self_referential_install_dir` `:925-943`.
- §2 — `release_asset_digest_or_empty` `:267`, `release_asset_digest` `:293`,
  `verify_archive_digest` `:352`. terat's three `grep`s are `install.sh:164-169`;
  the two-line-file pass is a literal run. `base` is `install.sh:4`.
- §3 — `codex-rs/acp-server/src/lib.rs:405-425` (notification), `:707`
  (`cancel` signature); `grep -c` for capability claims returns 0.
- §4 — `docs/portability.md` and `docs/migrate.md` read in full.
- §5 — `pick_profile` `:431`.

Figures: `wc -l scripts/install/install.sh` = 1228; `wc -l
codex-rs/acp-server/src/lib.rs` = 1500; `ls .github/workflows/*.yml | wc -l` = 29;
`find . -path '*codex-rs*' -name '*test*' | wc -l` = 2636; `git rev-list --count
HEAD` = 10846.
