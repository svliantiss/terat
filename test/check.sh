#!/bin/sh
# The claims, run inside each distro's container. Prints RESULT=PASS or
# RESULT=FAIL plus one line per fact, so run.sh can show a table.
#
# Nothing here is distro-specific: the same four claims matter everywhere, and
# a difference between distros is the finding.
set -u
fail() { echo "  FAIL $*"; echo RESULT=FAIL; exit 0; }

echo "  zsh=$(zsh --version 2>/dev/null | cut -d' ' -f1-2)"
echo "  sh=$(readlink -f /bin/sh 2>/dev/null | sed 's|.*/||')"

# This script installs into $HOME and appends to $HOME/.zshrc, which is correct
# inside a throwaway container and destructive anywhere else: run on a laptop it
# adds its source lines to the real zshrc on every run, and the copies under /tmp
# then shadow the real install in every new shell. A container has no marker, so
# the marker is the reverse test — if this home already holds a zshrc this script
# did not write, stop rather than edit it. TERAT_TEST_HOME overrides both, so a
# host run can point at a scratch directory and mean it.
if [ "${TERAT_TEST_HOME:-}" != '' ]; then
	HOME=$TERAT_TEST_HOME
	export HOME
	mkdir -p "$HOME"
elif [ -e ~/.zshrc ] && ! grep -q 'TERAT-TEST-HOME' ~/.zshrc 2>/dev/null; then
	printf '  SKIP installed-home zshrc exists and is not ours: %s\n' ~/.zshrc
	printf 'RESULT=SKIP\n'
	exit 0
fi
: >>~/.zshrc
printf '# TERAT-TEST-HOME\n' >>~/.zshrc

# Install the way the README says, from an empty home. Everything the suite
# needs to fake goes in $D, beside terat, and never in ~/.local/bin: on a real
# machine `~/.local/bin/pi` can be a symlink to a managed install, and a `>`
# through it overwrites the agent instead of testing ours. That is not
# hypothetical — it happened, and had to be restored by hand.
# The checkout is wherever this script is: a container keeps it at /src, but a
# clone is anywhere, so the directory above test/ is the source. Resolved before
# HOME changes so a clone runs where it stands.
case $0 in
*/*) src=$(cd "${0%/*}/.." && pwd) ;;
*) src=$(pwd) ;;
esac
[ -f "$src/terat" ] || fail "cannot find terat beside $src"
D=$HOME/Projects/terat
mkdir -p "$D"
# Tracked files when this is a git checkout, so ignored reference clones stay out;
# a tarball has no .git, and then the tree is already exactly what ships. `cp -pPR`
# with a per-file loop because `cp --parents` is GNU-only.
if [ -d "$src/.git" ] && command -v git >/dev/null 2>&1; then
	(cd "$src" && git ls-files -z 2>/dev/null) | while IFS= read -r -d '' f; do
		# A root-level path has no `/*`, so `%/*` leaves the name itself: make
		# the parent only when there is one, or `terat` becomes a directory.
		case $f in */*) mkdir -p "$D/${f%/*}" 2>/dev/null ;; esac
		cp -pP "$src/$f" "$D/$f" 2>/dev/null
	done
else
	cp -R "$src"/. "$D/" 2>/dev/null
fi || fail "copy source"
[ -f "$D/terat" ] || fail "copy source"
chmod +x "$D/terat"

# 1. parses under this distro's sh, zsh and awk
sh -n ~/Projects/terat/terat || fail "sh -n terat"
zsh -n ~/Projects/terat/terat.zsh || fail "zsh -n terat.zsh"
awk -f ~/Projects/terat/terat-trace.awk /dev/null || fail "awk parse"

# A stand-in for pi: this suite is about terat, and no container has credentials.
cat > $D/pi <<'SH'
#!/bin/sh
cat >/dev/null
printf '{"type":"session","cwd":"/t"}\n'
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"ANSWER_OK"}]}}\n'
printf '{"type":"agent_end"}\n'
SH
chmod +x $D/pi
export PATH="$D:$PATH"

# 2. a question gets an answer; piped output is raw, with no label
ans=$(cd /tmp && terat 'q' </dev/null 2>&1)
[ "$ans" = "ANSWER_OK" ] || fail "piped answer was [$ans]"

# 3. through a real pty the prompt becomes the glyph and the answer is labelled
if command -v tmux >/dev/null 2>&1; then
	touch ~/.zshrc
	# Sourced twice on purpose. The prompt branch rewrites PROMPT on the first
	# pass, so a second pass cannot find the binary it looked for and used to
	# fall back to treating the prompt as a literal string — which printed the
	# `$(...)` source instead of a prompt, losing the glyph, the colours and the
	# ~, and landing the cursor a row off. A single source in the test could
	# never catch that.
	printf 'export PATH="$D:$PATH"\nsource ~/Projects/terat/terat.zsh\nsource ~/Projects/terat/terat.zsh\n' >>~/.zshrc
	tmux new-session -d -s T -x 100 -y 30 "zsh -i"
	# Wait for the prompt to be ready rather than guessing: under qemu a
	# `zsh -i` start-up and a fork can both take seconds, and a fixed sleep
	# then reads a half-drawn screen and calls it a fault.
	i=0
	while [ $i -lt 40 ]; do
		sleep 1
		tmux capture-pane -pt T 2>/dev/null | grep -q '%' && break
		i=$((i + 1))
	done
	# Ctrl+X t toggles tracing for the session and says which way it went. Sent at
	# the first prompt, before any answer is being drawn: pressing it right after
	# an answer raced the redraw, and a key read by the tty inside that window is
	# simply lost — which looked exactly like a binding that does not work and
	# passed only when the machine happened to be slow. The key is still sent
	# through tmux to a real zle, which is what catches a binding that is present
	# but swallowed by another widget.
	_terat_trace_key() {
		want=$1
		tmux send-keys -t T C-x t
		i=0
		while [ $i -lt 10 ]; do
			sleep 1
			tmux capture-pane -pt T >/tmp/scrtrace.txt 2>/dev/null
			grep -q "trace: $want" /tmp/scrtrace.txt && return 0
			i=$((i + 1))
		done
		return 1
	}
	sleep 2
	_terat_trace_key on || fail "pty: Ctrl+X t did not turn tracing on; screen was [$(grep -v '^[[:space:]]*$' /tmp/scrtrace.txt | tail -4 | tr '\n' '|')]"
	_terat_trace_key off || fail "pty: Ctrl+X t did not turn tracing off again; screen was [$(grep -v '^[[:space:]]*$' /tmp/scrtrace.txt | tail -4 | tr '\n' '|')]"
	# The `%` above matches the *default* zsh prompt too, so it says the shell is
	# up, not that terat.zsh has loaded. Everything below needs the widget to
	# exist: sent before it does, `@hello` runs as a command and the keypress is
	# read by nothing. Ask the shell directly instead of inferring from the
	# screen, which is the only signal that is actually about readiness.
	tmux send-keys -t T 'whence -w _terat_accept >/dev/null && echo TERAT_READY' Enter
	i=0
	while [ $i -lt 40 ]; do
		sleep 1
		tmux capture-pane -pt T >/tmp/scrready.txt 2>/dev/null
		grep -q 'TERAT_READY' /tmp/scrready.txt && break
		i=$((i + 1))
	done
	grep -q 'TERAT_READY' /tmp/scrready.txt || fail "pty: terat.zsh never loaded in the shell"
	tmux send-keys -t T '@hello' Enter
	# Same here: poll for the label instead of assuming a fixed latency.
	i=0
	while [ $i -lt 60 ]; do
		sleep 1
		tmux capture-pane -pt T >/tmp/scr.txt 2>/dev/null
		grep -q 'Pi:' /tmp/scr.txt && break
		i=$((i + 1))
	done
	tmux kill-server 2>/dev/null
	grep -q '🟅' /tmp/scr.txt || fail "pty: prompt never became the glyph"
	grep -q 'Pi:' /tmp/scr.txt || fail "pty: answer had no label"
	# The prompt must still be a real prompt. Printing the unexpanded `$(...)`
	# left this string on screen, which is how the double-source bug looked.
	grep -q '_terat_render' /tmp/scr.txt && fail "pty: the prompt is printed as source, not run"
	# `%~` unexpanded is the same bug wearing a different hat: -P is what makes
	# the plain branch render like zle would.
	grep -q '%~' /tmp/scr.txt && fail "pty: the prompt shows %~ instead of a path"
	# The answer must sit directly under the question. The line the answer is
	# printed on is one zle already drew, and how many lines that is depends on
	# the prompt: starship begins its output with a newline, so a fixed one-line
	# step-up landed on the prompt's blank half and left a gap. A stray blank
	# line before the label did the same from the other side.
	# q is the last glyph line *before* the answer, not the prompt that is
	# redrawn underneath it, so the trailing prompt cannot satisfy the check.
	awk '/Pi:/ && !a { a = NR } /🟅/ && !a { q = NR } END {
		if (!a || !q || a != q + 1) exit 1
	}' /tmp/scr.txt ||
		fail "pty: the answer is not on the line under the question; screen was [$(grep -n -A2 -B2 'Pi:' /tmp/scr.txt | sed 's/^[[:space:]]*$/·/' | tr '\n' '|')]"
	# The spinner borrows the question line and must erase it first. A bare \r
	# left the frame on top of the prompt: "⠦ rat on  main 🟅".
	grep -qE '^⠋|^⠙|^⠹|^⠸|^⠼|^⠴|^⠦|^⠧|^⠇|^⠏' /tmp/scr.txt &&
		fail "pty: a spinner frame was left on the screen after the answer"
	note=pty+glyph+label
# Two bugs the claims above cannot reach, because each needs a precondition they
# do not supply.
#
# 1. The spinner borrows the line the answer will print on. In ask mode zle has
#    drawn the prompt there, so a bare \r leaves the frame on top of it.
# 2. That line is one line only in the plain branch, where _terat_glyph replaces
#    PROMPT with the glyph alone. Starship opens its output with a newline, so a
#    starship prompt is taller: stepping up once lands on its blank half and
#    strands the answer a line too high.
#
# Both need the shell to take the starship branch and the stand-in agent to be
# slow enough to draw a frame. Neither holds in the instant, single-line claim
# above, which is why reverting either fix still passed.
cat > $D/slowpi <<'SH'
#!/bin/sh
cat >/dev/null
sleep 3
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"SLOW_OK"}]}}\n'
printf '{"type":"agent_end"}\n'
SH
chmod +x $D/slowpi
# A stand-in starship. It emits a leading newline, which is the whole point, and
# a literal %~ for the prompt to expand.
cat > $D/starship <<'SH'
#!/bin/sh
[ "$1" = prompt ] && printf '\n%%~ \342\235\257 '
exit 0
SH
chmod +x $D/starship
tmux new-session -d -s S -x 100 -y 30 "env TERM=xterm-256color PATH=$D:$PATH TERAT_CMD=slowpi zsh -f -i"
sleep 2
tmux send-keys -t S 'setopt prompt_subst' Enter
sleep 1
# The branch matches on ${commands[starship]}, the resolved path, not the name.
tmux send-keys -t S 'PROMPT=$'"'"'$('"$D"'/starship prompt)'"'" Enter
sleep 1
tmux send-keys -t S 'source '"$D"'/terat.zsh' Enter
sleep 1
tmux send-keys -t S 'print -r -- "_R=$PROMPT"' Enter
sleep 1
tmux capture-pane -pt S >/tmp/scrbr.txt 2>/dev/null
grep -q '_R=.*_terat_render' /tmp/scrbr.txt ||
	fail "pty: the starship branch was not taken, so the tall-prompt claims would be vacuous"
# The spinner is checked on the byte stream, not a screenshot: a pane catches a
# frame only if the capture lands in the tenth of a second one is up, so a screen
# assertion here passes for the wrong reason almost every time. Split the stream
# on \r and every frame is then one record, either erased or not.
# LC_ALL is set because spin() falls back to ASCII frames without a UTF-8 locale,
# which would leave this checking a spinner the real screen never shows.
script -q /dev/null sh -c "PATH=$D:\$PATH LC_ALL=en_US.UTF-8 TERAT_CMD=slowpi $D/terat q" >/tmp/scrspin.txt 2>&1
_frames='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
_erase=$(printf '\033[K')
_erased=$(LC_ALL=C tr '\r' '\n' </tmp/scrspin.txt | LC_ALL=C grep -c "^${_erase}[$_frames]" || true)
_bare=$(LC_ALL=C tr '\r' '\n' </tmp/scrspin.txt | LC_ALL=C grep -c "^[$_frames]" || true)
[ "${_erased:-0}" -gt 0 ] ||
	fail "pty: the spinner drew no erased frames, so this claim would be vacuous"
