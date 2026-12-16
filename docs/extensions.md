# Extensions: what we built, and what Pi does better

Six things have now been designed or built on top of terat, and each one was
invented separately. This document compares them against a real extension system
that is already installed on this machine, and says what standardising would cost.

The short answer: **Pi's model does not fit terat, but three specific ideas from
it do**, and adopting those three would remove most of the inconsistency below.

## What we actually have

Counted from the repo, not from memory.

| Extension | Kind | Shipped by `install.sh` | Removed on uninstall |
| --- | --- | --- | --- |
| `terat.lua` (Rex action, Ctrl-Shift-I) | Lua, Rex-registered | yes | yes |
| `terat-trace.awk` + `terat-trace.js` | awk + a callback shim | yes | yes |
| `extras/terat-hints.zsh` (ghost text) | zsh, 389 lines | **no** | **no** |
| `docs/actions-and-hints.md` (actions, hints) | design only | no | no |
| `docs/logos-and-todos.md` (logos, todo) | design only | no | no |
| `docs/tab-title.md`, `clear-and-capture.md` | one-line patches | no | no |

That table is the problem in one view. Four different distribution stories for
one concept:

* **Shipped and uninstalled** (`terat.lua`, the tracer): the filename is written
  out five times in `install.sh` (one `get`, one `-s` test, one `chmod`, one `mv`,
  and one entry in the `rm -f` at line 220). Adding a file means editing five
  places and remembering which four are the install half.
* **Documented but orphaned** (`extras/terat-hints.zsh`): `install.sh` contains
  **zero** references to `extras`, verified. The user copies it by hand, so
  `terat uninstall` leaves it behind, still sourced, still running.
* **Never shipped** (the four design docs): each invents its own file, its own
  enable rule, and its own way to be turned off.
* **One-line patches** (`docs/tab-title.md`): not an extension at all, a change to
  a shipped file, so it is reintroduced by every update.

And there is no loader anywhere. Verified: `terat`, `terat.zsh` and `install.sh`
have no plugin directory, no discovery loop, no `source *.d/`. Every extension is
either a hardcoded entry in a five-item list or a `source` line the user adds.

## How Pi does it, read from the installed copy

Pi is at `~/.pi/agent`, version 1.5.2, documented in
`~/.pi/agent/install/releases/1.5.2/.../docs/extensions.md` (3367 lines). Its
model has four moving parts.

### 1. A default export, not a script

An extension is a module whose default export is a function taking one API
object. Read from `~/.pi/agent/extensions/passy-pi-extension.ts`:

```ts
export default async function (pi: ExtensionAPI) {
  pi.unregisterProvider("passy");
  pi.registerProvider("passy", { ... });
}
```

No `main`, no argv parsing, no `if [ "$1" = install ]`. Pi calls it. That is the
whole contract, and it is why extensions compose instead of fighting.

### 2. Three documented locations, one level deep

From `docs/extensions.md`, verbatim:

| Location | Scope |
| --- | --- |
| `~/.pi/agent/extensions/*.ts` or `*.js` | global, all projects |
| `~/.pi/agent/extensions/*/index.ts` | global, subdirectory |
| `~/.pi/agent/extensions/*/package.json` with a `pi.extensions` field | subdirectory with manifest |
| `.pi/extensions/...` | project-local, after trust |

Discovery "goes one level deep." Larger packages declare entry points in a
manifest rather than being found by convention. That is the rule that keeps the
loader from needing to be clever.

### 3. Named events, with a stated composition order

`pi.on(event, handler)` takes a typed event name from a fixed list, and the doc
states how handlers combine (`docs/extensions.md`, Handler Composition): some
notify, some mutate in place, some chain a return value, some gate, and the last
handler wins for a few. The list is real and large, including `session_start`,
`session_shutdown`, `before_agent_start`, `tool_call`, `tool_result`, `input`,
`turn_end`, `agent_settled`, `message_end`, plus provider-level hooks
(`before_provider_request`, `after_provider_response`) and UI hooks
(`ui_prompt_start`, `ui_prompt_end`).