[ "${_bare:-0}" -eq 0 ] ||
	fail "pty: the spinner drew $_bare frame(s) without erasing the line first, so the prompt stays beside the glyph"
# Clear, so the capture holds only rows the bug can spoil: the typed commands
# above mention _terat_render themselves.
tmux send-keys -t S 'clear' Enter
sleep 1
tmux send-keys -t S '@hello' Enter
i=0
while [ $i -lt 30 ]; do
	sleep 1
	tmux capture-pane -pt S >/tmp/scrslow.txt 2>/dev/null
	grep -q 'SLOW_OK' /tmp/scrslow.txt && break
	i=$((i + 1))
done
tmux kill-server 2>/dev/null
grep -q 'SLOW_OK' /tmp/scrslow.txt || fail "pty: a slow answer never arrived"
# The answer goes directly under the question, with no blank line between, even
# though a starship prompt is two lines tall.
awk '/SLOW_OK/ && !a { a = NR } /hello/ && !a { q = NR } END {
	if (!a || !q || a != q + 1) exit 1
}' /tmp/scrslow.txt ||
	fail "pty: a tall prompt left a gap or the answer elsewhere; screen was [$(tail -8 /tmp/scrslow.txt | sed 's/^[[:space:]]*$/·/' | tr '\n' '|')]"
note=pty+glyph+label+layout+spinner
	# The program's own name alone flips the mode, and the name is not the one
	# it used to be: a rename that misses this line leaves `terat` typed at the
	# prompt being sent to the model as a question. It is its own claim because
	# nothing else in the suite types a bare word.
	tmux new-session -d -s W -x 100 -y 30 "zsh -i"
	i=0
	while [ $i -lt 40 ]; do
		sleep 1
		tmux capture-pane -pt W 2>/dev/null | grep -q '%' && break
		i=$((i + 1))
	done
	tmux send-keys -t W 'terat' Enter
	i=0
	while [ $i -lt 20 ]; do
		sleep 1
		tmux capture-pane -pt W >/tmp/word.txt 2>/dev/null
		grep -q '🟅' /tmp/word.txt && break
		i=$((i + 1))
	done
	tmux kill-server 2>/dev/null
	grep -q '🟅' /tmp/word.txt || fail "a bare terat did not flip the prompt to the glyph"
	grep -q 'Pi:' /tmp/word.txt && fail "a bare terat was asked of the model instead of flipping"
	note=$note+word
else
	note=no-tmux
fi

# 4. a plain-text harness works too: no json events, no agent_end, answer on
#    stdout. This is the claude/cursor/dsh shape, and it must not need pi.
cat > $D/plainh <<'SH'
#!/bin/sh
cat >/dev/null
printf '   PLAIN_TEXT_ANSWER\n'
SH
chmod +x $D/plainh
ans=$(cd /tmp && TERAT_CMD=plainh terat 'q' </dev/null 2>&1)
[ "$ans" = "   PLAIN_TEXT_ANSWER" ] ||
	fail "plain-text harness answered [$ans]"

# 5. a harness that fails must not have its complaint served as the answer.
#    A CLI run by hand says why on stdout and exits 1; that text is an error,
#    not a reply, and printing it reads like the model answered.
cat > $D/angry <<'SH'
#!/bin/sh
cat >/dev/null
printf 'rate limited, retry later\n'
exit 1
SH
chmod +x $D/angry
out=$(cd /tmp && TERAT_CMD=angry terat 'q' </dev/null 2>&1)
case $out in
*"exited 1"*) ;;
*) fail "a failing harness was served as the answer: [$out]" ;;
esac

# 8. a harness that answers and then refuses to exit must not be reported as a
#    failure. pi stays alive after agent_end, so terat stops it and `wait` comes
#    back with 143. Reading that as "the harness failed" hides a good answer
#    behind an error, which is worse than either on its own.
cat > $D/stubborn <<'SH'
#!/bin/sh
cat >/dev/null
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"STUBBORN_OK"}]}}\n'
printf '{"type":"agent_end"}\n'
sleep 600
SH
chmod +x $D/stubborn
out=$(cd /tmp && TERAT_CMD=stubborn terat 'q' </dev/null 2>&1)
case $out in
*STUBBORN_OK*) ;;
*) fail "a harness that answered was rejected as failed: [$out]" ;;
esac

# 9. an attachment is inlined, so a harness with no @file support still sees the
#    file. Only some harnesses understand @path; a path handed to one that does
#    not is silently useless, and the model answers about the path.
printf 'the code is TANGERINE\n' >/tmp/attach.txt
cat > $D/echoall <<'SH'
#!/bin/sh
cat
SH
chmod +x $D/echoall
out=$(cd /tmp && TERAT_CMD=echoall terat 'what is the code?' @attach.txt </dev/null 2>&1)
case $out in
*TANGERINE*) ;;
*) fail "an @file was not inlined for the harness: [$out]" ;;
esac

# 10. a task-style harness (grok -p, dsh --profile headless) refuses stdin, so
#     `{}` puts the question on the command line instead. It must arrive as one
#     argument, with spaces and shell syntax intact and not executed.
cat > $D/taskcli <<'SH'
#!/bin/sh
printf 'argc=%s\n' "$#"
for a in "$@"; do printf 'ARG[%s]\n' "$a"; done
SH
chmod +x $D/taskcli
out=$(cd /tmp && TERAT_CMD='taskcli --flag {} --tail' terat 'say "hi" && echo $HOME' </dev/null 2>&1)
case $out in
*'ARG[--flag]'*'Question: say "hi" && echo $HOME'*'ARG[--tail]'*) ;;
*) fail "the {} placeholder did not pass the question as one argument: [$out]" ;;
esac

# 11. two placeholders each get the question. Adjacent ones used to overwrite
#     each other, which silently dropped an argument rather than failing.
out=$(cd /tmp && TERAT_CMD='taskcli {} {}' terat 'Q' </dev/null 2>&1 | sed -n 's/^argc=//p')
case $out in
2) ;;
*) fail "two {} placeholders did not each insert the question (argc=$out)" ;;
esac

# 12. a past shell command in the transcript must not be run again. The harness
#     is an agent with a shell: shown `cmd: rm -rf ...` and then a question, it
#     read the command as the request and executed it in about one run in three.
#     The question now comes first and the history is labelled as history, which
#     is what this checks — the transcript the harness is handed, not the model.
: >/tmp/th.replay
printf 'cmd: touch /tmp/canary/CANARY\n' >/tmp/th.replay
rm -rf /tmp/canary && mkdir -p /tmp/canary
cat >$D/replaycap <<'SH'
#!/bin/sh
cat >/tmp/replay.sent
echo REPLAYED
SH
chmod +x $D/replaycap
: >/tmp/replay.sent
TERAT_THREAD=/tmp/th.replay TERAT_CMD=replaycap terat 'hello' </dev/null >/dev/null 2>&1
# The question must be the first thing the harness reads.
[ "$(head -1 /tmp/replay.sent)" = "Question: hello" ] ||
	fail "the transcript does not open with the question: [$(head -1 /tmp/replay.sent)]"
# The history must be there, and named as history rather than presented bare.
grep -q 'cmd: touch /tmp/canary/CANARY' /tmp/replay.sent ||
	fail "the shell history never reached the harness"
grep -qi 'already' /tmp/replay.sent ||
	fail "the history is presented without saying it already happened"

# 13. a harness that streams must not be cut off at its first quiet moment. The
#     grace window exists because a model pauses mid-answer; reading a pause as
#     "done" printed the first chunk and dropped the rest, which looked like the
#     prompt eating the answer and sent us hunting through the widget instead.
cat > $D/slowh <<'SH'
#!/bin/sh
cat >/dev/null
printf 'first\n'
sleep 2
printf 'second\n'
SH
chmod +x $D/slowh
out=$(cd /tmp && TERAT_CMD=slowh terat 'q' </dev/null 2>&1)
case $out in
*first*second*) ;;
*) fail "a slow harness was cut off: [$out]" ;;
esac

# 6. with the agent missing the failure is explained, not a shell error
err=$(cd /tmp && PATH=/usr/bin:/bin TERAT_CMD= ~/Projects/terat/terat q </dev/null 2>&1)
case $err in
*"pi is not installed"*) ;;
*) fail "missing-agent message was [$err]" ;;
esac

# 6b. and it names the agent that was actually asked: `terat claude` with no
#     claude must not say pi, or the message sends you to the wrong install.
err=$(cd /tmp && PATH=/usr/bin:/bin TERAT_CMD= ~/Projects/terat/terat claude q </dev/null 2>&1)
case $err in
*"claude is not installed"*) ;;
*) fail "missing-claude message was [$err]" ;;
esac

# 6c. `terat set` writes a setting and reads it back, without asking anything.
#     A config that only looks saved is worse than none, so this checks the file
#     too: the first write used to succeed and store nothing, because awk exits 2
#     on a file it cannot open and never reaches END.
export XDG_CONFIG_HOME=/tmp/teratcfg
rm -rf "$XDG_CONFIG_HOME"
got=$(cd /tmp && terat set agent codex </dev/null 2>&1)
case $got in
agent=codex*) ;;
*) fail "set agent said [$got]" ;;
esac
grep -qx 'agent=codex' "$XDG_CONFIG_HOME/terat/settings" || fail "set agent wrote no file"
got=$(cd /tmp && terat set agent </dev/null 2>&1)
[ "$got" = codex ] || fail "set agent read back [$got]"
# a key is never echoed, only acknowledged
got=$(cd /tmp && terat set key sk-not-a-real-key </dev/null 2>&1)
[ "$got" = 'key=(set)' ] || fail "set key said [$got]"
grep -q 'sk-not-a-real-key' "$XDG_CONFIG_HOME/terat/settings" || fail "set key stored nothing"
got=$(cd /tmp && terat config </dev/null 2>&1)
case $got in
*'key=(set)'*) ;;
*) fail "config did not redact the key: [$got]" ;;
esac
case $got in
*sk-not-a-real-key*) fail "config printed the key" ;;
esac
# an unknown agent is refused rather than saved and failed on later
got=$(cd /tmp && terat set agent nosuchagent </dev/null 2>&1)
case $got in
*"no such agent"*) ;;
*) fail "set agent nosuchagent said [$got]" ;;
esac
grep -qx 'agent=codex' "$XDG_CONFIG_HOME/terat/settings" ||
	fail "a refused agent overwrote the saved one"
rm -rf "$XDG_CONFIG_HOME"
unset XDG_CONFIG_HOME

# 6d. `terat <agent>` picks the agent for one question, and the label follows.
#     Without a real binary the command is still the agent's, so the message has
#     to name that agent.
for pair in 'grok Grok' 'dsh dsh' 'opencode opencode'; do
	set -- $pair
	got=$(cd /tmp && PATH=/usr/bin:/bin TERAT_CMD= ~/Projects/terat/terat "$1" q </dev/null 2>&1)
	case $got in
	*"$1 is not installed"*) ;;
	*) fail "terat $1 did not choose $1: [$got]" ;;
	esac
done

# 6e. `--` keeps a question that begins with an agent name from being taken as
#     a request for that agent, and keeps the marker out of the question. Ask
#     mode passes the question as argv words, so this is the interactive case:
#     asking "claude wrote this" must reach the agent as written.
cat >/tmp/whichagent <<'SH'
#!/bin/sh
printf 'AGENT=%s Q=[%s]\n' "$TERAT_AGENT" "$(sed -n '1s/^Question: //p')"
SH
chmod +x /tmp/whichagent
got=$(cd /tmp && TERAT_CMD=/tmp/whichagent ~/Projects/terat/terat -- claude wrote this </dev/null 2>&1)
case $got in
*'AGENT=pi'*) ;;
*) fail "a question starting with an agent name changed the agent: [$got]" ;;
esac
case $got in
*'Q=[claude wrote this]'*) ;;
*) fail "the -- marker leaked into the question: [$got]" ;;
esac
# and the explicit form still selects, so the escape hatch is not the only way
got=$(cd /tmp && TERAT_CMD=/tmp/whichagent ~/Projects/terat/terat grok what is this </dev/null 2>&1)
case $got in
*'AGENT=grok Q=[what is this]'*) ;;
*) fail "terat grok did not select grok: [$got]" ;;
esac

# 6f. dsh is told where its key is, not handed one inline. `apiKey: <literal>`
#     is not a field dsh reads: it starts and then says "No API key for
#     provider", which looks like a bad key rather than a bad config. Only
#     `apiKeyEnv` plus that variable exported actually authenticates.
cat >/tmp/dshkeyprobe <<'SH'
#!/bin/sh
printf 'KEYVAR=%s EXPORTED=%s\n' \
	"$(sed -n 's/.*apiKeyEnv: //p' "$DSH_HOME/profiles/headless/cordis.patch.yml")" \
	"${TERAT_KEY:+yes}"
SH
chmod +x /tmp/dshkeyprobe
export XDG_CONFIG_HOME=/tmp/teratdsh
rm -rf "$XDG_CONFIG_HOME"
(terat set url http://127.0.0.1:1/v1 && terat set key sk-dsh && terat set model m1) >/dev/null 2>&1
got=$(cd /tmp && TERAT_CMD=/tmp/dshkeyprobe ~/Projects/terat/terat dsh q </dev/null 2>&1)
case $got in
*'KEYVAR=TERAT_KEY EXPORTED=yes'*) ;;
*) fail "dsh config was [$got]" ;;
esac
case $got in
*sk-dsh*) fail "the key was written into dsh's config instead of named" ;;
esac
# The model entry must also claim image input. dsh bundles the same library as pi
# and drops an attached image for a model that does not declare one, so the
# answer blames the model for a property of the config.
cat >/tmp/dshimgprobe <<'SH'
#!/bin/sh
cat >/dev/null
grep -A3 'name: m1' "$DSH_HOME/profiles/headless/cordis.patch.yml" 2>/dev/null
SH
chmod +x /tmp/dshimgprobe
export XDG_CONFIG_HOME=/tmp/teratdsh
rm -rf "$XDG_CONFIG_HOME"
(terat set url http://127.0.0.1:1/v1 && terat set model m1) >/dev/null 2>&1
got=$(cd /tmp && TERAT_CMD=/tmp/dshimgprobe ~/Projects/terat/terat dsh q </dev/null 2>&1)
case $got in
*'input: ["text", "image"]'*) ;;
*) fail "dsh model entry does not declare image input: [$got]" ;;
esac
rm -rf "$XDG_CONFIG_HOME"
unset XDG_CONFIG_HOME

# 6g. pi's generated models.json declares that the model can take images.
#     Without `input`, pi treats the entry as text-only and drops the image
#     before the question is asked, so a vision model answers "I cannot see
#     images" — a config fault that reads like the model's own limitation.
cat > $D/pi <<'SH'
#!/bin/sh
cat >/dev/null
cp "$PI_CODING_AGENT_DIR/models.json" /tmp/mj.txt 2>/dev/null
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"X"}]}}\n'
printf '{"type":"agent_end"}\n'
SH
chmod +x $D/pi
rm -f /tmp/mj.txt
XDG_CONFIG_HOME=$(mktemp -d)
export XDG_CONFIG_HOME
terat set url http://127.0.0.1:9/v1 >/dev/null 2>&1
terat set model vision-model >/dev/null 2>&1
terat q </dev/null >/dev/null 2>&1
grep -q '"input":\["text","image"\]' /tmp/mj.txt 2>/dev/null ||
	fail "pi models.json does not declare image input: $(head -c 120 /tmp/mj.txt 2>/dev/null)"
rm -rf "$XDG_CONFIG_HOME"
unset XDG_CONFIG_HOME
# put the answering stand-in back for the claims that follow
cat > $D/pi <<'SH'
#!/bin/sh
cat >/dev/null
printf '{"type":"session","cwd":"/t"}\n'
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"ANSWER_OK"}]}}\n'
printf '{"type":"agent_end"}\n'
SH
chmod +x $D/pi

# 6h. opencode's generated config declares the same thing, spelled `modalities`.
#     It drops the attachment without it, and the answer blames the model.
cat > $D/opencode <<'SH'
#!/bin/sh
cat >/dev/null
cp "$OPENCODE_CONFIG_DIR/opencode.json" /tmp/ocj.txt 2>/dev/null
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"X"}]}}\n'
printf '{"type":"agent_end"}\n'
SH
chmod +x $D/opencode
rm -f /tmp/ocj.txt
XDG_CONFIG_HOME=$(mktemp -d)
export XDG_CONFIG_HOME
terat set agent opencode >/dev/null 2>&1
terat set url http://127.0.0.1:9/v1 >/dev/null 2>&1
terat q </dev/null >/dev/null 2>&1
# It must parse at all as well as carry image input: a stray brace is worse than
# the original bug, because opencode then rejects its entire config.
python3 -c '
import json
d = json.load(open("/tmp/ocj.txt"))
m = list(d["provider"]["terat"]["models"].values())[0]
assert m["modalities"]["input"] == ["text", "image"], m
' || fail "opencode.json is not valid JSON with image modalities: $(head -c 120 /tmp/ocj.txt 2>/dev/null)"
rm -rf "$XDG_CONFIG_HOME"
unset XDG_CONFIG_HOME
terat set agent pi >/dev/null 2>&1

# 6i. the generated config holds the key, so it must not be readable by other
#     users. `>` takes the umask (normally 022), which left a key-bearing file
#     at 644 next to a 600 settings file — the same secret, two permissions.
cat > $D/pi <<'SH'
#!/bin/sh
cat >/dev/null
# Column 1 only: macOS appends an `@` for extended attributes, which is not
# part of the permission bits and would fail a correct 600/700.
ls -ld "$PI_CODING_AGENT_DIR" "$PI_CODING_AGENT_DIR/models.json" 2>/dev/null |
	awk '{print $1}' | tr -d '@' > /tmp/perm.txt
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"X"}]}}\n'
printf '{"type":"agent_end"}\n'
SH
chmod +x $D/pi
rm -f /tmp/perm.txt
XDG_CONFIG_HOME=$(mktemp -d)
export XDG_CONFIG_HOME
terat set url http://127.0.0.1:9/v1 >/dev/null 2>&1
terat set key sk-not-a-real-key >/dev/null 2>&1
terat set model mm >/dev/null 2>&1
terat q </dev/null >/dev/null 2>&1
# Accept only 700 on the dir and 600 on the file: any group/other bit on either
# exposes the key to another user on the same machine.
# Cleared first: the writes below are conditional, so a verdict left over from
# an earlier run would otherwise stand in for this one.
rm -f /tmp/permbad.txt
# First line is the directory, second the file it holds.
sed -n 1p /tmp/perm.txt 2>/dev/null | grep -qx 'drwx------' ||
	echo "key dir is $(sed -n 1p /tmp/perm.txt 2>/dev/null)" >/tmp/permbad.txt
sed -n 2p /tmp/perm.txt 2>/dev/null | grep -qx -- '-rw-------' ||
	echo "key file is $(sed -n 2p /tmp/perm.txt 2>/dev/null)" >>/tmp/permbad.txt
[ -s /tmp/permbad.txt ] && fail "generated pi config is not private: $(tr '\n' ' ' </tmp/permbad.txt)"
rm -rf "$XDG_CONFIG_HOME"
unset XDG_CONFIG_HOME
cat > $D/pi <<'SH'
#!/bin/sh
cat >/dev/null
printf '{"type":"session","cwd":"/t"}\n'
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"ANSWER_OK"}]}}\n'
printf '{"type":"agent_end"}\n'
SH
chmod +x $D/pi
# 6j. `terat models` names what the endpoint serves, and marks the ones that
#     take images. A model can be used without it, but only by already knowing
#     the id — and the image flag is what silently changes an answer, so it has
#     to come from the server rather than from a guess about the name.
#
#     Served from a shell loop rather than python: the containers carry zsh,
#     tmux, curl, gawk and netcat but no interpreter, and a claim that quietly
#     needs one skips itself and still reports PASS.
if command -v nc >/dev/null 2>&1; then
	port=18771
	# busybox nc spells listening `-l -p PORT`; macOS/BSD nc wants `-l HOST PORT`
	# and rejects the other. The flavour decides, instead of assuming one.
	nc_listen="-l 127.0.0.1 $port"
	nc -h 2>&1 | grep -qi busybox && nc_listen="-l -p $port"
	cat >/tmp/modelsrv.sh <<SH
#!/bin/sh
resp() {
	printf 'HTTP/1.1 200 OK\r\ncontent-type: application/json\r\nconnection: close\r\n\r\n'
	printf '%s' '{"object":"list","data":[{"id":"plain/model","capabilities":{"input_modalities":["text"]}},{"id":"sees/model","capabilities":{"input_modalities":["text","image"]}},{"id":"bare/model"}]}'
}
i=0
while [ \$i -lt 4 ]; do
	resp | nc $nc_listen >/dev/null 2>&1
	i=\$((i + 1))
done
SH
	chmod +x /tmp/modelsrv.sh
	/tmp/modelsrv.sh >/dev/null 2>&1 &
	srvpid=$!
	sleep 0.5
	XDG_CONFIG_HOME=$(mktemp -d)
	export XDG_CONFIG_HOME
	terat set url "http://127.0.0.1:$port/v1" >/dev/null 2>&1
	terat models >/tmp/mlist.txt 2>&1
	want='text	plain/model
vision	sees/model
text	bare/model'
	got=$(cat /tmp/mlist.txt)
	[ "$got" = "$want" ] || fail "terat models is wrong: [$got]"
	# A filter narrows by name without changing the flag.
	terat models sees >/tmp/mfilt.txt 2>&1
	[ "$(cat /tmp/mfilt.txt)" = "vision	sees/model" ] ||
		fail "terat models filter is wrong: [$(cat /tmp/mfilt.txt)]"
	kill $srvpid 2>/dev/null
	wait $srvpid 2>/dev/null
	# With no endpoint it must say so rather than print nothing and succeed.
	XDG_CONFIG_HOME=$(mktemp -d)
	export XDG_CONFIG_HOME
	if terat models >/tmp/mnone.txt 2>&1; then fail "terat models succeeded with no endpoint"; fi
	grep -q 'no endpoint' /tmp/mnone.txt || fail "terat models did not name the missing endpoint"
	rm -rf "$XDG_CONFIG_HOME"
	unset XDG_CONFIG_HOME
fi