Two details are worth stealing outright:

* **`agent_end` is not "done"**; `agent_settled` is. There is a documented
  mermaid lifecycle explaining that retries, compaction and queued messages all
  restart a run, so anything that wants "the agent has finished" must wait for
  `agent_settled`. terat has exactly this ambiguity today and no name for it.
* **Gate handlers should fail closed** when their safety decision cannot be made.
  That is stated as a rule, not left to each extension.

### 4. Registration verbs, not file conventions

The API surface is a small set of `register*` calls: `registerTool`,
`registerCommand`, `registerShortcut`, `registerFlag`, `registerProvider`,
`registerMessageRenderer`, `registerEntryRenderer`, plus getters and setters.
An extension declares what it adds; it does not become part of the product.

## Why the Pi model as a whole does not fit terat

Not taste. Four measured reasons.

1. **It is TypeScript, and terat cannot execute TypeScript.** The constraint in
   `CONTRIBUTING.md:3-8` is `sh` and `awk` in a bare container. Loading a `.ts`
   plugin needs `node`, `jiti`, and a TypeScript toolchain. That is the exact
   dependency the project exists without.
2. **Pi extensions run with full permissions, and Pi says so.** Its own doc
   warns: "Extensions run with your full system permissions and can execute
   arbitrary code." terat's selling point is that it is one readable script.
   Importing a code-execution plugin directory changes what `terat` is.
3. **A loader is a new failure mode before it is a feature.** Pi has a
   `replacing the runtime` lifecycle, a project-trust gate, a shutdown ordering,
   and `--reload`. terat has none of that machinery and would inherit all of it.
4. **The extensions we want are not tools.** `terat-hints`, the hints, the
   logos, the tab title are all *presentation and shell behaviour*. Pi's model is
   strongest exactly there, but through a TypeScript UI API we cannot call.

So the answer is not "adopt Pi's system". It is "adopt the three ideas that do
not need TypeScript, and fix the distribution mess".

## The three ideas worth adopting

### Idea 1: one manifest per extension, and one place that reads it

Today an extension's metadata is scattered: a filename in `install.sh`, a
`source` line in `.zshrc`, a `dofile` in Rex's `init.lua`, and prose in a doc.
Replace that with a single declaration per extension, and one reader.

Pi uses `package.json` for this because it has npm. terat can use what it already
has: `awk`. The smallest thing that works is a file next to the extension, in the
same `key=value` shape `terat set` already writes:

```sh
# extras/terat-hints/manifest
name=terat-hints
kind=zsh
entry=terat-hints.zsh
loads=shell
needs=zsh-autosuggestions
removes=
```

Then one function in `terat` walks `extras/*/manifest` and dispatches on `kind`,
instead of `install.sh` growing a sixth and seventh hardcoded filename. The
install side and the uninstall side read the **same list**, which is the bug that
made `terat-hints` orphan itself in the first place.

This is not a plugin loader. There is no code execution by convention: the
manifest names a file, and only the four or five `kind`s terat already supports
are accepted. `kind=lua` means "add a dofile line", `kind=zsh` means "add a source
line", `kind=awk` means "ship the file". A `kind` terat does not know is an error,
not an execution.

### Idea 2: name the lifecycle points, because we already have them

terat already has events. They are just unnamed, undocumented, and each extension
rediscovers them. From the code:

| terat's actual hook | Location | Pi's name for it |
| --- | --- | --- |
| `zle-line-init` | created by `terat-hints`, not by terat | roughly `input` |
| `precmd` | `terat.zsh` | roughly `turn_end` |
| `preexec` | `terat.zsh:630` | `user_bash` |
| `session/update` frames | `terat:acp` branch | `message_update` |
| `{"stopReason":...}` reply | ACP `session/prompt` | `agent_settled` |
| `--trace` span open/close | `terat-trace.awk` | provider hooks |

Writing that table down is most of the standardisation. An extension author then
targets a **named point** instead of a zsh hook, and `terat-hints` stops being
special for painting from `zle-line-init` while `actions-and-hints` paints from
`precmd`.