# 6k. `--trace` propagates one id to the model request and the span post, and
#     `set trace on|off` decides whether that happens without the flag.
#     The provider name is the part worth pinning: the extension registers the
#     traceparent against a provider *name*, and a name that does not match
#     models.json is not an error — the header silently never goes out, so the
#     trace posts and the request it came from cannot be found again.
#     Tested through a stand-in pi rather than $TERAT_CMD, because a custom
#     command deliberately bypasses propagation: it is not terat's agent, so
#     there is nothing to load the extension into.
cat >/tmp/fakepi <<'SH'
#!/bin/sh
cat >/dev/null
printf 'EXT=%s\n' "$(printf '%s' "$*" | grep -c 'terat-trace.js')"
printf 'TRACEID=%s\n' "${TERAT_TRACE_ID:-unset}"
printf 'PROV=%s\n' "${TERAT_TRACE_PROVIDER:-unset}"
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"X"}]}}\n'
printf '{"type":"agent_end"}\n'
SH
chmod +x /tmp/fakepi
# A directory holding only this stand-in, so `command -v pi` finds it and no
# real agent is involved in the claim.
rm -rf /tmp/fakeagent && mkdir -p /tmp/fakeagent
cp /tmp/fakepi /tmp/fakeagent/pi
XDG_CONFIG_HOME=$(mktemp -d)
export XDG_CONFIG_HOME
terat set url http://127.0.0.1:9/v1 >/dev/null 2>&1
terat set model m1 >/dev/null 2>&1
# off: no id, no extension, so nothing can be propagated.
terat set trace off >/dev/null 2>&1
got=$(PATH=/tmp/fakeagent:$PATH TERAT_TRACE_ID= terat q </dev/null 2>&1)
case $got in
*EXT=0*) ;;
*) fail "extension was loaded with tracing off: [$got]" ;;
esac
# on: an id is minted, the extension loads, and it is told the provider name
# terat actually writes into the config it generated.
terat set trace on >/dev/null 2>&1
got=$(PATH=/tmp/fakeagent:$PATH TERAT_TRACE_ID= terat q </dev/null 2>&1)
case $got in
*EXT=1*) ;;
*) fail "set trace on did not load the extension: [$got]" ;;
esac
case $got in
*TRACEID=unset*) fail "set trace on minted no id: [$got]" ;;
esac
case $got in
*PROV=terat*) ;;
*) fail "trace extension was not told the generated provider name: [$got]" ;;
esac
# The flag alone works with tracing off, because asking for one question is
# exactly what it is for.
terat set trace off >/dev/null 2>&1
got=$(PATH=/tmp/fakeagent:$PATH TERAT_TRACE_ID= terat --trace q </dev/null 2>&1)
case $got in
*EXT=1*) ;;
*) fail "--trace did not load the extension: [$got]" ;;
esac
# The session toggle set by ask mode's Ctrl+X t has to beat the saved default,
# or pressing it does nothing in the shell it was pressed in.
terat set trace off >/dev/null 2>&1
got=$(PATH=/tmp/fakeagent:$PATH TERAT_TRACE=1 TERAT_TRACE_ID= terat q </dev/null 2>&1)
case $got in
*EXT=1*) ;;
*) fail "TERAT_TRACE=1 did not override set trace off: [$got]" ;;
esac
terat set trace on >/dev/null 2>&1
got=$(PATH=/tmp/fakeagent:$PATH TERAT_TRACE=0 TERAT_TRACE_ID= terat q </dev/null 2>&1)
case $got in
*EXT=0*) ;;
*) fail "TERAT_TRACE=0 did not override set trace on: [$got]" ;;
esac
# Every agent that can carry a traceparent must actually be given one, and each
# carries it in its own place. Appending `-e` (pi's extension loader) to every
# agent was what shipped first: claude answered "unknown option '-e'" and opencode
# misread the flag, so asking for a trace broke two of the six outright.
# The stub reports where the value ended up, so this fails if a mechanism dies.
cat >/tmp/whichhdr <<'SH'
#!/bin/sh
cat >/dev/null
ids=''
[ -n "${ANTHROPIC_CUSTOM_HEADERS:-}" ] && ids="$ids claude:$ANTHROPIC_CUSTOM_HEADERS"
[ -n "${TERAT_TRACEPARENT:-}" ] && ids="$ids codex-env:$TERAT_TRACEPARENT"
case $* in
*-c*env_http_headers.traceparent*) ids="$ids codex-arg" ;;
esac
for d in "${OPENCODE_CONFIG_DIR:-}" "${DSH_HOME:-}"; do
	[ -n "$d" ] || continue
	for f in "$d/opencode.json" "$d/profiles/headless/cordis.patch.yml"; do
		[ -f "$f" ] && ids="$ids $(grep -o 'traceparent[^,}]*' "$f" 2>/dev/null)"
	done
done
printf 'HDR=%s\n' "$ids"
printf 'ARGV=%s\n' "$*"
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"X"}]}}\n'
printf '{"type":"agent_end"}\n'
SH
chmod +x /tmp/whichhdr
for who in claude codex opencode dsh; do
	case $who in
	claude) hdr_where='claude:traceparent' ;;   # env header list
	codex) hdr_where='codex-env' ;;             # header from an env var
	opencode) hdr_where='traceparent":"' ;;     # options.headers in its config
	dsh) hdr_where='traceparent: ' ;;           # headers: in the provider patch
	esac
	rm -rf /tmp/oneagent && mkdir -p /tmp/oneagent
	cp /tmp/whichhdr "/tmp/oneagent/$who"
	XDG_CONFIG_HOME=$(mktemp -d)
	export XDG_CONFIG_HOME
	(terat set url http://127.0.0.1:9/v1 && terat set model m1) >/dev/null 2>&1
	got=$(PATH=/tmp/oneagent:$PATH TERAT_TRACE_ID= terat --trace "$who" q </dev/null 2>&1)
	rm -rf "$XDG_CONFIG_HOME"
	XDG_CONFIG_HOME=/tmp/terat-claim-nohome
	# None of the other five may be handed pi's extension flag. Read the argv
	# line alone: the question terat builds also lists the working directory, and
	# that listing contains terat-trace.js, so searching the whole output made
	# this fire on a correct run.
	argv_line=$(printf '%s\n' "$got" | grep '^ARGV=' | head -1)
	case $argv_line in
	*terat-trace.js*) fail "$who was handed pi's -e extension: [$argv_line]" ;;
	esac
# The value has to arrive where that agent actually reads it, in the shape the
# router parses, and each agent must get its own mechanism rather than another's.
	case $(printf '%s\n' "$got" | grep '^HDR=' | head -1) in
	*"$hdr_where"*00-[0-9a-f][0-9a-f]*) ;;
	*) fail "$who carried no $hdr_where: $(printf '%s\n' "$got" | grep '^HDR=' | head -1)" ;;
	esac
done
# `trace off` must silence both halves. Gating only the span left the header going
# out, so the router's ledger recorded a trace id while no span was ever posted:
# the split that one id exists to prevent.
cat >/tmp/whichoff <<'SH'
#!/bin/sh
cat >/dev/null
printf 'HDR=%s\n' "${TERAT_TRACEPARENT:-}${ANTHROPIC_CUSTOM_HEADERS:-}"
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"X"}]}}\n'
printf '{"type":"agent_end"}\n'
SH
chmod +x /tmp/whichoff
rm -rf /tmp/offagent && mkdir -p /tmp/offagent
cp /tmp/whichoff /tmp/offagent/codex
XDG_CONFIG_HOME=$(mktemp -d)
export XDG_CONFIG_HOME
(terat set url http://127.0.0.1:9/v1 && terat set model m1 && terat set trace off) >/dev/null 2>&1
# codex is the witness because it reads the header from an env var, which a stub
# can observe; dsh reads it from a generated YAML and cannot answer this question.
# An exported id is a real setup, and it must not smuggle a header past `off`.
# Assert on the id, not on the word: the stub prints the value, so grepping for
# "traceparent" matched nothing and the guard passed over a leaking header.
offhdr=$(PATH=/tmp/offagent:$PATH TERAT_TRACE_ID=deadbeefdeadbeefdeadbeefdeadbeef \
	terat codex q </dev/null 2>&1 | grep '^HDR=' | grep -c 'deadbeef')
[ "$offhdr" = 0 ] || fail "trace off propagated a header anyway"
# And --trace must beat `off`, or the flag is the thing that does not work.
onhdr=$(PATH=/tmp/offagent:$PATH TERAT_TRACE_ID=deadbeefdeadbeefdeadbeefdeadbeef \
	terat --trace codex q </dev/null 2>&1 | grep '^HDR=' | grep -c 'deadbeef')
[ "$onhdr" = 1 ] || fail "--trace did not beat set trace off"
rm -rf "$XDG_CONFIG_HOME"
XDG_CONFIG_HOME=/tmp/terat-claim-nohome
rm -rf /tmp/offagent

# A bad value must be refused rather than stored and read as neither.
if terat set trace yes >/tmp/trbad.txt 2>&1; then fail "set trace accepted an invalid value"; fi
grep -q 'on or off' /tmp/trbad.txt || fail "set trace did not explain the refusal: [$(cat /tmp/trbad.txt)]"
rm -rf "$XDG_CONFIG_HOME" /tmp/fakeagent
unset XDG_CONFIG_HOME

# 7. the transcript actually reaches the question: a question can only be
#    answered from the shell's own history if the history is sent.
if command -v tmux >/dev/null 2>&1; then
	cat > $D/pi <<'SH'
#!/bin/sh
cat >/tmp/q.txt
printf '{"type":"session","cwd":"/t"}\n'
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"ANSWER_OK"}]}}\n'
printf '{"type":"agent_end"}\n'
SH
	chmod +x $D/pi
	tmux new-session -d -s C -x 110 -y 30 "zsh -i"
	sleep 2
	tmux send-keys -t C 'echo CAPTURE_MARKER_XYZ' Enter
	sleep 1.2
	tmux send-keys -t C '@what did I run' Enter
	# Poll for the label rather than assuming a latency: under qemu an answer
	# can take longer than any fixed sleep, and reading the screen too early
	# reports "typing moved the transcript" for a run that never got there.
	i=0
	while [ $i -lt 60 ]; do
		sleep 1
		tmux capture-pane -pt C >/tmp/scr2.txt 2>/dev/null
		grep -q 'Pi:' /tmp/scr2.txt && break
		i=$((i + 1))
	done
	# typing must not disturb what is already on screen
	before=$(grep -c 'Pi:' /tmp/scr2.txt 2>/dev/null)
	before=${before:-0}
	tmux send-keys -t C 'typing'
	sleep 1
	tmux capture-pane -pt C >/tmp/scr3.txt 2>/dev/null
	after=$(grep -c 'Pi:' /tmp/scr3.txt 2>/dev/null)
	after=${after:-0}
	tmux kill-server 2>/dev/null
	grep -q 'CAPTURE_MARKER_XYZ' /tmp/q.txt 2>/dev/null ||
		fail "transcript did not reach the question"
	[ "$before" = "$after" ] ||
		fail "typing moved the transcript ($before -> $after)"
	note="$note+capture+stable"
fi

# 14. The spinner waits on its own line, below the question. A pty is needed
#     because it only draws on a terminal, and a tiny screen model is used rather
#     than the raw bytes because the failure worth catching is cursor movement
#     landing on the wrong row, which leaves the byte stream looking correct.
cat > /tmp/spinpty.py <<'PY'
import os, pty, fcntl, termios, struct, select, sys, re

terat = sys.argv[1]
q = "a question long enough to reach the right hand side of the terminal"

pid, fd = pty.fork()
if pid == 0:
    os.environ.update({"TERM": "xterm-256color", "TERAT_CMD": "/tmp/spinanswer.sh"})
    # terat never prints the question in this path: ask mode does, so stand in
    # for it and end the line the way ask mode does.
    sys.stdout.write(q + "\n")
    sys.stdout.flush()
    os.execv("/bin/sh", ["sh", terat, q])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 60, 0, 0))

buf = b""
while True:
    r, _, _ = select.select([fd], [], [], 0.15)
    if r:
        try:
            c = os.read(fd, 65536)
        except OSError:
            break
        if not c:
            break
        buf += c
    elif b"the answer" in buf:
        break
os.kill(pid, 9)

text = re.sub(r"\x1b\[[0-9;?]*[a-zA-Z]", "", buf.decode("utf-8", "replace"))
rows, col = [[""]], 0
for ch in text:
    if ch == "\n":
        rows.append([""]); col = 0
    elif ch == "\r":
        col = 0
    elif ch == "\b":
        col = max(0, col - 1)
    elif ch.isprintable():
        r_ = rows[-1]
        while len(r_) <= col:
            r_.append(" ")
        r_[col] = ch
        col += 1
rows = ["".join(r) for r in rows]

idx = [i for i, r in enumerate(rows) if "a question long enough" in r]
if not idx:
    sys.exit("question line vanished: %r" % rows[:3])
if not idx[0] + 1 < len(rows) or not rows[idx[0] + 1].strip():
    sys.exit("the spinner is not on its own line: %r" % rows[:4])
print("OK")
PY
cat > /tmp/spinanswer.sh <<'SH'
#!/bin/sh
cat >/dev/null
sleep 0.7
printf 'the answer\n'
SH
chmod +x /tmp/spinanswer.sh
if command -v python3 >/dev/null 2>&1; then
	verdict=$(cd /tmp && python3 /tmp/spinpty.py ~/Projects/terat/terat 2>&1)
	[ "$verdict" = OK ] || fail "spinner is not below the question: $verdict"
	note="$note+spin"
fi

# --- ACP ------------------------------------------------------------------
# The bridge is JSON-RPC on stdin and out, so these claims send frames and read
# frames. A stub agent stands in for a real one: the claims are about the
# protocol, and a model's opinion would make them slow and non-deterministic.
# TERAT_CMD replaces the whole command, which is what a stub needs.
cat >/tmp/acpstub.sh <<'SH'
#!/bin/sh
cat >/dev/null
printf 'STUB_ANSWER\n'
SH
chmod +x /tmp/acpstub.sh

acp_send() {
	printf '%s\n' "$@" |
		TERAT_CMD=/tmp/acpstub.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>/dev/null
}

# initialize must answer version 1 and name this harness: the version check is
# the first thing a client does, and a wrong answer ends the conversation there.
acp_out=$(acp_send '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}')
case $acp_out in
*'"protocolVersion":1'*) ;;
*) fail "acp initialize did not answer protocolVersion 1: $acp_out" ;;
esac
case $acp_out in
*'"name":"terat"'*) ;;
*) fail "acp initialize did not name terat: $acp_out" ;;
esac
note="$note+acp-init"

# A full turn: the answer must arrive as an agent_message_chunk before the
# result, because that is where a client looks for the text.
acp_out=$(acp_send \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
	'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"say it"}]}}')
case $acp_out in
*'"sessionUpdate":"agent_message_chunk"'*STUB_ANSWER*) ;;
*) fail "acp prompt did not stream the answer: $acp_out" ;;
esac
case $acp_out in
*'"stopReason":"end_turn"'*) ;;
*) fail "acp prompt did not end the turn: $acp_out" ;;
esac
note="$note+acp-turn"

# STUB_ANSWER can only appear if the bridge ran an agent, and TERAT_CMD is read
# by the engine rather than the bridge - so the turn went through this script
# rather than being answered in the protocol layer.
case $acp_out in
*'"stopReason"'*) ;;
*) fail "acp did not reach the engine: $acp_out" ;;
esac
note="$note+acp-engine"

# Every frame must be a whole JSON object, and an answer holding a quote and a
# newline must survive escaping. Both are checked, because the braces alone are
# satisfied by a frame that silently drops what it could not escape.
cat >/tmp/acpesc.sh <<'SH'
#!/bin/sh
cat >/dev/null
printf 'a"b\nc\\d\n'
SH
chmod +x /tmp/acpesc.sh
acp_out=$(printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
	'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"q"}]}}' |
	TERAT_CMD=/tmp/acpesc.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>/dev/null)
acp_bad=$(printf '%s\n' "$acp_out" | awk '!/^\{.*\}$/' | head -1)
[ -z "$acp_bad" ] || fail "acp produced a malformed frame: $acp_bad"
# The answer is `a"b` then newline then `c\d`. Escaped, it is a\"b\nc\\d, and the
# chunk must hold exactly that: a raw quote would have broken the frame above,
# and a raw newline would have split this line into two.
case $acp_out in
*'a\"b\nc\\d'*) ;;
*) fail "acp did not escape the answer: $(printf '%s' "$acp_out" | grep agent_message | head -1)" ;;
esac
note="$note+acp-esc"

# An unknown session must be an error. A client that mistypes an id has to be
# told, or it waits forever for a turn that will never start.
acp_out=$(acp_send \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/prompt","params":{"sessionId":"nope","prompt":[{"type":"text","text":"x"}]}}')
case $acp_out in
*'"error"'*'unknown session'*) ;;
*) fail "acp did not reject an unknown session: $acp_out" ;;
esac
note="$note+acp-err"

# A method we do not implement must say so by name. fs/* is the sharp case:
# advertising it and doing nothing would silently lose a client's edits.
acp_out=$(acp_send \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"fs/read_text_file","params":{"path":"/etc/passwd"}}')
case $acp_out in
*'-32601'*'fs/read_text_file'*) ;;
*) fail "acp did not refuse fs/read_text_file: $acp_out" ;;
esac
note="$note+acp-refuse"

# An id must come back with its type. A numeric id that gains quotes cannot be
# matched to its request, and a string id that loses them makes the frame not
# JSON at all - the official TCK failed exactly this way.
acp_out=$(acp_send '{"jsonrpc":"2.0","id":7,"method":"initialize","params":{"protocolVersion":1}}')
case $acp_out in
*'"id":7,'*) ;;
*) fail "acp did not echo a numeric id: $acp_out" ;;
esac
acp_out=$(acp_send '{"jsonrpc":"2.0","id":"abc","method":"initialize","params":{"protocolVersion":1}}')
case $acp_out in
*'"id":"abc",'*) ;;
*) fail "acp did not echo a string id quoted: $acp_out" ;;
esac
note="$note+acp-id"

# The spec's error codes are not interchangeable: -32002 is Resource not found
# and carries the id in data, while -32602 is a client mistake. A client
# distinguishes a stale session from a bad request by these codes alone.
acp_out=$(acp_send \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/prompt","params":{"sessionId":"nope","prompt":[{"type":"text","text":"x"}]}}')
case $acp_out in
*'-32002'*'"data":{"sessionId":"nope"'*) ;;
*) fail "acp used the wrong code for an unknown session: $acp_out" ;;
esac
# session/new without cwd is invalid params, not a session in the bridge's own
# directory: guessing the directory is the client's decision to make.
acp_out=$(acp_send \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"mcpServers":[]}}')
case $acp_out in
*'-32602'*'needs a cwd'*) ;;
*) fail "acp accepted session/new without a cwd: $acp_out" ;;
esac
# Nothing but initialize may come first: a client that opens a session before
# agreeing a protocol version has not been served, it has been guessed at.
acp_out=$(acp_send '{"jsonrpc":"2.0","id":1,"method":"session/new","params":{"cwd":"/tmp"}}')
case $acp_out in
*'-32600'*'initialize'*) ;;
*) fail "acp served a request before initialize: $acp_out" ;;
esac
note="$note+acp-codes"

# A cancel must reach a turn that is still running, and the turn must end with
# `stopReason: cancelled` as a success result. A bridge that only noticed after
# the answer arrived would have nothing to stop, which is the GUI stop button.
cat >/tmp/acpslow.sh <<'SH'
#!/bin/sh
cat >/dev/null
sleep 20
printf 'TOO_LATE\n'
SH
chmod +x /tmp/acpslow.sh
acp_start=$(date +%s)
acp_out=$(
	{
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
			'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
			'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"slow"}]}}'
		sleep 2
		printf '%s\n' '{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"sess_1"}}'
		sleep 2
	} | TERAT_CMD=/tmp/acpslow.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>/dev/null)
acp_end=$(date +%s)
case $acp_out in
*'"stopReason":"cancelled"'*) ;;
*) fail "acp did not cancel a running turn: $(printf '%s' "$acp_out" | tail -1)" ;;
esac
# The agent sleeps 20s. If the cancel did not reach it this claim would sit here
# until then, so the elapsed time is the proof that the turn was interrupted.
[ $((acp_end - acp_start)) -lt 15 ] ||
	fail "acp cancel did not interrupt the turn: took $((acp_end - acp_start))s"
note="$note+acp-cancel"

# A model switch is per session and must not rewrite the saved config: the
# bridge's caller did not ask for a new default. The value must be one the
# session advertised, so the claim reads the offered value out of the reply
# rather than inventing one the bridge is right to refuse.
acp_out=$(acp_send \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}')
acp_offer=$(printf '%s\n' "$acp_out" | sed -n 's/.*"options":\[{"value":"\([^"]*\)".*/\1/p' | head -1)
[ -n "$acp_offer" ] || fail "acp advertised no model to switch to: $acp_out"
acp_out=$(acp_send \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
	"{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/set_config_option\",\"params\":{\"sessionId\":\"sess_1\",\"configId\":\"model\",\"value\":\"$acp_offer\"}}")
case $acp_out in
*"\"currentValue\":\"$acp_offer\""*) ;;
*) fail "acp did not accept an advertised model: $acp_out" ;;
esac
case $(cat "$D/home/terat/settings" 2>/dev/null) in
*model=$acp_offer*) fail "acp wrote the switched model into the saved config" ;;
esac
# A value that was never offered is the client's mistake, and answering as if
# it worked would leave the session asking a model that does not exist.
acp_out=$(acp_send \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
	'{"jsonrpc":"2.0","id":3,"method":"session/set_config_option","params":{"sessionId":"sess_1","configId":"model","value":"_never_offered"}}')
case $acp_out in
*'-32602'*'unsupported value'*) ;;
*) fail "acp accepted an unadvertised model: $acp_out" ;;
esac
note="$note+acp-model"

# `terat acp` at a prompt is a question about acp, not a request to serve one.
# The tell is a pty: reading a terminal as JSON-RPC would eat keystrokes and
# answer nothing, so the bridge must refuse before it reads a frame.
if command -v script >/dev/null 2>&1; then
	acp_out=$(script -q /dev/null sh "$D/terat" acp 2>&1 </dev/null | tr -d '\r')
	case $acp_out in
	*'for a client, not a prompt'*) ;;
	*) fail "acp did not refuse a terminal: $acp_out" ;;
	esac
	note="$note+acp-tty"
fi

# Through a symlink, which is how terat is installed: a link in ~/.local/bin
# pointing into a checkout. $0 is then the link, so the helper is not beside it
# and the bridge used to work only when run from the checkout and fail from
# PATH - which is where a client runs it.
#
# Run from a neutral directory on purpose: a cwd holding a stray helper used to
# hide whether the install was complete.
acp_neutral=$D/neutral
mkdir -p "$acp_neutral"
ln -sf "$D/terat" "$acp_neutral/terat" 2>/dev/null
if [ -L "$acp_neutral/terat" ]; then
	acp_out=$(cd "$acp_neutral" && printf '%s\n' \
		'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' |
		TERAT_CMD=/tmp/acpstub.sh XDG_CONFIG_HOME="$D/home" \
			sh ./terat acp 2>&1)
	case $acp_out in
	*'"protocolVersion":1'*) ;;
	*) fail "acp failed when launched through a symlink: $acp_out" ;;
	esac
	note="$note+acp-symlink"
fi

# An agent that fails must arrive as a JSON-RPC error carrying the agent's own
# words, not as an assistant message. Merging stderr into the answer made an
# expired login look like the reply, with `end_turn`, so a client stored it.
cat >/tmp/acpfail.sh <<'SH'
#!/bin/sh
cat >/dev/null
printf 'AUTH EXPIRED: refresh failed\n' >&2
exit 3
SH
chmod +x /tmp/acpfail.sh
acp_out=$(printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
	'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"q"}]}}' |
	TERAT_CMD=/tmp/acpfail.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>&1)
case $acp_out in
*'"error"'*'AUTH EXPIRED'*) ;;
*) fail "acp turned a failed agent into an answer: $acp_out" ;;
esac
case $acp_out in
*'"stopReason"'*) fail "acp gave a failed turn a stop reason: $acp_out" ;;
esac
note="$note+acp-fail"

# A healthy agent that also writes to stderr must still have only its stdout
# treated as the answer, or the diagnostic gets stored as the reply.
cat >/tmp/acpnoisy.sh <<'SH'
#!/bin/sh
cat >/dev/null
printf 'NOISE_ON_STDERR\n' >&2
printf 'CLEAN_ANSWER\n'
SH
chmod +x /tmp/acpnoisy.sh
acp_out=$(printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
	'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"q"}]}}' |
	TERAT_CMD=/tmp/acpnoisy.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>&1)
case $acp_out in
*'"text":"CLEAN_ANSWER"'*) ;;
*) fail "acp lost a healthy agent's answer: $acp_out" ;;
esac
case $acp_out in
*'NOISE_ON_STDERR'*) fail "acp let stderr into the answer: $acp_out" ;;
esac
note="$note+acp-stderr"

# A client must be able to choose the agent for its own session. ACP has no field
# for "which harness", so it is a config option under the `_` category the spec
# reserves for extensions; a client that ignores unknown categories still gets a
# working session on the saved agent.
cat >/tmp/acpwho.sh <<'SH'
#!/bin/sh
cat >/dev/null
printf 'ANSWERED_BY=%s\n' "${TERAT_AGENT:-unset}"
SH
chmod +x /tmp/acpwho.sh
acp_out=$(printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
	'{"jsonrpc":"2.0","id":3,"method":"session/set_config_option","params":{"sessionId":"sess_1","configId":"_agent","value":"codex"}}' \
	'{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"q"}]}}' |
	TERAT_CMD=/tmp/acpwho.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>&1)
case $acp_out in
*'"id":"_agent"'*) ;;
*) fail "acp did not offer a way to pick the agent: $acp_out" ;;
esac
# Answering `codex` in the reply is not the same as codex doing the work: this
# asserts the name reached the process that answered.
case $acp_out in
*'ANSWERED_BY=codex'*) ;;
*) fail "acp did not switch the agent for the session: $acp_out" ;;
esac
# A name that is not an agent is refused rather than stored.
acp_out=$(printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
	'{"jsonrpc":"2.0","id":3,"method":"session/set_config_option","params":{"sessionId":"sess_1","configId":"_agent","value":"not-an-agent"}}' |
	TERAT_CMD=/tmp/acpwho.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>&1)
case $acp_out in
*'-32602'*'no such agent'*) ;;
*) fail "acp accepted an agent that does not exist: $acp_out" ;;
esac
note="$note+acp-agent"