The one genuinely missing concept is Pi's `agent_settled`. terat has a "the
answer finished" moment with no name for it, and no single place that says so.
That has a cost already incurred: the reproducible two-blank-rows-after-an-answer
defect is known from testing but is **not written down in any file in this repo**
(searched: it appears nowhere). A defect that lives only in memory gets
rediscovered. Naming the moment, and recording the defect against it, is a
comment and a paragraph, not a feature.

### Idea 3: the extension declares its cleanup, or it does not ship

Pi requires `session_shutdown` for anything long-lived (its doc has a dedicated
section, "Long-lived resources and shutdown"). We have the failure already:
`terat-hints` binds `^I`, hooks `zle-line-init` and `zle-line-pre-redraw`, adds
a `precmd_functions` entry, and sets `POSTDISPLAY`. It now saves the previous
Tab widget and chains the pre-redraw hook, but turning it off is still not a
variable: `extras/README.md:81` records that `unset _terat_fix` did not work,
"precmd rebuilds the flag", and that is why a 13-line `_terat_hint_uninstall`
exists at all, restoring `^I` and removing the hooks it added.

Standardise that as a rule rather than a per-extension rediscovery: a manifest
entry names its `removes`, and the suite asserts that after removal the function
namespace and hooks are clean. If an extension cannot state how it goes away, it
is not ready.

## What this would change in practice

| Today | After |
| --- | --- |
| `install.sh` names 5 files, twice | manifest list, read once by both paths |
| `extras/` unknown to the installer | `extras/*/manifest` discovered |
| uninstall leaves `terat-hints` behind | same list drives `rm` |
| each doc invents an enable/disable rule | one `kind` decides |
| hooks discovered by reading the source | a table, in this doc and in the code |
| "the answer finished" unnamed | `agent_settled`, named |

## Effort, and what not to do

| Piece | Lines | Notes |
| --- | --- | --- |
| `extras/*/manifest` for the three real extensions | ~15 | three small files |
| manifest reader in `terat` (awk) | ~35 | no globals, no exec |
| `install.sh` install/uninstall driven by it | ~25 | replaces the hardcoded lists |
| hook table as comments in `terat.zsh` | ~10 | doc, not behaviour |
| suite: install, then uninstall, then assert clean | ~40 | must be able to fail |
| **total** | **~125** | no new runtime, no loader |

**Do not build:** a plugin directory that executes arbitrary files, a
`terat --reload`, a trust gate, or a TypeScript bridge. Those are Pi's answer to
Pi's problems. terat's problem is that four extensions have four distribution
stories, and that is fixed with a manifest and a table, not a runtime.

**Do not standardise the design docs.** `actions-and-hints.md` and
`logos-and-todos.md` are unbuilt proposals. Forcing them into a manifest before
they exist would produce a format designed around nothing. Standardise the three
that are real (`terat.lua`, the tracer, `terat-hints`) and let the proposals
adopt the format when they ship.

## The honest counter-argument

A manifest system is more machinery than a five-item `rm -f` list, and terat's
strength is that it is one file you can read. The case for doing it anyway is
narrow and specific: `extras/terat-hints.zsh` is already orphaned today, which
is a real user-visible bug, and the fix for that bug is the same list-driven
install the manifest provides. If `extras/` is instead deleted and every extension
is required to live in the five shipped files, that also resolves it, and costs
**zero** lines. That option is worse for users who want the corpus of optional
extensions, and better for anyone who wants to keep `install.sh` auditable in one
sitting. It should be a deliberate choice, not a default.

## If Pi compatibility is ever wanted

There is one honest path, and it is small: terat already speaks ACP, and Pi
already speaks ACP (`~/.pi/pi-acp` exists on this machine). So a Pi user can use
terat as an *agent* today without any extension work at all. What cannot work is
loading Pi's `.ts` extensions inside terat. The correct statement is: **terat is
compatible with Pi at the protocol layer, and deliberately not at the plugin
layer.**