# A client may put its next request on the wire while a turn is still running.
# The turn's poll reads the transport to catch a cancel, so a line it is not
# interested in has to be kept for the loop: dropping it lost the request
# silently, and the client waited forever for a reply nothing would send.
cat >/tmp/acpcount.sh <<'SH'
#!/bin/sh
cat >/dev/null
printf 'one answer\n'
SH
chmod +x /tmp/acpcount.sh
acp_out=$(printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
	'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"a"}]}}' \
	'{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"b"}]}}' \
	'{"jsonrpc":"2.0","id":5,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"c"}]}}' |
	TERAT_CMD=/tmp/acpcount.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>&1)
acp_n=0
for acp_id in 3 4 5; do
	case $acp_out in
	*"\"id\":$acp_id,\"result\":{\"stopReason\""*) acp_n=$((acp_n + 1)) ;;
	esac
done
[ "$acp_n" -eq 3 ] || fail "acp answered only $acp_n of 3 pipelined requests"
note="$note+acp-pipeline"

# A cancel names a session, and only that session's turn may stop. Killing
# whichever turn happened to be running stopped the wrong conversation, which is
# the exact thing a session id exists to prevent.
cat >/tmp/acpiso.sh <<'SH'
#!/bin/sh
cat >/dev/null
sleep 4
printf 'COMPLETED\n'
SH
chmod +x /tmp/acpiso.sh
acp_out=$(
	{
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
			'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
			'{"jsonrpc":"2.0","id":3,"method":"session/new","params":{"cwd":"/tmp"}}' \
			'{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"a"}]}}'
		sleep 1
		printf '%s\n' '{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"sess_2"}}'
		sleep 6
	} | TERAT_CMD=/tmp/acpiso.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>/dev/null)
# sess_1's turn must reach its own end. A cancel for sess_2 that killed it would
# show `cancelled` on id 4 instead.
case $acp_out in
*'"id":4,"result":{"stopReason":"end_turn"'*) ;;
*) fail "a cancel for one session stopped another session's turn: $(printf '%s' "$acp_out" | grep -o '"id":4[^}]*}' | head -1)" ;;
esac
note="$note+acp-cancel-scope"

# A session is a conversation, so its second prompt has to be asked with the
# first one's history. The shell gets that for free: the thread is keyed on
# $PPID, and the shell outlives both calls. Each turn here is a subshell forked
# from the bridge, so $PPID was a different number every turn, the thread file
# was new each time, and turn two was asked as though turn one had never
# happened -- which is the entire reason to send a second prompt. Two sessions
# in one process must also stay separate.
cat >/tmp/acpctx.sh <<'SH'
#!/bin/sh
n=$(grep -c '^user:' 2>/dev/null || true)
printf 'ctx=%s\n' "$n"
SH
chmod +x /tmp/acpctx.sh
acp_out=$(printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
	'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"one-a"}]}}' \
	'{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"one-b"}]}}' \
	'{"jsonrpc":"2.0","id":5,"method":"session/new","params":{"cwd":"/tmp"}}' \
	'{"jsonrpc":"2.0","id":6,"method":"session/prompt","params":{"sessionId":"sess_2","prompt":[{"type":"text","text":"two-a"}]}}' |
	TERAT_CMD=/tmp/acpctx.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>&1)
# id 4 must carry id 3's history, and id 6 must not carry sess_1's.
case $acp_out in
*'ctx=0'*'ctx=1'*'ctx=0'*) ;;
*) fail "a session did not keep its own history: $(printf '%s' "$acp_out" | grep -o 'ctx=[0-9]' | tr '\n' ' ')" ;;
esac
note="$note+acp-session-context"

# The README promises it works with no HOME at all, and inside a container the
# cwd is often read-only too. The thread is written after the answer, so an
# unwritable thread path did not fail the question -- it printed the answer and
# then replaced a line of the product's own output with "No such file or
# directory" from the shell. Silencing stderr has to come *before* the >> that
# opens the path, or the message is already out.
nodir=/tmp/terat-nohome-ro.$$
mkdir -p "$nodir" && chmod 555 "$nodir"
out=$(cd "$nodir" && env -u HOME TERAT_CMD='printf "ANSWERED\n"' \
	XDG_CONFIG_HOME=/tmp/terat-nohome-cfg.$$ sh "$D/terat" 'why did that fail' 2>&1)
chmod 755 "$nodir" 2>/dev/null
rm -rf "$nodir" /tmp/terat-nohome-cfg.$$
case $out in
*ANSWERED*) ;;
*) fail "no HOME and a read-only cwd produced no answer: $out" ;;
esac
case $out in
*'No such file'*) fail "the thread write leaked a shell error instead of an answer: $out" ;;
esac
note="$note+acp-nohome-readonly"

# JSON lets `/` be written `\/`, and Foundation writes it that way by default.
# A client using JSONSerialization without .withoutEscapingSlashes therefore
# sent "session\/new" and got -32601 for a method terat implements: the
# handshake passed and every call after it failed, which reads like a broken
# agent rather than a spelling. Measured against a real macOS client.
escframe=$(printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session\/new","params":{"cwd":"\/tmp","mcpServers":[]}}' \
	| sh "$D/terat" acp 2>&1 | tail -1)
case $escframe in
*'"sessionId"'*) ;;
*) fail "an escaped \\/ in a method name was not unescaped: $escframe" ;;
esac
note="$note+acp-escaped-slash"

# A GUI app gets launchd's PATH, not the login shell's, so an agent installed
# in ~/.local/bin looked absent. The failure landed on the *turn*, not on
# session/new -- a session needs a cwd, not an agent -- so a claim that only
# asserts the session would pass with the bug present. This one asks a real
# question through a stub agent placed only in ~/.local/bin, which is the
# shape of the bug: found on the login PATH, invisible to launchd.
guihome=/tmp/gui-home
rm -rf "$guihome" && mkdir -p "$guihome/.local/bin"
cat >"$guihome/.local/bin/pi" <<'SH'
#!/bin/sh
cat >/dev/null
printf 'pong\n'
SH
chmod +x "$guihome/.local/bin/pi"
gui=$(printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp","mcpServers":[]}}' \
	'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"pong"}]}}' \
	| env -i PATH=/usr/bin:/bin HOME="$guihome" sh "$D/terat" acp 2>&1)
# Match the *agent* chunk, not any occurrence of "pong": the question itself is
# echoed back in user_message_chunk, so a bare match passes even when the turn
# failed to reach an agent at all. That is how this claim first passed with the
# fix removed.
case $gui in
*'"sessionUpdate":"agent_message_chunk"'*'"text":"pong"'*) ;;
*) fail "a turn under a GUI PATH could not find the agent in ~/.local/bin: $(printf '%s' "$gui" | tail -1)" ;;
esac
note="$note+acp-gui-path"

# An editor sends a file mention as a resource_link block, not as text:
# Zed's @src/lib.rs, and every client that follows the spec. terat kept only
# text blocks, so the mention vanished with no error -- the prompt still had
# text, and the agent answered as though the file had never been named.
# terat attaches by argument (@file), so the link has to become one, and the
# test has to prove the file CONTENT arrived: naming it is not attaching it.
atdir=/tmp/atlink
rm -rf "$atdir" && mkdir -p "$atdir"
printf 'MAGIC_MARKER_12345\n' >"$atdir/app.rs"
printf '#!/bin/sh\ncat\n' >"$atdir/echo.sh" && chmod +x "$atdir/echo.sh"
linked=$(printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp/atlink"}}' \
	'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"what is this"},{"type":"resource_link","uri":"file:///tmp/atlink/app.rs","name":"app.rs"}]}}' \
	| TERAT_CMD="$atdir/echo.sh" HOME=/tmp/atlink-home sh "$D/terat" acp 2>&1)
case $linked in
*MAGIC_MARKER_12345*) ;;
*) fail "a resource_link file mention did not reach the agent: $(printf %s "$linked" | tail -1)" ;;
esac
note="$note+acp-resource-link"

# The spec name is session/set_config_option (the SDK serialises
# SetSessionConfigOptionRequest to it). acp-cli -- a real client, used for
# headless flows -- sends session/set_session_config_option instead, and got
# -32601 for a method that works. Both spellings now serve the same branch;
# this claim pins the non-spec one, because that is the one that broke.
cfgalt=$(printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
	'{"jsonrpc":"2.0","id":3,"method":"session/set_session_config_option","params":{"sessionId":"sess_1","configId":"_agent","value":"dsh"}}' \
	| sh "$D/terat" acp 2>&1 | tail -1)
case $cfgalt in
*'"currentValue":"dsh"'*) ;;
*) fail "the acp-cli spelling session/set_session_config_option was refused: $cfgalt" ;;
esac
note="$note+acp-config-option-spelling"

# `@@` is the way into the mode, and it has to be typed rather than bound: no key
# sequence works in every terminal (Ctrl+Shift+I cannot exist where the terminal
# never reports Ctrl+Shift, and Ctrl+I is the TAB byte). Two at signs, because a
# single `@` already means "this file" and must keep meaning that.
if command -v zsh >/dev/null 2>&1; then
	cat >"$D/atdrive.zsh" <<'ZSH'
source "$1"
_terat_apply() { : }
_terat_ask() { print -r -- "ASKED[$1]" }
zle() { : }
for buf in '@@' '@@ hello world' '@screenshot.png what is this'; do
	TERAT_MODE=0
	BUFFER=$buf
	_terat_accept
	print -r -- "MODE=$TERAT_MODE BUFFER=$buf"
done
ZSH
	atout=$(TERAT_CMD='printf x' zsh "$D/atdrive.zsh" "$D/terat.zsh" 2>&1)
	# `@@` alone enters without asking; `@@ q` enters and asks the question
	# without its marker; a single `@` stays a file reference and falls through.
	case $atout in
	*'MODE=1 BUFFER=@@'*) ;;
	*) fail "a bare @@ did not enter the mode: $atout" ;;
	esac
	case $atout in
	*'ASKED[hello world]'*) ;;
	*) fail "@@ did not ask the question after the marker: $atout" ;;
	esac
	case $atout in
	*'ASKED[hello world]'*'MODE=0 BUFFER=@screenshot.png'*|*'MODE=0 BUFFER=@screenshot.png'*) ;;
	*) fail "a single @ stopped being a file reference: $atout" ;;
	esac
	note="$note+at-at-entry"

	# `@@` has to fire on the second at sign, with no Return: the README says
	# "type @@ and it fires immediately", and a claim that only tested it with
	# a Return after it would pass while the promise stayed false. Two at signs
	# and nothing else, then look for the glyph on the screen.
	cat >"$D/atfire.py" <<'PY'
import os, pty, fcntl, termios, struct, time, select, sys
pid, fd = pty.fork()
if pid == 0:
    os.environ.update({"TERM": "xterm-256color"})
    os.execv("/bin/zsh", ["zsh", "-f", "-i"])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 60, 0, 0))
buf = b""
def drain(t):
    global buf
    end = time.time() + t
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            try: buf += os.read(fd, 65536)
            except OSError: return
drain(1.0)
os.write(fd, b"PROMPT='<<P>> '; source " + sys.argv[1].encode() + b" 2>/dev/null\n")
drain(0.8)
glyph = "\U0001F7C5".encode("utf-8")
# A `@` that does not begin a word must not fire. Checked first, while the
# shell is still a plain shell: once the mode is on, the prompt itself is
# the glyph and every keystroke would look like a misfire.
mark = len(buf)
os.write(fd, b"echo a@@b\n")
drain(1.5)
misfire = glyph in buf[mark:]
# Two at signs and nothing else: this is the claim. No newline is sent.
mark = len(buf)
os.write(fd, b"@@")
drain(1.5)
fired = glyph in buf[mark:]
print(("FIRED" if fired else "NOFIRE") + ("-MISFIRE" if misfire else "-CLEAN"))
PY
	atfire=$(cd /tmp && python3 "$D/atfire.py" "$D/terat.zsh" 2>&1 | tail -1)
	[ "$atfire" = FIRED-CLEAN ] ||
		fail "typing @@ did not fire without Return, or fired mid-word: $atfire"
	note="$note+at-fires-instantly"

	# Two claims about the mode's own UI, both found by looking at a screenshot
	# of a real session rather than at the code.
	#
	# 1. ~/.config/starship.toml switches the prompt glyph on TERAT_ON, and
	#    nothing ever set it, so the rat never appeared in the prompt.
	# 2. The answer is drawn by stepping the cursor up over the prompt's lines.
	#    The count included the line the cursor was already on, so with a
	#    two-line starship prompt every reply landed one row too high; at the top
	#    of a short window that scrolled the oldest reply away, which is what made
	#    a run of questions look like it lost its last answer.
	#
	# Both are invisible to a fixture prompt, so this drives a real starship one.
	# ~/.config/starship.toml picks its prompt module with `test "$TERAT_ON" = 1`,
	# and starship runs as a child process, so the mode can only reach it through
	# the environment. Nothing exported it, so the module that ran was the arrow:
	# the glyph looked right anyway (terat also substitutes it), but it carried
	# the arrow's green instead of the rat's purple, and the rat module's own
	# layout never ran. Asserting the glyph would not catch this; asserting the
	# variable the config reads does.
	uion=$(zsh -f -c "source \"$D/terat.zsh\" 2>/dev/null
		TERAT_MODE=1; _terat_apply; print -r -- \"\${TERAT_ON:-unset}\"" 2>/dev/null | tail -1)
	uioff=$(zsh -f -c "source \"$D/terat.zsh\" 2>/dev/null
		TERAT_MODE=0; _terat_apply; print -r -- \"\${TERAT_ON:-unset}\"" 2>/dev/null | tail -1)
	[ "$uion" = 1 ] || fail "TERAT_ON is not exported in ask mode, so starship draws the arrow module: '$uion'"
	[ "$uioff" = unset ] || fail "TERAT_ON stays exported outside ask mode: '$uioff'"
	note="$note+askui-glyph"
	# And the effect that actually reached the screen. With the mode on, starship
	# must run the rat module, so the glyph carries the rat's colour (1;35) and
	# not the arrow's green (1;32). This is the assertion that would have caught
	# the bug: the glyph looked right either way, because terat substitutes it.
	if command -v starship >/dev/null 2>&1 && [ -f "$HOME/.config/starship.toml" ]; then
		col=$(zsh -f -c '
			source "'"$D"'/terat.zsh" 2>/dev/null
			TERAT_MODE=1; _terat_apply
			starship prompt --terminal-width=60 2>/dev/null
		' 2>/dev/null | tr -d '\n')
		case $col in
		*'1;35'*) ;;
		*) fail "ask mode still draws the arrow's module (no 1;35 purple glyph): starship did not see TERAT_ON" ;;
		esac
	fi
	note="$note+askui-colour"
fi

# A machine with nowhere to write a settings file must still be configurable.
# This is what makes `docker run -e` work on a fresh image with no writable home.
cat >/tmp/acpcfgpeek.sh <<'SH'
#!/bin/sh
cat >/dev/null
printf 'ENV_CFG=%s\n' "$(cat "$PI_CODING_AGENT_DIR/models.json" 2>/dev/null)"
SH
chmod +x /tmp/acpcfgpeek.sh
acp_out=$(printf 'q\n' |
	HOME="$D/nowhere" XDG_CONFIG_HOME="$D/nowhere" \
	TERAT_URL=http://env-host:1234/v1 TERAT_KEY=ENVKEY TERAT_MODEL=env/model-x \
	TERAT_CMD=/tmp/acpcfgpeek.sh TERAT_THREAD="$D/envthread" \
	sh "$D/terat" pi -- 2>&1)
# The URL, the key and the model all have to land, because a config with two of
# the three is a machine that looks configured and cannot answer.
case $acp_out in
*'http://env-host:1234/v1'*) ;;
*) fail "env did not configure the endpoint: $acp_out" ;;
esac
case $acp_out in
*'ENVKEY'*) ;;
*) fail "env did not configure the key: $acp_out" ;;
esac
case $acp_out in
*'env/model-x'*) ;;
*) fail "env did not configure the model: $acp_out" ;;
esac
note="$note+env-config"

# An option terat does not know must be refused, not swallowed. A dropped option
# used to be read as the question, so a mistyped flag silently answered whatever
# line came next instead of saying it did not know the word. Exit 2 and a
# message, with the accepted option named.
printf '#!/bin/sh\ncat >/dev/null\nprintf "OPTION_OK\\n"\n' >"$D/optstub.sh"
chmod +x "$D/optstub.sh"
if printf 'q\n' | TERAT_CMD="$D/optstub.sh" XDG_CONFIG_HOME="$D/opth" \
	sh "$D/terat" --no-such-option >/dev/null 2>&1; then
	fail "an unknown option was accepted instead of refused"
fi
printf 'q\n' | TERAT_CMD="$D/optstub.sh" XDG_CONFIG_HOME="$D/opth" \
	sh "$D/terat" --no-such-option 2>&1 | grep -q 'no such option' ||
	fail "an unknown option was not named in the error"
# And the real one still reaches the answer.
for opt in --trace; do
	out=$(printf 'q\n' | TERAT_CMD="$D/optstub.sh" XDG_CONFIG_HOME="$D/opth" \
		TERAT_THREAD="$D/optthread" sh "$D/terat" "$opt" -- 'q' 2>&1)
	[ "$out" = OPTION_OK ] || fail "$opt is a real option but gave [$out]"
done
# --version names a release, so a bug report ties back to one; and ACP's agentInfo
# must report the same string rather than a placeholder that never changes.
ver=$(sh "$D/terat" --version 2>&1)
case $ver in
"terat "[0-9]*) ;;
*) fail "--version gave [$ver]" ;;
esac
acpv=$(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{}}}' |
	TERAT_CMD=/bin/cat sh "$D/terat" acp 2>&1 |
	awk 'match($0, /"version":"[^"]*"/) { print substr($0, RSTART + 11, RLENGTH - 12); exit }')
[ -n "$acpv" ] && [ "terat $acpv" = "$ver" ] ||
	fail "acp agentInfo.version [$acpv] does not match --version [$ver]"
# A single copied file is a complete install: no helper beside it, and ACP still
# answers. This is the promise the README makes, so it is asserted on the copy.
single=$D/singlecopy
mkdir -p "$single"
cp "$D/terat" "$single/terat" 2>/dev/null
single_out=$(cd /tmp && printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' |
	TERAT_CMD=/bin/cat sh "$single/terat" acp 2>&1)
case $single_out in
*'"agentInfo"'*) ;;
*) fail "a copied terat alone could not answer acp: [$single_out]" ;;
esac
note="$note+single-file"
note="$note+version"
note="$note+options"

# Each top-level command must appear once. A `case` takes the first matching arm,
# so a second copy of one is unreachable — and it drifted: the duplicate `attach`
# still said grok had no image path while the live one had been measured. Nothing
# failed, because dead code cannot be wrong out loud.
for cmd in set config agents models attach; do
	n=$(grep -c "^$cmd)" "$D/terat")
	[ "$n" -eq 1 ] || fail "the \`$cmd\` command appears $n times; a duplicate arm can never run"
done

# `terat` with no question is a shell, and it must start on a machine where no
# agent is installed yet: that shell is where the agent gets installed. The
# prerequisite check used to run first and refuse, so the first run on a fresh
# machine printed "pi is not installed" instead of a prompt. The stand-in shell
# proves it was reached by saying so.
if command -v tmux >/dev/null 2>&1; then
	printf '#!/bin/sh\nprintf "BARE_SHELL_REACHED\\n"\n' >"$D/bareshell"
	chmod +x "$D/bareshell"
	tmux kill-session -t B 2>/dev/null
	# No TERAT_CMD and no agent on this PATH, so anything but the shell path
	# fails; `sleep` keeps the pane alive long enough to read.
	tmux new-session -d -s B -x 100 -y 20 \
		"env -u TERAT_CMD TERAT_SHELL_BIN='$D/bareshell' XDG_CONFIG_HOME='$D/bareh' \
		 PATH='/usr/bin:/bin' sh '$D/terat'; sleep 5"
	i3=0
	while [ $i3 -lt 15 ]; do
		sleep 1
		tmux capture-pane -pt B 2>/dev/null | grep -q 'BARE_SHELL_REACHED' && break
		i3=$((i3 + 1))
	done
	got=$(tmux capture-pane -pt B 2>/dev/null | grep -c 'BARE_SHELL_REACHED')
	tmux kill-session -t B 2>/dev/null
	[ "$got" -gt 0 ] ||
		fail "terat did not start a shell before an agent was installed"
fi
note="$note+bare-shell"

# An agent terat has never heard of must still receive the settings. Before this,
# an unknown name fell out of the config switch with nothing at all and no way to
# tell, so a contributor adding an agent got one that ran and ignored every
# setting. This is the contract an outside contributor relies on.
# The agent has to be a real entry in the table, because TERAT_CMD bypasses the
# agent config switch entirely - using it here would test the escape hatch and
# never reach the fallback. A copy of terat with one extra agent is the honest
# fixture: it is exactly what a contributor's pull request looks like.
cat >/tmp/acpunknown.sh <<'SH'
#!/bin/sh
cat >/dev/null
printf 'URL=%s MODEL=%s KEY=%s\n' "${TERAT_URL:-none}" "${TERAT_MODEL:-none}" "$([ -n "${TERAT_KEY:-}" ] && echo set || echo none)"
SH
chmod +x /tmp/acpunknown.sh
mkdir -p "$D/newagent"
# The three edits a contributor makes, written as awk rather than sed because a
# substitution carrying a newline is not portable sed at all.
awk '
	/^agents=/ { sub(/dsh.$/, "dsh contributed\047"); print; next }
	/^agent_cmd\(\)/ { in_cmd = 1 }
	/^agent_name\(\)/ { in_cmd = 0; in_name = 1 }
	in_cmd && /dsh\) echo/ && !done_cmd {
		print; print "\tcontributed) echo \047/tmp/acpunknown.sh\047 ;;"; done_cmd = 1; next
	}
	in_name && /dsh\) echo/ && !done_name {
		print; print "\tcontributed) echo contributed ;;"; done_name = 1; next
	}
	{ print }
' "$D/terat" >"$D/newagent/terat"
sh -n "$D/newagent/terat" || fail "the contributed-agent fixture does not parse"
grep -q "contributed) echo" "$D/newagent/terat" ||
	fail "the contributed-agent fixture was not built"
printf 'url=http://unknown-host:9/v1\nkey=UNKNOWNKEY\nmodel=unknown/model\n' >"$D/newagent.cfg"
acp_out=$(printf 'q\n' |
	XDG_CONFIG_HOME="$D/nowhere2" TERAT_CONFIG="$D/newagent.cfg" \
	TERAT_THREAD="$D/unknownthread" \
	sh "$D/newagent/terat" contributed -- 2>&1)
case $acp_out in
*'URL=http://unknown-host:9/v1'*) ;;
*) fail "an unknown agent got no endpoint: $acp_out" ;;
esac
case $acp_out in
*'MODEL=unknown/model'*) ;;
*) fail "an unknown agent got no model: $acp_out" ;;
esac
case $acp_out in
*'KEY=set'*) ;;
*) fail "an unknown agent got no key: $acp_out" ;;
esac
note="$note+unknown-agent"

# Queued prompts: while one question is out, the next lines are taken and asked
# in order instead of being lost or blocking the prompt. Answered through a pty
# because the queue lives in zle, and the point is that typing keeps working
# while a run is still out.
if command -v python3 >/dev/null 2>&1; then
cat >/tmp/qstub.sh <<'SH'
#!/bin/sh
sleep 2
printf 'ANSWER_FOR: %s\n' "$*"
SH
chmod +x /tmp/qstub.sh
cat >/tmp/qpty.py <<'PY'
import os, pty, select, sys, time
pid, fd = pty.fork()
if pid == 0:
    os.environ.update({"TERM": "xterm-256color"})
    os.execv("/bin/zsh", ["zsh", "-f", "-i"])
out = b""
def send(s, d=0.1):
    os.write(fd, s.encode()); time.sleep(d)
def drain(t):
    global out
    end = time.time() + t
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.15)
        if r:
            try:
                d = os.read(fd, 65536)
            except OSError:
                break
            if not d:
                break
            out += d
time.sleep(1.0)
send("source " + sys.argv[1] + " 2>/dev/null\n", 0.2)
send("_terat_ask_bin=/tmp/qstub.sh\n", 0.2)
# Ctrl-X i enters the mode without the line changing, which is what the queue
# claims are about. Typing `@@` would fire the mode open immediately and the
# Return after it would then be an empty line -- leaving the mode again.
os.write(fd, b"\x18i"); time.sleep(0.4)
send("ONE\n", 0.4)
send("TWO\n", 0.3)
send("THREE\n", 0.3)
drain(13)
send("\x03", 0.2)
txt = out.decode(errors="replace")
missing = [w for w in ("ONE", "TWO", "THREE") if ("ANSWER_FOR: -- " + w) not in txt]
if missing:
    print("UNANSWERED:" + ",".join(missing))
else:
    print("ALL_ANSWERED")
os.write(fd, b"\x15exit\n")
PY
	qv=$(cd /tmp && python3 /tmp/qpty.py "$D/terat.zsh" 2>&1 | grep -E 'ALL_ANSWERED|UNANSWERED' | head -1)
	case $qv in
	ALL_ANSWERED) ;;
	*) fail "queued questions were not all answered: ${qv:-no verdict}" ;;
	esac
	note="$note+queue"
fi

# The installer. Run against this tree with TERAT_SRC_DIR, so the claims never
# need the network and never install over a real one: HOME is a throwaway.
rm -rf /tmp/ihm && mkdir -p /tmp/ihm
HOME=/tmp/ihm TERAT_SRC_DIR="$D" sh "$D/install.sh" >/tmp/ihm.log 2>&1 ||
	fail "install.sh failed: $(tail -2 /tmp/ihm.log | tr '\n' '|')"
[ -x /tmp/ihm/.local/bin/terat ] || fail "install.sh left no binary"
[ "$(/tmp/ihm/.local/bin/terat --version 2>&1)" = "terat $($D/terat --version | awk '{print $2}')" ] ||
	fail "installed binary does not report its version"
# Ask mode is sourced, not run: it has to be beside the binary and in the rc.
[ -f /tmp/ihm/.local/bin/terat.zsh ] || fail "install.sh left no terat.zsh"
# The Rex half is a third file. Installed or not, the failure is the same kind:
# Cmd+Shift+I silently does nothing because the dofile target is missing.
[ -f /tmp/ihm/.local/bin/terat.lua ] || fail "install.sh left no terat.lua"
grep -q 'rex.action' /tmp/ihm/.local/bin/terat.lua ||
	fail "the installed terat.lua is not the Rex action"
grep -q 'dofile' /tmp/ihm/.local/bin/terat.lua ||
	fail "installed terat.lua does not say how to load it"
grep -qxF "source /tmp/ihm/.local/bin/terat.zsh" /tmp/ihm/.zshrc ||
	fail "install.sh did not add ask mode to .zshrc"
# Running it twice must not add the source line twice.
HOME=/tmp/ihm TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
[ "$(grep -cF 'source /tmp/ihm/.local/bin/terat.zsh' /tmp/ihm/.zshrc)" -eq 1 ] ||
	fail "install.sh duplicated the .zshrc line on a second run"
# Ctrl+Shift+I needs the terminal's help: Ctrl+I is the TAB byte, so a legacy
# terminal cannot report the modifier at all. The installer gives Ghostty a
# distinct sequence, which terat.zsh already binds.
mkdir -p /tmp/ihm/.config/ghostty
printf 'keybind = cmd+k=clear_screen\n' >/tmp/ihm/.config/ghostty/config
HOME=/tmp/ihm TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
grep -qF 'keybind = ctrl+shift+i=text:' /tmp/ihm/.config/ghostty/config ||
	fail "install.sh did not add the ctrl+shift+i keybind"
# A second run must not stack the line, and must not touch other keybinds.
HOME=/tmp/ihm TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
[ "$(grep -cF 'keybind = ctrl+shift+i=text:' /tmp/ihm/.config/ghostty/config)" -eq 1 ] ||
	fail "install.sh duplicated the keybind on a second run"
grep -qF 'cmd+k=clear_screen' /tmp/ihm/.config/ghostty/config ||
	fail "install.sh clobbered another Ghostty keybind"
# A machine with no Ghostty config must be left alone, not given one.
rm -rf /tmp/ihm_nogh && mkdir -p /tmp/ihm_nogh
HOME=/tmp/ihm_nogh TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
[ -e /tmp/ihm_nogh/.config/ghostty/config ] &&
	fail "install.sh invented a Ghostty config where none existed"
# The install has to say that there is no key to set. terat wraps an agent that
# already holds its own credentials, so a run that asked for nothing used to
# look like a run that had not finished. It must also not claim an agent it
# cannot see, and must name the directory it actually installed into.
grep -q 'no key to set' /tmp/ihm.log ||
	fail "install.sh did not say that no key is needed"
grep -q 'agents found:' /tmp/ihm.log ||
	fail "install.sh did not check for an installed agent"
# A sandbox with no agents on PATH must say so rather than invent one.
mkdir -p /tmp/ihm_noagent
PATH=/usr/bin:/bin HOME=/tmp/ihm_noagent TERAT_BIN=/tmp/ihm_noagent/bin \
	TERAT_SRC_DIR="$D" sh "$D/install.sh" >/tmp/ihm_noagent.log 2>&1 ||
	fail "install.sh failed with no agents present"
grep -q 'no agent found' /tmp/ihm_noagent.log ||
	fail "install.sh claimed an agent on a machine with none"
grep -q 'no key to set' /tmp/ihm_noagent.log &&
	fail "install.sh said no key is set while also saying no agent was found"
# The PATH hint must name the directory that was actually installed into. It
# used to hardcode ~/.local/bin, so with TERAT_BIN set the advice did not work.
# Asserting the right line is present, not just that the wrong one is absent:
# the absent-check alone passed while the hint was wrong.
grep -qF 'export PATH="$HOME/bin:$PATH"' /tmp/ihm_noagent.log ||
	fail "install.sh did not name the real install dir in its PATH hint; log was [$(grep -A1 'not on PATH' /tmp/ihm_noagent.log | tr '\n' '|')]"
grep -qF 'export PATH="$HOME/.local/bin:$PATH"' /tmp/ihm_noagent.log &&
	fail "install.sh printed the default bindir instead of the one it used"
# The gate: one url/key/model, translated into each agent's own native form. This
# is the reason a multi-agent experiment is bearable, and it is only true if the
# translation actually reaches the agent. Each stand-in prints what its real
# counterpart would read, and the two forms that differ most are checked: claude
# takes environment variables, dsh takes a generated config file.
cat >/tmp/gateprobe.sh <<'SH'
#!/bin/sh
cat >/dev/null
printf 'ABU=%s AK=%s GBU=%s GK=%s TK=%s DSHP=%s\n' \
	"${ANTHROPIC_BASE_URL:-}" "${ANTHROPIC_API_KEY:-}" \
	"${GROK_BASE_URL:-}" "${GROK_API_KEY:-}" "${TERAT_KEY:-}" \
	"${DSH_HOME:+set}"
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"gate"}]}}\n'
SH
chmod +x /tmp/gateprobe.sh
for _gc in /tmp/gateprobe.sh; do
	cp "$_gc" /tmp/gatebin_claude; cp "$_gc" /tmp/gatebin_grok
	cp "$_gc" /tmp/gatebin_pi; cp "$_gc" /tmp/gatebin_codex
	cp "$_gc" /tmp/gatebin_opencode; cp "$_gc" /tmp/gatebin_dsh
done
chmod +x /tmp/gatebin_claude /tmp/gatebin_grok /tmp/gatebin_pi \
	/tmp/gatebin_codex /tmp/gatebin_opencode /tmp/gatebin_dsh
mkdir -p /tmp/gatebin && for _ga in claude grok pi codex opencode dsh; do
	cp "/tmp/gatebin_$_ga" "/tmp/gatebin/$_ga"
done
chmod +x /tmp/gatebin/*
# One config, two very different agents.
gout=$(cd /tmp && PATH="/tmp/gatebin:$PATH" XDG_CONFIG_HOME="$D/gatehome" \
	TERAT_CONFIG="$D/gatehome/terat/settings" sh -c '
	mkdir -p "${TERAT_CONFIG%/*}"
	printf "url=https://router.example/v1\nkey=sk-gate\nmodel=m/x\n" >"$TERAT_CONFIG"
	PATH="/tmp/gatebin:$PATH" TERAT_CONFIG="$TERAT_CONFIG" sh '"$D"'/terat claude q </dev/null 2>&1
' 2>&1)
case $gout in
*'ABU=https://router.example'*'AK=sk-gate'*) ;;
*) fail "claude did not receive the endpoint as ANTHROPIC_BASE_URL/API_KEY: $gout" ;;
esac
gout=$(cd /tmp && PATH="/tmp/gatebin:$PATH" TERAT_CONFIG="$D/gatehome/terat/settings" \
	sh "$D/terat" dsh q </dev/null 2>&1)
case $gout in
*'TK=sk-gate'*'DSHP=set'*) ;;
*) fail "dsh did not receive the key as TERAT_KEY in a generated DSH_HOME: $gout" ;;
esac
note="$note+install+keybind+message+gate"

# Uninstall has to be a real inverse, and safe to run twice. The grep inside it
# exits 1 when it removes the only matching line, which is success, not failure.
HOME=/tmp/ihm sh "$D/install.sh" --uninstall >/dev/null 2>&1 ||
	fail "install.sh --uninstall failed"
[ -e /tmp/ihm/.local/bin/terat ] && fail "uninstall left the binary"
[ -e /tmp/ihm/.local/bin/terat.zsh ] && fail "uninstall left terat.zsh"
[ -e /tmp/ihm/.local/bin/terat.lua ] && fail "uninstall left terat.lua"
# Tracing is on by default, and the tracer is a separate file the engine looks for
# beside itself. Leaving it out of the install made every configured machine print
# "tracing is on but terat-trace.awk is not beside ..." after the answer, so the
# install has to put it there and the uninstall has to take it away again.
[ -e /tmp/ihm/.local/bin/terat-trace.awk ] &&
	fail "uninstall left terat-trace.awk"
grep -qF 'terat.zsh' /tmp/ihm/.zshrc && fail "uninstall left the .zshrc line"
grep -qF 'ctrl+shift+i' /tmp/ihm/.config/ghostty/config &&
	fail "uninstall left the ctrl+shift+i keybind"
grep -qF 'cmd+k=clear_screen' /tmp/ihm/.config/ghostty/config ||
	fail "uninstall clobbered another Ghostty keybind"
HOME=/tmp/ihm sh "$D/install.sh" --uninstall >/dev/null 2>&1 ||
	fail "install.sh --uninstall is not safe to run twice"
HOME=/tmp/ihm TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
HOME=/tmp/ihm sh -c "$(cat "$D/install.sh")" --uninstall >/dev/null 2>&1 ||
	fail "install.sh --uninstall failed in the documented sh -c form"
[ -e /tmp/ihm/.local/bin/terat ] &&
	fail "sh -c ... --uninstall left the binary: the flag arrives in \$0, not \$1"
note="$note+uninstall"

# A fresh install must carry the tracer, or the first question on a machine with
# an endpoint prints a warning about a file the installer forgot. This is the
# direction that was broken: the tracer was in the repo and never in the install,
# so the suite saw it beside the checkout and every real install did not.
#
# The directory is removed first, because this claim was written with a stale
# /tmp/ihm in place and passed while the installer did not ship the file at all.
# A claim that reads leftover state from an earlier run proves nothing.
rm -rf /tmp/ihm && mkdir -p /tmp/ihm
HOME=/tmp/ihm TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
[ -s /tmp/ihm/.local/bin/terat-trace.awk ] ||
	fail "install.sh did not install terat-trace.awk, so tracing cannot send"
note="$note+tracer-installed"

# The installer draws the rat. Two claims, because either one alone is satisfied
# by the wrong behaviour: the art has to be in the script at all, and it has to
# be behind a terminal test, so a piped install stays greppable and a CI log does
# not get a rodent in the middle of it.
grep -qF '(\_/)' "$D/install.sh" ||
	fail "the installer lost its rat"
grep -qF '[ -t 1 ] || return 0' "$D/install.sh" ||
	fail "the installer draws the rat even when piped, so scripts break"
note="$note+installer-rat"

# A download that is not terat must be refused, not installed and not left
# looking installed. A 404 body is the realistic case: curl -f hides most, a
# captive portal or a moved branch does not.
rm -rf /tmp/ihbad && mkdir -p /tmp/ihbad
printf 'Not Found\n' >/tmp/ihbad/terat
printf 'Not Found\n' >/tmp/ihbad/terat.zsh
rm -rf /tmp/ihm2 && mkdir -p /tmp/ihm2
if HOME=/tmp/ihm2 TERAT_SRC_DIR=/tmp/ihbad sh "$D/install.sh" >/dev/null 2>&1; then
	fail "install.sh installed a download that was not terat"
fi
[ -e /tmp/ihm2/.local/bin/terat ] && fail "a refused download left a binary behind"
note="$note+install-refuse"

echo "  note=$note"
echo RESULT=PASS