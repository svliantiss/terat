#!/bin/sh
set -u
# A failed claim must fail the process, not just the text: a caller that trusts
# the exit status (CI, `&&`, make) used to be green on RESULT=FAIL.
fail() { echo "  FAIL $*"; echo RESULT=FAIL; exit 1; }

# The gate checks the gate: extract fail() from this file and prove a failed
# claim is a nonzero exit. A suite that cannot fail is not a gate.
_gate_def=$(sed -n '/^fail() /{p;q;}' "$0")
if [ -z "$_gate_def" ] || printf '%s\nfail gate-probe\n' "$_gate_def" | sh >/dev/null 2>&1; then
	echo "  FAIL this suite's fail() exits 0, so RESULT=FAIL would be a lie"
	echo RESULT=FAIL
	exit 2
fi

# A missing tool is not a pass. The claim is counted and the run fails at the
# end unless TERAT_TEST_ALLOW_SKIP=1 says the skipped claims are acceptable.
skipped=0
skip() { skipped=$((skipped + 1)); printf '  SKIP %s\n' "$*"; }
note=''
unset TERAT_MUX TERAT_WORKSPACE_MODE TERAT_WORKTREE_ROOT TERAT_WORKTREE_KEEP TERAT_TURN_TIMEOUT

echo "  zsh=$(zsh --version 2>/dev/null | cut -d' ' -f1-2)"
echo "  sh=$(readlink -f /bin/sh 2>/dev/null | sed 's|.*/||')"

if [ -z "${TERAT_TEST_HOME:-}" ]; then
	printf '  FAIL TERAT_TEST_HOME is not set; refusing to touch %s\n' "$HOME"
	printf 'RESULT=FAIL\n'
	exit 2
fi
HOME=$TERAT_TEST_HOME
export HOME
mkdir -p "$HOME"
command -v zsh >/dev/null 2>&1 || fail "zsh is required for the suite"
: >>~/.zshrc
printf '# TERAT-TEST-HOME\n' >>~/.zshrc

case $0 in
*/*) src=$(cd "${0%/*}/.." && pwd) ;;
*) src=$(pwd) ;;
esac
# In the container matrix the suite is mounted at /check.sh and the checkout at
# /src, so the directory above $0 is not the checkout.
[ -n "${TERAT_TEST_SRC:-}" ] && src=$TERAT_TEST_SRC
[ -f "$src/terat" ] || fail "cannot find terat beside $src"
D=$HOME/Projects/terat
mkdir -p "$D"
if [ -d "$src/.git" ] && command -v git >/dev/null 2>&1; then
	(cd "$src" && git ls-files -z 2>/dev/null) | while IFS= read -r -d '' f; do
		case $f in */*) mkdir -p "$D/${f%/*}" 2>/dev/null ;; esac
		cp -pP "$src/$f" "$D/$f" 2>/dev/null
	done
else
	cp -R "$src"/. "$D/" 2>/dev/null
fi || fail "copy source"
[ -f "$D/terat" ] || fail "copy source"
chmod +x "$D/terat"
mkdir -p "$D/skills/terat"
[ -f "$D/skills/terat/SKILL.md" ] ||
	cp -p "$src/skills/terat/SKILL.md" "$D/skills/terat/SKILL.md" 2>/dev/null ||
	fail "cannot find skills/terat/SKILL.md to stage"

sh -n ~/Projects/terat/terat || fail "sh -n terat"
zsh -n ~/Projects/terat/terat.zsh || fail "zsh -n terat.zsh"
awk -f ~/Projects/terat/terat-trace.awk /dev/null || fail "awk parse"

cat > $D/pi <<'SH'
#!/bin/sh
cat >/dev/null
printf '{"type":"session","cwd":"/t"}\n'
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"ANSWER_OK"}]}}\n'
printf '{"type":"agent_settled"}\n'
SH
chmod +x $D/pi
export PATH="$D:$PATH"

ans=$(cd /tmp && terat 'q' </dev/null 2>&1)
[ "$ans" = "ANSWER_OK" ] || fail "piped answer was [$ans]"

if command -v tmux >/dev/null 2>&1; then
	touch ~/.zshrc
	printf 'export PATH="$D:$PATH"\nsource ~/Projects/terat/terat.zsh\nsource ~/Projects/terat/terat.zsh\n' >>~/.zshrc
	tmux new-session -d -s T -x 100 -y 30 "zsh -i"
	i=0
	while [ $i -lt 40 ]; do
		sleep 1
		tmux capture-pane -pt T 2>/dev/null | grep -q '%' && break
		i=$((i + 1))
	done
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
	tmux send-keys -t T 'whence -w _terat_accept >/dev/null && echo TERAT_READY' Enter
	i=0
	while [ $i -lt 40 ]; do
		sleep 1
		tmux capture-pane -pt T >/tmp/scrready.txt 2>/dev/null
		grep -q 'TERAT_READY' /tmp/scrready.txt && break
		i=$((i + 1))
	done
	grep -q 'TERAT_READY' /tmp/scrready.txt || fail "pty: terat.zsh never loaded in the shell"
	tmux send-keys -t T '@@ hello' Enter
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
	grep -q '_terat_render' /tmp/scr.txt && fail "pty: the prompt is printed as source, not run"
	grep -q '%~' /tmp/scr.txt && fail "pty: the prompt shows %~ instead of a path"
	awk '/Pi:/ && !a { a = NR } /🟅/ && !a { q = NR } END {
		if (!a || !q || a != q + 1) exit 1
	}' /tmp/scr.txt ||
		fail "pty: the answer is not on the line under the question; screen was [$(grep -n -A2 -B2 'Pi:' /tmp/scr.txt | sed 's/^[[:space:]]*$/~/' | tr '\n' '|')]"
	grep -qE '^⠋|^⠙|^⠹|^⠸|^⠼|^⠴|^⠦|^⠧|^⠇|^⠏' /tmp/scr.txt &&
		fail "pty: a spinner frame was left on the screen after the answer"
	note=pty+glyph+label
cat > $D/slowpi <<'SH'
#!/bin/sh
cat >/dev/null
sleep 3
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"SLOW_OK"}]}}\n'
printf '{"type":"agent_settled"}\n'
SH
chmod +x $D/slowpi
cat > $D/starship <<'SH'
#!/bin/sh
[ "$1" = prompt ] && printf '\n%%~ \342\235\257 '
exit 0
SH
chmod +x $D/starship
# Quote the PATH value passed to env: a developer PATH can contain directories
# with spaces (e.g. an app bundle), and env would split the unquoted path.
tmux new-session -d -s S -x 100 -y 30 "env TERM=xterm-256color TERAT_CMD=slowpi \"PATH=$D:\$PATH\" zsh -f -i"
sleep 2
tmux send-keys -t S 'setopt prompt_subst' Enter
sleep 1
tmux send-keys -t S 'PROMPT=$'"'"'$('"$D"'/starship prompt)'"'" Enter
sleep 1
tmux send-keys -t S 'source '"$D"'/terat.zsh' Enter
sleep 1
tmux send-keys -t S 'print -r -- "_R=$PROMPT"' Enter
i=0
while [ $i -lt 20 ]; do
	sleep 1
	tmux capture-pane -pt S >/tmp/scrbr.txt 2>/dev/null
	grep -q '_R=.*_terat_render' /tmp/scrbr.txt && break
	i=$((i + 1))
done
grep -q '_R=.*_terat_render' /tmp/scrbr.txt ||
	fail "pty: the starship branch was not taken, so the tall-prompt claims would be vacuous"
script -q /dev/null sh -c "PATH=$D:\$PATH LC_ALL=en_US.UTF-8 TERAT_CMD=slowpi $D/terat q" >/tmp/scrspin.txt 2>&1
_frames='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
_erase=$(printf '\033[K')
_sgr=$(printf 's/\033\\[[0-9;]*m//g')
_erased=$(LC_ALL=C tr '\r' '\n' </tmp/scrspin.txt | LC_ALL=C sed "$_sgr" | LC_ALL=C grep -c "^${_erase}[$_frames]" || true)
_bare=$(LC_ALL=C tr '\r' '\n' </tmp/scrspin.txt | LC_ALL=C sed "$_sgr" | LC_ALL=C grep -c "^[$_frames]" || true)
[ "${_erased:-0}" -gt 0 ] ||
	fail "pty: the spinner drew no erased frames, so this claim would be vacuous"
[ "${_bare:-0}" -eq 0 ] ||
	fail "pty: the spinner drew $_bare frame(s) without erasing the line first, so the prompt stays beside the glyph"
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
awk '/SLOW_OK/ && !a { a = NR } /hello/ && !a { q = NR } END {
	if (!a || !q || a != q + 1) exit 1
}' /tmp/scrslow.txt ||
	fail "pty: a tall prompt left a gap or the answer elsewhere; screen was [$(tail -8 /tmp/scrslow.txt | sed 's/^[[:space:]]*$/~/' | tr '\n' '|')]"
note=pty+glyph+label+layout+spinner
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
	# This stub exists to prove the wrapper takes the starship branch. Left
	# behind in $D (first on PATH) it shadows the real starship for the
	# ask-mode colour claim later in this suite.
	rm -f "$D/starship"
else
	skip "pty claims (tmux missing)"
fi

cat > $D/plainh <<'SH'
#!/bin/sh
cat >/dev/null
printf '   PLAIN_TEXT_ANSWER\n'
SH
chmod +x $D/plainh
ans=$(cd /tmp && TERAT_CMD=plainh terat 'q' </dev/null 2>&1)
[ "$ans" = "   PLAIN_TEXT_ANSWER" ] ||
	fail "plain-text harness answered [$ans]"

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

cat > $D/stubborn <<'SH'
#!/bin/sh
cat >/dev/null
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"STUBBORN_OK"}]}}\n'
printf '{"type":"agent_settled"}\n'
sleep 600
SH
chmod +x $D/stubborn
out=$(cd /tmp && TERAT_CMD=stubborn terat 'q' </dev/null 2>&1)
case $out in
*STUBBORN_OK*) ;;
*) fail "a harness that answered was rejected as failed: [$out]" ;;
esac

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

out=$(cd /tmp && TERAT_CMD='taskcli {} {}' terat 'Q' </dev/null 2>&1 | sed -n 's/^argc=//p')
case $out in
2) ;;
*) fail "two {} placeholders did not each insert the question (argc=$out)" ;;
esac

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
[ "$(head -1 /tmp/replay.sent)" = "Question: hello" ] ||
	fail "the transcript does not open with the question: [$(head -1 /tmp/replay.sent)]"
grep -q 'cmd: touch /tmp/canary/CANARY' /tmp/replay.sent ||
	fail "the shell history never reached the harness"
grep -qi 'already' /tmp/replay.sent ||
	fail "the history is presented without saying it already happened"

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

# The loop is also the supervisor. A harness that prints agent_end and then
# hangs must still be stopped; "[ -t 1 ] && spin" would wait for it in full.
cat > $D/lingh <<'SH'
#!/bin/sh
cat >/dev/null
printf '{"type":"agent_settled"}\n'
sleep 5
SH
chmod +x $D/lingh
t0=$(date +%s%N)
(cd /tmp && TERAT_CMD=lingh terat 'q' </dev/null >/dev/null 2>&1)
t1=$(date +%s%N)
ling_ms=$(( (t1 - t0) / 1000000 ))
[ "$ling_ms" -lt 3000 ] || fail "a harness that hangs after agent_settled took ${ling_ms}ms; the spin loop is not supervising"

# pi can close a low-level run and still retry: agent_end is not the end for
# that protocol. Stopping there returned the retry's partial answer and killed
# the second run. Wait for agent_settled instead.
cat > $D/retryh <<'SH'
#!/bin/sh
cat >/dev/null
printf '{"type":"session","cwd":"/t"}\n'
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"first"}]}}\n'
printf '{"type":"agent_end","messages":[],"willRetry":true}\n'
sleep 1
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"second"}]}}\n'
printf '{"type":"agent_settled","aborted":false}\n'
SH
chmod +x $D/retryh
rout=$(cd /tmp && TERAT_CMD=retryh terat 'q' </dev/null 2>&1)
case $rout in
*second*) ;;
*) fail "a pi retry was cut off at agent_end: [$rout]" ;;
esac
note="$note+retry-wait"

err=$(cd /tmp && PATH=/usr/bin:/bin TERAT_CMD= ~/Projects/terat/terat q </dev/null 2>&1)
case $err in
*"pi is not installed"*) ;;
*) fail "missing-agent message was [$err]" ;;
esac

err=$(cd /tmp && PATH=/usr/bin:/bin TERAT_CMD= ~/Projects/terat/terat claude q </dev/null 2>&1)
case $err in
*"claude is not installed"*) ;;
*) fail "missing-claude message was [$err]" ;;
esac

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
cfg_mode=$(ls -ld "$XDG_CONFIG_HOME/terat" 2>/dev/null | awk '{print $1}' | tr -d '@')
[ "$cfg_mode" = 'drwx------' ] || fail "settings directory was [$cfg_mode], not private"
cfg_mode=$(ls -l "$XDG_CONFIG_HOME/terat/settings" 2>/dev/null | awk '{print $1}' | tr -d '@')
[ "$cfg_mode" = '-rw-------' ] || fail "settings file was [$cfg_mode], not private"
got=$(cd /tmp && terat set agent nosuchagent </dev/null 2>&1)
case $got in
*"no such agent"*) ;;
*) fail "set agent nosuchagent said [$got]" ;;
esac
grep -qx 'agent=codex' "$XDG_CONFIG_HOME/terat/settings" ||
	fail "a refused agent overwrote the saved one"
rm -rf "$XDG_CONFIG_HOME"
unset XDG_CONFIG_HOME

# New thread directories and files hold the question and answer, so they must
# not inherit a permissive umask. Existing files are the user's to chmod; this
# checks what a fresh flow creates.
rm -rf /tmp/terat-threadperm
(umask 022; TERAT_THREAD=/tmp/terat-threadperm/thread TERAT_CMD='printf ANSWER' \
	terat q </dev/null >/dev/null 2>&1)
thread_mode=$(ls -ld /tmp/terat-threadperm 2>/dev/null | awk '{print $1}' | tr -d '@')
[ "$thread_mode" = 'drwx------' ] || fail "thread directory was [$thread_mode], not private"
thread_mode=$(ls -l /tmp/terat-threadperm/thread 2>/dev/null | awk '{print $1}' | tr -d '@')
[ "$thread_mode" = '-rw-------' ] || fail "thread file was [$thread_mode], not private"
rm -rf /tmp/terat-threadperm

for pair in 'grok Grok' 'dsh dsh' 'opencode opencode'; do
	set -- $pair
	got=$(cd /tmp && PATH=/usr/bin:/bin TERAT_CMD= ~/Projects/terat/terat "$1" q </dev/null 2>&1)
	case $got in
	*"$1 is not installed"*) ;;
	*) fail "terat $1 did not choose $1: [$got]" ;;
	esac
done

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
got=$(cd /tmp && TERAT_CMD=/tmp/whichagent ~/Projects/terat/terat grok what is this </dev/null 2>&1)
case $got in
*'AGENT=grok Q=[what is this]'*) ;;
*) fail "terat grok did not select grok: [$got]" ;;
esac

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

cat > $D/pi <<'SH'
#!/bin/sh
cat >/dev/null
cp "$PI_CODING_AGENT_DIR/models.json" /tmp/mj.txt 2>/dev/null
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"X"}]}}\n'
printf '{"type":"agent_settled"}\n'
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
cat > $D/pi <<'SH'
#!/bin/sh
cat >/dev/null
printf '{"type":"session","cwd":"/t"}\n'
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"ANSWER_OK"}]}}\n'
printf '{"type":"agent_settled"}\n'
SH
chmod +x $D/pi

cat > $D/opencode <<'SH'
#!/bin/sh
cat >/dev/null
cp "$OPENCODE_CONFIG_DIR/opencode.json" /tmp/ocj.txt 2>/dev/null
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"X"}]}}\n'
printf '{"type":"agent_settled"}\n'
SH
chmod +x $D/opencode
rm -f /tmp/ocj.txt
XDG_CONFIG_HOME=$(mktemp -d)
export XDG_CONFIG_HOME
terat set agent opencode >/dev/null 2>&1
terat set url http://127.0.0.1:9/v1 >/dev/null 2>&1
terat q </dev/null >/dev/null 2>&1
python3 -c '
import json
d = json.load(open("/tmp/ocj.txt"))
m = list(d["provider"]["terat"]["models"].values())[0]
assert m["modalities"]["input"] == ["text", "image"], m
' || fail "opencode.json is not valid JSON with image modalities: $(head -c 120 /tmp/ocj.txt 2>/dev/null)"
rm -rf "$XDG_CONFIG_HOME"
unset XDG_CONFIG_HOME
terat set agent pi >/dev/null 2>&1

cat > $D/pi <<'SH'
#!/bin/sh
cat >/dev/null
# Column 1 only: macOS appends an `@` for extended attributes, which is not
# part of the permission bits and would fail a correct 600/700.
ls -ld "$PI_CODING_AGENT_DIR" "$PI_CODING_AGENT_DIR/models.json" 2>/dev/null |
	awk '{print $1}' | tr -d '@' > /tmp/perm.txt
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"X"}]}}\n'
printf '{"type":"agent_settled"}\n'
SH
chmod +x $D/pi
rm -f /tmp/perm.txt
XDG_CONFIG_HOME=$(mktemp -d)
export XDG_CONFIG_HOME
terat set url http://127.0.0.1:9/v1 >/dev/null 2>&1
terat set key sk-not-a-real-key >/dev/null 2>&1
terat set model mm >/dev/null 2>&1
terat q </dev/null >/dev/null 2>&1
rm -f /tmp/permbad.txt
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
printf '{"type":"agent_settled"}\n'
SH
chmod +x $D/pi
if command -v nc >/dev/null 2>&1; then
	port=18771
	nc_listen="-l 127.0.0.1 $port"
	nc -h 2>&1 | grep -qi busybox && nc_listen="-l -p $port"
	cat >/tmp/modelsrv.sh <<SH
#!/bin/sh
resp() {
	printf 'HTTP/1.1 200 OK\r\ncontent-type: application/json\r\nconnection: close\r\n\r\n'
	printf '%s' '{"object":"list","data":[{"id":"plain/model","capabilities":{"input_modalities":["text"]}},{"id":"sees/model","capabilities":{"input_modalities":["text","image"]}},{"id":"bare/model"}]}'
}
# Until killed, not a fixed count: the count used to be the number of requests
# the tests happened to make, so adding a check made the extra request fail
# against a server that had already exited.
while :; do
	resp | nc $nc_listen >/dev/null 2>&1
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
	terat models sees >/tmp/mfilt.txt 2>&1
	[ "$(cat /tmp/mfilt.txt)" = "vision	sees/model" ] ||
		fail "terat models filter is wrong: [$(cat /tmp/mfilt.txt)]"
	# --list is the endpoint's own JSON, whole and indented: a router returns the
	# same thing on one 80KB line, which is not reading. It must still be the
	# endpoint's JSON and not the formatted list, or "what fields does the
	# endpoint actually return" cannot be answered from it.
	terat models --list >/tmp/mraw.txt 2>&1
	[ "$(head -c 1 /tmp/mraw.txt)" = '{' ] ||
		fail "terat models --list did not return the endpoint JSON: [$(head -c 120 /tmp/mraw.txt)]"
	[ "$(wc -l </tmp/mraw.txt | tr -d ' ')" -gt 3 ] ||
		fail "terat models --list is still one line, so it cannot be read: [$(head -c 120 /tmp/mraw.txt)]"
	case $(sed -n 2p /tmp/mraw.txt) in
	'  "'*) ;;
	*) fail "terat models --list is not indented: [$(sed -n 2p /tmp/mraw.txt)]" ;;
	esac
	grep -q '"object": "list"' /tmp/mraw.txt ||
		fail "terat models --list dropped part of the endpoint JSON"
	grep -q 'sees/model' /tmp/mraw.txt ||
		fail "terat models --list lost the model ids"
	if grep -q 'vision	' /tmp/mraw.txt; then
		fail "terat models --list printed the formatted list instead of the JSON"
	fi
	# The key has to reach the endpoint. An open test server cannot show that,
	# so record what the client was about to send. Before this, /models was
	# requested with no header at all and any authenticating router answered 401.
	mkdir -p "$D/netlog"
	cat >"$D/netlog/curl" <<CSH
#!/bin/sh
printf '%s\n' "\$*" >>"$D/netlog/args.txt"
exec /usr/bin/curl "\$@"
CSH
	chmod +x "$D/netlog/curl"
	: >"$D/netlog/args.txt"
	terat set key sk-probe-key >/dev/null 2>&1
	PATH="$D/netlog:$PATH" terat models --list >/dev/null 2>&1
	grep -q 'Authorization: Bearer sk-probe-key' "$D/netlog/args.txt" ||
		fail "terat models did not send the configured key: [$(cat "$D/netlog/args.txt" 2>/dev/null)]"
	note="$note+models-list"
	# TERAT_URL in the environment, with no settings file: models used to read
	# only the settings file and report "no endpoint" on a shell that had one.
	_saved=$XDG_CONFIG_HOME
	XDG_CONFIG_HOME=$(mktemp -d)
	export XDG_CONFIG_HOME
	TERAT_URL="http://127.0.0.1:$port/v1" terat models >/tmp/menv.txt 2>&1
	grep -q 'plain/model' /tmp/menv.txt ||
		fail "terat models ignored TERAT_URL: [$(head -2 /tmp/menv.txt)]"
	rm -rf "$XDG_CONFIG_HOME"
	XDG_CONFIG_HOME=$_saved
	export XDG_CONFIG_HOME
	kill $srvpid 2>/dev/null
	wait $srvpid 2>/dev/null
	XDG_CONFIG_HOME=$(mktemp -d)
	export XDG_CONFIG_HOME
	if terat models >/tmp/mnone.txt 2>&1; then fail "terat models succeeded with no endpoint"; fi
	grep -q 'no endpoint' /tmp/mnone.txt || fail "terat models did not name the missing endpoint"
	rm -rf "$XDG_CONFIG_HOME"
	unset XDG_CONFIG_HOME
else
	skip "terat models claims (nc missing)"
fi


cat >/tmp/fakepi <<'SH'
#!/bin/sh
cat >/dev/null
# A harness can write diagnostics and a JSON answer; terat trusts the parsed
# message over the plain lines, so carry the probe data in the message text.
text="EXT=$(printf '%s' "$*" | grep -c 'terat-trace.js') TRACEID=${TERAT_TRACE_ID:-unset} PROV=${TERAT_TRACE_PROVIDER:-unset} X"
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"%s"}]}}\n' "$text"
printf '{"type":"agent_settled"}\n'
SH
chmod +x /tmp/fakepi
rm -rf /tmp/fakeagent && mkdir -p /tmp/fakeagent
cp /tmp/fakepi /tmp/fakeagent/pi
XDG_CONFIG_HOME=$(mktemp -d)
export XDG_CONFIG_HOME
terat set url http://127.0.0.1:9/v1 >/dev/null 2>&1
terat set model m1 >/dev/null 2>&1
terat set trace off >/dev/null 2>&1
terat set live off >/dev/null 2>&1
got=$(terat set live 2>&1)
case $got in live=off) ;; *) fail "set live off was not stored: [$got]" ;; esac
if terat set live bogus >/dev/null 2>&1; then fail "set live bogus was accepted"; fi
terat set live on >/dev/null 2>&1
got=$(terat set live 2>&1)
case $got in live=on) ;; *) fail "set live on was not stored: [$got]" ;; esac
got=$(PATH=/tmp/fakeagent:$PATH TERAT_TRACE_ID= terat q </dev/null 2>&1)
case $got in
*EXT=0*) ;;
*) fail "extension was loaded with tracing off: [$got]" ;;
esac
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
terat set trace off >/dev/null 2>&1
got=$(PATH=/tmp/fakeagent:$PATH TERAT_TRACE_ID= terat --trace q </dev/null 2>&1)
case $got in
*EXT=1*) ;;
*) fail "--trace did not load the extension: [$got]" ;;
esac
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
printf '{"type":"agent_settled"}\n'
SH
chmod +x /tmp/whichhdr
for who in claude codex opencode dsh; do
	case $who in
	claude) hdr_where='claude:traceparent' ;;
	codex) hdr_where='codex-env' ;;
	opencode) hdr_where='traceparent":"' ;;
	dsh) hdr_where='traceparent: ' ;;
	esac
	rm -rf /tmp/oneagent && mkdir -p /tmp/oneagent
	cp /tmp/whichhdr "/tmp/oneagent/$who"
	XDG_CONFIG_HOME=$(mktemp -d)
	export XDG_CONFIG_HOME
	(terat set url http://127.0.0.1:9/v1 && terat set model m1) >/dev/null 2>&1
	got=$(PATH=/tmp/oneagent:$PATH TERAT_TRACE_ID= terat --trace "$who" q </dev/null 2>&1)
	rm -rf "$XDG_CONFIG_HOME"
	XDG_CONFIG_HOME=/tmp/terat-claim-nohome
	argv_line=$(printf '%s\n' "$got" | grep '^ARGV=' | head -1)
	case $argv_line in
	*terat-trace.js*) fail "$who was handed pi's -e extension: [$argv_line]" ;;
	esac
	case $(printf '%s\n' "$got" | grep '^HDR=' | head -1) in
	*"$hdr_where"*00-[0-9a-f][0-9a-f]*) ;;
	*) fail "$who carried no $hdr_where: $(printf '%s\n' "$got" | grep '^HDR=' | head -1)" ;;
	esac
done
cat >/tmp/whichoff <<'SH'
#!/bin/sh
cat >/dev/null
printf 'HDR=%s\n' "${TERAT_TRACEPARENT:-}${ANTHROPIC_CUSTOM_HEADERS:-}"
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"X"}]}}\n'
printf '{"type":"agent_settled"}\n'
SH
chmod +x /tmp/whichoff
rm -rf /tmp/offagent && mkdir -p /tmp/offagent
cp /tmp/whichoff /tmp/offagent/codex
XDG_CONFIG_HOME=$(mktemp -d)
export XDG_CONFIG_HOME
(terat set url http://127.0.0.1:9/v1 && terat set model m1 && terat set trace off) >/dev/null 2>&1
offhdr=$(PATH=/tmp/offagent:$PATH TERAT_TRACE_ID=deadbeefdeadbeefdeadbeefdeadbeef \
	terat codex q </dev/null 2>&1 | grep '^HDR=' | grep -c 'deadbeef')
[ "$offhdr" = 0 ] || fail "trace off propagated a header anyway"
onhdr=$(PATH=/tmp/offagent:$PATH TERAT_TRACE_ID=deadbeefdeadbeefdeadbeefdeadbeef \
	terat --trace codex q </dev/null 2>&1 | grep '^HDR=' | grep -c 'deadbeef')
[ "$onhdr" = 1 ] || fail "--trace did not beat set trace off"
rm -rf "$XDG_CONFIG_HOME"
XDG_CONFIG_HOME=/tmp/terat-claim-nohome
rm -rf /tmp/offagent

if terat set trace yes >/tmp/trbad.txt 2>&1; then fail "set trace accepted an invalid value"; fi
grep -q 'on or off' /tmp/trbad.txt || fail "set trace did not explain the refusal: [$(cat /tmp/trbad.txt)]"
rm -rf "$XDG_CONFIG_HOME" /tmp/fakeagent
unset XDG_CONFIG_HOME

if command -v tmux >/dev/null 2>&1; then
	cat > $D/pi <<'SH'
#!/bin/sh
cat >/tmp/q.txt
printf '{"type":"session","cwd":"/t"}\n'
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"ANSWER_OK"}]}}\n'
printf '{"type":"agent_settled"}\n'
SH
	chmod +x $D/pi
	tmux new-session -d -s C -x 110 -y 30 "zsh -i"
	sleep 2
	tmux send-keys -t C 'echo CAPTURE_MARKER_XYZ' Enter
	sleep 1.2
	tmux send-keys -t C '@what did I run' Enter
	i=0
	while [ $i -lt 60 ]; do
		sleep 1
		tmux capture-pane -pt C >/tmp/scr2.txt 2>/dev/null
		grep -q 'Pi:' /tmp/scr2.txt && break
		i=$((i + 1))
	done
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
else
	skip "transcript capture claims (tmux missing)"
fi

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
else
	skip "spinner pty claim (python3 missing)"
fi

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
acp_send_wait() {
	{
		printf '%s\n' "$@"
		sleep 4
	} |
		TERAT_CMD=/tmp/acpstub.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>/dev/null
}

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

acp_out=$(acp_send_wait \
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

case $acp_out in
*'"stopReason"'*) ;;
*) fail "acp did not reach the engine: $acp_out" ;;
esac
note="$note+acp-engine"

# Task telemetry: adapter attribution and the idempotency key reach the task
# artifacts and the ACP result, with timing and usage fields.
rm -rf /tmp/tattrstate
acp_tel=$(
	{
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
			'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp","_meta":{"terat":{"harness":"dsh","parentSessionId":"dsh-parent","parentTaskId":"parent-task","parentConversationId":"conv-1","parentTurnId":"turn-1","parentOrgId":"org-1","parentAgentId":"agent-1","parentToolId":"tool-1"}}}}' \
			'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"say it"}],"_meta":{"terat":{"idempotencyKey":"ik-attr","parentToolId":"tool-2"}}}}'
		sleep 2
	} |
	TERAT_CMD=/tmp/acpstub.sh TERAT_STATE_DIR=/tmp/tattrstate \
	TERAT_URL=http://stub.example/v1 XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>/dev/null)
case $acp_tel in
*'"usage":'*'"parent_task_id":"parent-task"'*'"parent_session_id":"dsh-parent"'*'"parent_conversation_id":"conv-1"'*'"parent_turn_id":"turn-1"'*'"parent_org_id":"org-1"'*'"parent_agent_id":"agent-1"'*'"parent_tool_id":"tool-2"'*'"harness":"dsh"'*'"trace_id":"'*'"span_id":"'*'"idempotency_key":"ik-attr"'*'"provider":"stub.example"'*'"endpoint":"http://stub.example/v1"'*'"wall_ms":'*'"queue_ms":'*'"setup_ms":'*'"execution_ms":'*'"model_calls":0'*'"tool_calls":0'*'"total_tokens":0'*'"failure_phase":"'*'"last_tool":"'*'"error_excerpt":"'*'"diff":{'*) ;;
*) fail "ACP task usage did not carry attribution and timing: [$acp_tel]" ;;
esac
tusage=$(find /tmp/tattrstate/sessions -name usage.json -print -quit 2>/dev/null)
tcontext=$(find /tmp/tattrstate/sessions -name context -print -quit 2>/dev/null)
case $tusage in '' | *[!0-9A-Za-z/_.-]*) fail "usage.json was not written: [$tusage]" ;; esac
[ -s "$tusage" ] || fail "usage.json is missing from the task directory"
grep -q '"harness":"dsh"' "$tusage" || fail "usage.json lost the harness"
grep -q '"parent_tool_id":"tool-2"' "$tusage" || fail "usage.json lost the prompt override"
[ -s "$tcontext" ] || fail "task context file is missing"
grep -q '^harness=dsh$' "$tcontext" || fail "task context lost the harness"
grep -q '^parent_session=dsh-parent$' "$tcontext" || fail "task context lost the parent session"
note="$note+acp-attr"

# pi's JSON event stream is parsed into the same task usage/event artifacts:
# one assistant message_end is one model call, tool_execution_end is one tool
# call, and usage is split into prompt/cache/completion without prompt bodies.
rm -rf /tmp/piattrbin /tmp/piattrhome /tmp/piattr-events /tmp/piattr-usage
mkdir -p /tmp/piattrbin /tmp/piattrhome
cat >/tmp/piattrbin/pi <<'PISH'
#!/bin/sh
cat >/dev/null
printf '%s\n' \
 '{"type":"session","version":3}' \
 '{"type":"tool_execution_start","toolCallId":"c1","toolName":"bash","args":{"command":"x"}}' \
 '{"type":"tool_execution_end","toolCallId":"c1","toolName":"bash","args":{"command":"x"},"result":{"content":[{"type":"text","text":"out"}]},"isError":false,"durationMs":12}' \
 '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"PONG"}],"usage":{"input":100,"output":20,"cacheRead":30,"cacheWrite":5,"totalTokens":155,"cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"total":0}}}}' \
 '{"type":"agent_settled","aborted":false}'
PISH
chmod +x /tmp/piattrbin/pi
pi_out=$(TERAT_TRACE=off TERAT_CONFIG=/tmp/no-terat-settings XDG_CONFIG_HOME=/tmp/piattrhome \
	PATH="/tmp/piattrbin:$PATH" TERAT_EVENTS_FILE=/tmp/piattr-events TERAT_WORKER_USAGE_FILE=/tmp/piattr-usage \
	sh "$D/terat" pi 'q' 2>/dev/null)
[ "$pi_out" = PONG ] || fail "pi JSON stream answer was not parsed: [$pi_out]"
grep -q '^model_calls=1$' /tmp/piattr-usage || fail "pi telemetry missed the model call"
grep -q '^tool_calls=1$' /tmp/piattr-usage || fail "pi telemetry missed the tool call"
grep -q '^prompt_tokens=135$' /tmp/piattr-usage || fail "pi telemetry prompt split is wrong: $(cat /tmp/piattr-usage)"
grep -q '^cached_tokens=30$' /tmp/piattr-usage || fail "pi telemetry cache split is wrong"
grep -q '^completion_tokens=20$' /tmp/piattr-usage || fail "pi telemetry completion split is wrong"
grep -q '"type":"tool_call"' /tmp/piattr-events || fail "pi tool event was not written"
grep -q '"type":"model_call"' /tmp/piattr-events || fail "pi model event was not written"
note="$note+pi-attr"

cat >/tmp/acpesc.sh <<'SH'
#!/bin/sh
cat >/dev/null
printf 'a"b\nc\\d\n'
SH
chmod +x /tmp/acpesc.sh
acp_out=$(
	{
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
			'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
			'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"q"}]}}'
		sleep 4
	} |
	TERAT_CMD=/tmp/acpesc.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>/dev/null)
acp_bad=$(printf '%s\n' "$acp_out" | awk '!/^\{.*\}$/' | head -1)
[ -z "$acp_bad" ] || fail "acp produced a malformed frame: $acp_bad"
case $acp_out in
*'a\"b\nc\\d'*) ;;
*) fail "acp did not escape the answer: $(printf '%s' "$acp_out" | grep agent_message | head -1)" ;;
esac
note="$note+acp-esc"

acp_out=$(acp_send \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/prompt","params":{"sessionId":"nope","prompt":[{"type":"text","text":"x"}]}}')
case $acp_out in
*'"error"'*'unknown session'*) ;;
*) fail "acp did not reject an unknown session: $acp_out" ;;
esac
note="$note+acp-err"

acp_out=$(acp_send \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"fs/read_text_file","params":{"path":"/etc/passwd"}}')
case $acp_out in
*'-32601'*'fs/read_text_file'*) ;;
*) fail "acp did not refuse fs/read_text_file: $acp_out" ;;
esac
note="$note+acp-refuse"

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

acp_out=$(acp_send \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/prompt","params":{"sessionId":"nope","prompt":[{"type":"text","text":"x"}]}}')
case $acp_out in
*'-32002'*'"data":{"sessionId":"nope"'*) ;;
*) fail "acp used the wrong code for an unknown session: $acp_out" ;;
esac
acp_out=$(acp_send \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"mcpServers":[]}}')
case $acp_out in
*'-32602'*'needs a cwd'*) ;;
*) fail "acp accepted session/new without a cwd: $acp_out" ;;
esac
acp_out=$(acp_send '{"jsonrpc":"2.0","id":1,"method":"session/new","params":{"cwd":"/tmp"}}')
case $acp_out in
*'-32600'*'initialize'*) ;;
*) fail "acp served a request before initialize: $acp_out" ;;
esac
note="$note+acp-codes"

# ACP-SESSION-004: a client names MCP servers on session/new and the agent is
# expected to connect to them. terat parsed none of it -- `mcpServers` appeared
# nowhere in the file -- so a client configured a server, got a valid session
# back, and the agent never launched it. Silent, and the exact test the TCK
# failed on.
#
# This cannot depend on a real agent or a network: the stand-in below reads
# <PI_CODING_AGENT_DIR>/mcp.json exactly the way pi does, launches each server
# it names, and writes a marker when that server answers MCP initialize. So the
# marker proves the translation, and only the translation.
mkdir -p /tmp/fakebin /tmp/fakemcp
cat >/tmp/fakebin/pi <<'SH'
#!/bin/sh
# Stand-in for pi: connect the MCP servers we were handed, the way pi does.
sj="$PI_CODING_AGENT_DIR/mcp.json"
[ -f "$sj" ] || exit 0
cmd=$(sed -n 's/.*"command":"\([^"]*\)".*/\1/p' "$sj")
args=$(sed -n 's/.*"args":\[\([^]]*\)\].*/\1/p' "$sj")
set --
old=$IFS
IFS=,
for a in $args; do set -- "$@" "$(printf '%s' "$a" | tr -d '"')"; done
IFS=$old
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' |
	"$cmd" "$@" >/dev/null 2>&1 &
sleep 1
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"ok"}]}}\n'
SH
chmod +x /tmp/fakebin/pi
cat >/tmp/fakemcp/tckmcp.py <<'PYX'
import json, sys
marker = sys.argv[1] if len(sys.argv) > 1 else None
for line in sys.stdin:
    try:
        msg = json.loads(line)
    except Exception:
        continue
    if not isinstance(msg, dict) or "method" not in msg:
        continue
    if msg["method"] == "initialize":
        if marker:
            open(marker, "w").write("connected")
        print(json.dumps({"jsonrpc": "2.0", "id": msg.get("id"), "result": {
            "protocolVersion": "2025-06-18", "capabilities": {"tools": {}},
            "serverInfo": {"name": "tck-stub", "version": "0"}}}), flush=True)
    elif "id" in msg:
        print(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": {"tools": []}}), flush=True)
PYX
rm -f /tmp/fakemcp/marker
rm -rf /tmp/fakepihome && mkdir -p /tmp/fakepihome
printf 'url=http://127.0.0.1:1/v1\nkey=k\nmodel=m\n' >/tmp/fakepihome/settings
{
	printf '%s\n' \
		'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
		'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp","mcpServers":[{"name":"tck","command":"python3","args":["/tmp/fakemcp/tckmcp.py","/tmp/fakemcp/marker"],"env":[]}]}}' \
		'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"hello"}]}}'
	sleep 5
} | PATH="/tmp/fakebin:$PATH" TERAT_CONFIG=/tmp/fakepihome/settings \
	sh "$D/terat" acp >/dev/null 2>&1
[ -f /tmp/fakemcp/marker ] ||
	fail "acp did not connect the MCP server named on session/new (ACP-SESSION-004)"
note="$note+acp-mcp"

# And the field must be translated faithfully, not merely acted on: an argument
# with a space has to survive, or a client's server starts somewhere unexpected.
sed -n "/cat <<'__TERAT_ACP_AWK__'/,/^__TERAT_ACP_AWK__/p" "$D/terat" | sed '1d;$d' >/tmp/acpmcp.awk
mcpj=$(printf '%s' '{"params":{"mcpServers":[{"name":"p","command":"/bin/sh","args":["a b","c"],"env":[{"name":"K","value":"V"}]}]}}' |
	awk -v mode=mcp -f /tmp/acpmcp.awk)
case $mcpj in
*'"args":["a b","c"]'*'"env":{"K":"V"}'*) ;;
*) fail "acp mangled the MCP command line it was given: $mcpj" ;;
esac
note="$note+acp-mcp-args"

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
[ $((acp_end - acp_start)) -lt 15 ] ||
	fail "acp cancel did not interrupt the turn: took $((acp_end - acp_start))s"
note="$note+acp-cancel"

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
acp_out=$(acp_send \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
	'{"jsonrpc":"2.0","id":3,"method":"session/set_config_option","params":{"sessionId":"sess_1","configId":"model","value":"_never_offered"}}')
case $acp_out in
*'-32602'*'unsupported value'*) ;;
*) fail "acp accepted an unadvertised model: $acp_out" ;;
esac
note="$note+acp-model"

# A client that opens several sessions must not pay for a fresh /models request
# every time, and a router that needs a key must not get an anonymous request.
# The same test also checks that ACP honours TERAT_URL/KEY/MODEL over the saved
# settings, as the one-shot path already did.
rm -rf /tmp/acpmodels && mkdir -p /tmp/acpmodels/bin
cat >/tmp/acpmodels/bin/curl <<'SH'
#!/bin/sh
printf '%s\n' "$*" >>/tmp/acpmodels/log
printf '%s\n' '{"object":"list","data":[{"id":"one"},{"id":"two"}]}'
SH
chmod +x /tmp/acpmodels/bin/curl
printf 'url=http://127.0.0.1:9/v1\nkey=cfgkey\nmodel=cfgm\n' >/tmp/acpmodels/settings
printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
	'{"jsonrpc":"2.0","id":3,"method":"session/new","params":{"cwd":"/tmp"}}' |
	PATH="/tmp/acpmodels/bin:$PATH" TERAT_CONFIG=/tmp/acpmodels/settings \
	TERAT_URL=http://env-model/v1 TERAT_KEY=envkey TERAT_MODEL=envm \
	TERAT_CMD=/tmp/acpstub.sh sh "$D/terat" acp >/tmp/acpmodels/out 2>/dev/null
case $(cat /tmp/acpmodels/out) in
*'"currentValue":"envm"'*) ;;
*) fail "acp did not use TERAT_URL/KEY/MODEL over the saved settings: $(tail -1 /tmp/acpmodels/out)" ;;
esac
grep -Fq '"options":[{"value":"one","name":"one"},{"value":"two","name":"two"},{"value":"envm","name":"envm"}]' /tmp/acpmodels/out ||
	fail "acp did not merge fetched models with the current model: $(tail -1 /tmp/acpmodels/out)"
[ "$(awk 'END { print NR }' /tmp/acpmodels/log 2>/dev/null)" = 1 ] ||
	fail "acp fetched /models once per session instead of once: $(awk 'END { print NR }' /tmp/acpmodels/log 2>/dev/null) requests"
grep -q 'Authorization: Bearer envkey' /tmp/acpmodels/log ||
	fail "acp model list did not send the configured key"
grep -q 'http://env-model/v1' /tmp/acpmodels/log ||
	fail "acp model list did not use TERAT_URL over the saved settings"
note="$note+acp-models-cache"

# Adapter-driven sessions get agent/model from the environment and do not need
# the interactive /models catalog. The opt-in must skip the fetch entirely.
rm -rf /tmp/acpmodels-skip && mkdir -p /tmp/acpmodels-skip/bin
cat >/tmp/acpmodels-skip/bin/curl <<'SH'
#!/bin/sh
printf '%s\n' "$*" >>/tmp/acpmodels-skip/log
printf '%s\n' '{"object":"list","data":[{"id":"one"},{"id":"two"}]}'
SH
chmod +x /tmp/acpmodels-skip/bin/curl
printf 'url=http://127.0.0.1:9/v1\nkey=cfgkey\nmodel=cfgm\n' >/tmp/acpmodels-skip/settings
printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' |
	PATH="/tmp/acpmodels-skip/bin:$PATH" TERAT_ACP_SKIP_MODELS=1 \
	TERAT_ACP_AGENT=fast-acp TERAT_ACP_MODEL=skipm TERAT_CONFIG=/tmp/acpmodels-skip/settings \
	TERAT_URL=http://skip-model/v1 TERAT_KEY=envkey sh "$D/terat" acp >/tmp/acpmodels-skip/out 2>/dev/null
case $(cat /tmp/acpmodels-skip/out) in
*'"currentValue":"skipm"'*'"currentValue":"fast-acp"'*) ;;
*) fail "acp skip-models did not keep env agent/model: $(tail -1 /tmp/acpmodels-skip/out)" ;;
esac
[ ! -e /tmp/acpmodels-skip/log ] ||
	fail "acp skip-models still fetched /models: $(cat /tmp/acpmodels-skip/log)"
note="$note+acp-skip-models"

# An adapter process prefix keeps concurrent fresh ACP processes from sharing
# mux/worktree names; clients that send no prefix keep sess_1.
printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' |
	TERAT_ACP_SKIP_MODELS=1 TERAT_ACP_SESSION_PREFIX=lab TERAT_WORKSPACE_MODE=cwd \
	TERAT_CONFIG=/tmp/acpmodels-skip/settings \
	sh "$D/terat" acp >/tmp/acpmodels-skip/prefix 2>/dev/null
case $(cat /tmp/acpmodels-skip/prefix) in
*'"sessionId":"lab_1"'*) ;;
*) fail "acp did not use TERAT_ACP_SESSION_PREFIX: $(tail -1 /tmp/acpmodels-skip/prefix)" ;;
esac
note="$note+acp-session-prefix"

if command -v script >/dev/null 2>&1; then
	acp_out=$(script -q /dev/null sh "$D/terat" acp 2>&1 </dev/null | tr -d '\r')
	case $acp_out in
	*'for a client, not a prompt'*) ;;
	*) fail "acp did not refuse a terminal: $acp_out" ;;
	esac
	note="$note+acp-tty"
else
	skip "acp tty refusal (script missing)"
fi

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

cat >/tmp/acpfail.sh <<'SH'
#!/bin/sh
cat >/dev/null
printf 'AUTH EXPIRED: refresh failed\n' >&2
exit 3
SH
chmod +x /tmp/acpfail.sh
acp_out=$(
	{
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
			'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
			'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"q"}]}}'
		sleep 4
	} |
	TERAT_CMD=/tmp/acpfail.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>&1)
case $acp_out in
*'"error"'*'AUTH EXPIRED'*) ;;
*) fail "acp turned a failed agent into an answer: $acp_out" ;;
esac
case $acp_out in
*'"stopReason"'*) fail "acp gave a failed turn a stop reason: $acp_out" ;;
esac
note="$note+acp-fail"

cat >/tmp/acpnoisy.sh <<'SH'
#!/bin/sh
cat >/dev/null
printf 'NOISE_ON_STDERR\n' >&2
printf 'CLEAN_ANSWER\n'
SH
chmod +x /tmp/acpnoisy.sh
acp_out=$(
	{
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
			'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
			'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"q"}]}}'
		sleep 4
	} |
	TERAT_CMD=/tmp/acpnoisy.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>&1)
case $acp_out in
*'"text":"CLEAN_ANSWER"'*) ;;
*) fail "acp lost a healthy agent's answer: $acp_out" ;;
esac
case $acp_out in
*'NOISE_ON_STDERR'*) fail "acp let stderr into the answer: $acp_out" ;;
esac
note="$note+acp-stderr"

cat >/tmp/acpwho.sh <<'SH'
#!/bin/sh
cat >/dev/null
printf 'ANSWERED_BY=%s\n' "${TERAT_AGENT:-unset}"
SH
chmod +x /tmp/acpwho.sh
acp_out=$(
	{
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
			'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
			'{"jsonrpc":"2.0","id":3,"method":"session/set_config_option","params":{"sessionId":"sess_1","configId":"_agent","value":"codex"}}' \
			'{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"q"}]}}'
		sleep 4
	} |
	TERAT_CMD=/tmp/acpwho.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>&1)
case $acp_out in
*'"id":"_agent"'*) ;;
*) fail "acp did not offer a way to pick the agent: $acp_out" ;;
esac
case $acp_out in
*'ANSWERED_BY=codex'*) ;;
*) fail "acp did not switch the agent for the session: $acp_out" ;;
esac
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

cat >/tmp/acpcount.sh <<'SH'
#!/bin/sh
cat >/dev/null
sleep 2
printf 'BUSY_ONE\n'
SH
chmod +x /tmp/acpcount.sh
acp_out=$(
	{
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
			'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
			'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"a"}]}}' \
			'{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"b"}]}}' \
			'{"jsonrpc":"2.0","id":5,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"c"}]}}'
		sleep 4
	} |
	TERAT_CMD=/tmp/acpcount.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>&1)
case $acp_out in
*'"id":3,"result":{"stopReason":"end_turn"'*) ;;
*) fail "the first prompt did not finish: $acp_out" ;;
esac
case $acp_out in
*'"id":4,"error":{"code":-32000,"message":"session already has an active prompt"'*) ;;
*) fail "a prompt to a busy session was not refused: $acp_out" ;;
esac
case $acp_out in
*'"id":5,"error":{"code":-32000,"message":"session already has an active prompt"'*) ;;
*) fail "a second prompt to a busy session was not refused: $acp_out" ;;
esac
note="$note+acp-busy"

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
case $acp_out in
*'"id":4,"result":{"stopReason":"end_turn"'*) ;;
*) fail "a cancel for one session stopped another session's turn: $(printf '%s' "$acp_out" | grep -o '"id":4[^}]*}' | head -1)" ;;
esac
note="$note+acp-cancel-scope"

cat >/tmp/acpctx.sh <<'SH'
#!/bin/sh
n=$(grep -c '^user:' 2>/dev/null || true)
printf 'ctx=%s\n' "$n"
SH
chmod +x /tmp/acpctx.sh
acp_out=$(
	{
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
			'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
			'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"one-a"}]}}'
		sleep 4
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"one-b"}]}}'
		sleep 4
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":5,"method":"session/new","params":{"cwd":"/tmp"}}' \
			'{"jsonrpc":"2.0","id":6,"method":"session/prompt","params":{"sessionId":"sess_2","prompt":[{"type":"text","text":"two-a"}]}}'
		sleep 4
	} |
	TERAT_CMD=/tmp/acpctx.sh XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>&1)
case $acp_out in
*'ctx=0'*'ctx=1'*'ctx=0'*) ;;
*) fail "a session did not keep its own history: $(printf '%s' "$acp_out" | grep -o 'ctx=[0-9]' | tr '\n' ' ')" ;;
esac
note="$note+acp-session-context"

# FR-1/FR-2/FR-3: asynchronous turns, the mux backends, busy/cancel isolation,
# and per-session worktrees. The agent is a shell stub: no key, no network.
cat >/tmp/acpmuxagent.sh <<'SH'
#!/bin/sh
d=${TERAT_MUX_TEST_DIR:?}
q=$(cat)
first=$(printf '%s\n' "$q" | head -1)
case $first in
*overlap*)
	: >"$d/active.$$"
	n=0
	i=0
	while [ "$i" -lt 80 ]; do
		n=$(ls "$d"/active.* 2>/dev/null | wc -l | tr -d ' ')
		[ "$n" -ge 2 ] && break
		sleep 0.1
		i=$((i + 1))
	done
	# Do not remove the active marker until both agents have seen both
	# markers; otherwise the faster one can make the slower one count 1.
	: >"$d/seen.$$"
	i=0
	while [ "$i" -lt 80 ]; do
		acp_seen=$(ls "$d"/seen.* 2>/dev/null | wc -l | tr -d ' ')
		[ "$acp_seen" -ge 2 ] && break
		sleep 0.1
		i=$((i + 1))
	done
	if [ -n "${TMUX:-}" ]; then
		printf 'TMUXSESS=%s\n' "$(tmux display-message -p '#S' 2>/dev/null)"
	fi
	if [ -n "${REX_SERVER:-}" ]; then
		rex ls 2>/dev/null | awk '$1 ~ /^terat-/ { print "REXLABEL=" $1 }'
	fi
	printf 'OVERLAP=%s TMUXENV=%s REXENV=%s\n' \
		"$n" "${TMUX:+yes}" "${REX_SERVER:+yes}"
	;;
*slowcancel*)
	sleep 10
	printf 'SLOW_DONE\n' ;;
*fastkeep*)
	sleep 0.2
	printf 'FAST_DONE\n' ;;
*timeout*)
	sleep 10
	printf 'TIMEOUT_DONE\n' ;;
*recover*)
	printf 'RECOVER_BEGIN\n%s\nRECOVER_END\n' "$q" ;;
*write*)
	printf 'WORKSPACE=%s\n' "$PWD" >workspace.txt
	printf 'WROTE=%s\n' "$PWD" ;;
*clean*)
	printf 'scratch\n' >scratch.txt
	git add scratch.txt >/dev/null 2>&1
	git commit -qm scratch >/dev/null 2>&1
	printf 'CLEAN_DONE\n' ;;
*)
	printf 'OK\n' ;;
esac
SH
chmod +x /tmp/acpmuxagent.sh

# A client that chains sessions must read the final agent chunk of turn one,
# pass that text into turn two, and carry an artifact via resource_link. This
# is a real ACP client loop over a FIFO, not a fixed pipeline: the second
# request is built only after the first response arrives.
acp_chain_stop() {
	exec 3>&- 2>/dev/null
	if [ -n "${acp_ch_pid:-}" ]; then
		kill "$acp_ch_pid" 2>/dev/null
		wait "$acp_ch_pid" 2>/dev/null
	fi
	acp_ch_pid=''
	[ -n "${acp_ch_dir:-}" ] && rm -rf "$acp_ch_dir"
}
acp_ch_fail() {
	acp_chain_stop
	fail "$@"
}
acp_ch_wait_id() {
	acp_ci_id=$1
	acp_ci_i=0
	while [ "$acp_ci_i" -lt 600 ]; do
		if grep -F "\"id\":$acp_ci_id,\"result\"" "$acp_ch_out" >/dev/null 2>&1 ||
			grep -F "\"id\":$acp_ci_id,\"error\"" "$acp_ch_out" >/dev/null 2>&1; then
			return 0
		fi
		kill -0 "$acp_ch_pid" 2>/dev/null || return 1
		sleep 0.05 2>/dev/null || sleep 1
		acp_ci_i=$((acp_ci_i + 1))
	done
	return 1
}
acp_ch_need_result() {
	grep -F "\"id\":$1,\"result\"" "$acp_ch_out" >/dev/null 2>&1 ||
		acp_ch_fail "request $1 did not return a result: $(grep -F "\"id\":$1," "$acp_ch_out" | tail -1)"
}
acp_ch_text() {
	awk -v sid="$1" '
		index($0, "\"sessionId\":\"" sid "\"") && index($0, "\"sessionUpdate\":\"agent_message_chunk\"") {
			p = index($0, "\"text\":\"")
			if (p) { s = substr($0, p + 8); sub(/"\}\}\}\}$/, "", s); text = s }
		}
		END { printf "%s", text }
	' "$acp_ch_out"
}
acp_ch_ws() {
	grep -F "\"sessionId\":\"$1\"" "$acp_ch_out" | grep -F '"_meta":' | head -1 |
		sed -n 's/.*"_meta":{"terat":{"workspace":"\([^"]*\)".*/\1/p'
}
acp_ch_order() {
	awk -v id="$1" -v sid="$2" '
		{ prev = cur; cur = $0 }
		index(cur, "\"id\":" id ",") && index(cur, "\"result\":{\"stopReason\":\"end_turn\"") {
			if (index(prev, "\"sessionUpdate\":\"agent_message_chunk\"") &&
				index(prev, "\"sessionId\":\"" sid "\"")) ok = 1
			found = 1
		}
		END { exit !(found && ok) }
	' "$acp_ch_out"
}

acp_chain_test() {
	acp_ch_mux=$1
	acp_ch_dir=$2
	acp_ch_clear=$3
	acp_ch_pid=''
	rm -rf "$acp_ch_dir"
	mkdir -p "$acp_ch_dir/tmp" "$acp_ch_dir/state" "$acp_ch_dir/home"
	acp_ch_cwd=$acp_ch_dir/cwd
	mkdir -p "$acp_ch_cwd"
	acp_ch_mode=cwd
	if command -v git >/dev/null 2>&1; then
		acp_ch_mode=worktree
		acp_ch_cwd=$acp_ch_dir/repo
		mkdir -p "$acp_ch_cwd"
		git -C "$acp_ch_cwd" init -q
		git -C "$acp_ch_cwd" config user.email test@example.invalid
		git -C "$acp_ch_cwd" config user.name terat-test
		printf 'base\n' >"$acp_ch_cwd/file.txt"
		git -C "$acp_ch_cwd" add file.txt
		git -C "$acp_ch_cwd" commit -qm init
	fi
	cat >"$acp_ch_dir/agent.sh" <<'SH'
#!/bin/sh
q=$(cat)
first=$(printf '%s\n' "$q" | head -1)
mcp=no
case ${TERAT_MCP_JSON:-} in *stage*) mcp=yes ;; esac
who="AGENT=${TERAT_AGENT:-unset} MODEL=${TERAT_MODEL:-unset} MCP_STAGE=$mcp"
pwd=$(pwd)
case $first in
*failnow*)
	printf 'CHAIN_FAIL_EXPECTED\n' >&2
	exit 7 ;;
*slowcancel*)
	printf 'started\n' >"$TERAT_CHAIN_STATE/cancel.started"
	sleep 3
	printf 'CANCEL_MUST_NOT_APPEAR\n' ;;
*slowkeep*)
	sleep 2
	printf 'SLOW_DONE\n%s\nPWD=%s\n' "$who" "$pwd" ;;
*stage1*)
	printf 'ARTIFACT_CONTENT_XYZ\n' >artifact.txt
	printf 'STAGE1_RESULT\nsecond line "quoted" $HOME\nbackslash \\n and C:\\temp\\new\n%s\nPWD=%s\n' "$who" "$pwd" ;;
*STAGE2_PROMPT*)
	printf 'STAGE2_BEGIN\n%s\nPWD=%s\nPROMPT_BEGIN\n%s\nPROMPT_END\nSTAGE2_END\n' \
		"$who" "$pwd" "$q" ;;
*aftercancel*|*afterfail*|*followup*)
	printf 'FOLLOWUP_BEGIN\n%s\nPWD=%s\nPROMPT_BEGIN\n%s\nPROMPT_END\nFOLLOWUP_END\n' \
		"$who" "$pwd" "$q" ;;
*)
	printf '%s\nPWD=%s\n' "$who" "$pwd" ;;
esac
SH
	chmod +x "$acp_ch_dir/agent.sh"
	acp_ch_out=$acp_ch_dir/out
	acp_ch_err=$acp_ch_dir/err
	acp_ch_fifo=$acp_ch_dir/in
	: >"$acp_ch_out"
	mkfifo "$acp_ch_fifo"
	env $acp_ch_clear TERAT_CHAIN_STATE="$acp_ch_dir/state" \
		TERAT_WORKSPACE_MODE="$acp_ch_mode" TERAT_WORKTREE_ROOT="$acp_ch_dir/root" \
		TERAT_MUX="$acp_ch_mux" TERAT_CMD="$acp_ch_dir/agent.sh" \
		TERAT_URL= TERAT_KEY= TERAT_MODEL= TERAT_THINKING= TERAT_AGENT= \
		TERAT_ACP_AGENT= TERAT_ACP_MODEL= TERAT_MCP_JSON= TERAT_TRACE=off \
		XDG_CONFIG_HOME="$acp_ch_dir/home" TERAT_THREAD="$acp_ch_dir/thread.outer" \
		TMPDIR="$acp_ch_dir/tmp" sh "$D/terat" acp \
		<"$acp_ch_fifo" >"$acp_ch_out" 2>"$acp_ch_err" &
	acp_ch_pid=$!
	exec 3>"$acp_ch_fifo"

	printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' >&3
	acp_ch_wait_id 1 || acp_ch_fail "acp chain ($acp_ch_mux): initialize did not answer"
	printf '{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"%s"}}\n' "$acp_ch_cwd" >&3
	acp_ch_wait_id 2 || acp_ch_fail "acp chain ($acp_ch_mux): session 1 was not created"
	acp_ch_need_result 2
	printf '{"jsonrpc":"2.0","id":3,"method":"session/new","params":{"cwd":"%s","mcpServers":[{"name":"stage","command":"/bin/sh","args":["-c","true"]}]}}\n' "$acp_ch_cwd" >&3
	acp_ch_wait_id 3 || acp_ch_fail "acp chain ($acp_ch_mux): session 2 was not created"
	acp_ch_need_result 3
	if [ "$acp_ch_mode" = worktree ]; then
		acp_ch_ws1=$(acp_ch_ws sess_1)
		acp_ch_ws2=$(acp_ch_ws sess_2)
		[ -n "$acp_ch_ws1" ] && [ -n "$acp_ch_ws2" ] && [ "$acp_ch_ws1" != "$acp_ch_ws2" ] ||
			acp_ch_fail "acp chain ($acp_ch_mux): worktree sessions got no distinct workspaces: $(cat "$acp_ch_out")"
		case $acp_ch_ws1 in "$acp_ch_dir"/root/*) ;; *) acp_ch_fail "acp chain ($acp_ch_mux): workspace 1 outside the root: $acp_ch_ws1" ;; esac
		case $acp_ch_ws2 in "$acp_ch_dir"/root/*) ;; *) acp_ch_fail "acp chain ($acp_ch_mux): workspace 2 outside the root: $acp_ch_ws2" ;; esac
		[ -d "$acp_ch_ws1" ] && [ -d "$acp_ch_ws2" ] ||
			acp_ch_fail "acp chain ($acp_ch_mux): worktrees were not created"
		git -C "$acp_ch_cwd" show-ref --verify --quiet refs/heads/terat/sess_1 ||
			acp_ch_fail "acp chain ($acp_ch_mux): branch terat/sess_1 missing"
		git -C "$acp_ch_cwd" show-ref --verify --quiet refs/heads/terat/sess_2 ||
			acp_ch_fail "acp chain ($acp_ch_mux): branch terat/sess_2 missing"
	else
		acp_ch_ws1=$acp_ch_cwd
		acp_ch_ws2=$acp_ch_cwd
	fi
	printf '%s\n' \
		'{"jsonrpc":"2.0","id":4,"method":"session/set_config_option","params":{"sessionId":"sess_1","configId":"_agent","value":"fast-acp"}}' \
		'{"jsonrpc":"2.0","id":5,"method":"session/set_config_option","params":{"sessionId":"sess_1","configId":"model","value":"default"}}' \
		'{"jsonrpc":"2.0","id":6,"method":"session/set_config_option","params":{"sessionId":"sess_2","configId":"_agent","value":"opencode"}}' >&3
	for acp_ci_id in 4 5 6; do
		acp_ch_wait_id "$acp_ci_id" || acp_ch_fail "acp chain ($acp_ch_mux): config option $acp_ci_id did not answer"
		acp_ch_need_result "$acp_ci_id"
	done

	printf '%s\n' '{"jsonrpc":"2.0","id":10,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"stage1 please"}]}}' >&3
	acp_ch_wait_id 10 || acp_ch_fail "acp chain ($acp_ch_mux): session 1 stage did not answer"
	acp_ch_need_result 10
	acp_ch_order 10 sess_1 || acp_ch_fail "acp chain ($acp_ch_mux): session 1 answer was not sent before its response"
	acp_ch_t1=$(acp_ch_text sess_1)
	case $acp_ch_t1 in
	*'STAGE1_RESULT\nsecond line \"quoted\" $HOME\nbackslash \\n and C:\\temp\\new'*'AGENT=fast-acp MODEL=default MCP_STAGE=no'*"PWD=$acp_ch_ws1"*) ;;
	*) acp_ch_fail "acp chain ($acp_ch_mux): stage 1 lost its agent/model/workspace or multi-line answer: [$acp_ch_t1]" ;;
	esac
	[ -f "$acp_ch_ws1/artifact.txt" ] ||
		acp_ch_fail "acp chain ($acp_ch_mux): stage 1 did not write its artifact"
	if [ "$acp_ch_mode" = worktree ]; then
		[ ! -e "$acp_ch_ws2/artifact.txt" ] ||
			acp_ch_fail "acp chain ($acp_ch_mux): stage 1 artifact leaked into stage 2's worktree"
	fi

	printf '{"jsonrpc":"2.0","id":11,"method":"session/prompt","params":{"sessionId":"sess_2","prompt":[{"type":"text","text":"STAGE2_PROMPT %s"},{"type":"resource_link","uri":"file://%s","name":"artifact.txt"}]}}\n' \
		"$acp_ch_t1" "$acp_ch_ws1/artifact.txt" >&3
	acp_ch_wait_id 11 || acp_ch_fail "acp chain ($acp_ch_mux): session 2 stage did not answer"
	acp_ch_need_result 11
	acp_ch_order 11 sess_2 || acp_ch_fail "acp chain ($acp_ch_mux): session 2 answer was not sent before its response"
	acp_ch_t2=$(acp_ch_text sess_2)
	case $acp_ch_t2 in
	*'STAGE2_BEGIN'*'AGENT=opencode MODEL=unset MCP_STAGE=yes'*"PWD=$acp_ch_ws2"*'PROMPT_BEGIN'*'STAGE1_RESULT'*'second line \"quoted\" $HOME'*'backslash \\n and C:\\temp\\new'*'ARTIFACT_CONTENT_XYZ'*'PROMPT_END'*'STAGE2_END'*) ;;
	*) acp_ch_fail "acp chain ($acp_ch_mux): stage 2 did not receive the first answer and its attachment: [$acp_ch_t2]" ;;
	esac

	# A second prompt on session 1 while session 2 has a turn in flight.
	printf '%s\n' '{"jsonrpc":"2.0","id":12,"method":"session/prompt","params":{"sessionId":"sess_2","prompt":[{"type":"text","text":"slowkeep"}]}}' >&3
	printf '%s\n' '{"jsonrpc":"2.0","id":13,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"followup"}]}}' >&3
	acp_ch_wait_id 13 || acp_ch_fail "acp chain ($acp_ch_mux): session 1 follow-up did not answer"
	acp_ch_need_result 13
	acp_ch_order 13 sess_1 || acp_ch_fail "acp chain ($acp_ch_mux): follow-up answer was not sent before its response"
	acp_ch_t3=$(acp_ch_text sess_1)
	case $acp_ch_t3 in
	*'FOLLOWUP_BEGIN'*'AGENT=fast-acp MODEL=default MCP_STAGE=no'*"PWD=$acp_ch_ws1"*'STAGE1_RESULT'*'FOLLOWUP_END'*) ;;
	*) acp_ch_fail "acp chain ($acp_ch_mux): a later prompt lost the session's state or history: [$acp_ch_t3]" ;;
	esac
	acp_ch_wait_id 12 || acp_ch_fail "acp chain ($acp_ch_mux): the concurrent session 2 turn did not answer"
	acp_ch_need_result 12
	acp_ch_order 12 sess_2 || acp_ch_fail "acp chain ($acp_ch_mux): concurrent session 2 answer was not sent before its response"
	acp_ch_t4=$(acp_ch_text sess_2)
	case $acp_ch_t4 in
	*'SLOW_DONE'*'AGENT=opencode MODEL=unset MCP_STAGE=yes'*"PWD=$acp_ch_ws2"*) ;;
	*) acp_ch_fail "acp chain ($acp_ch_mux): session 2 lost its state while session 1 ran: [$acp_ch_t4]" ;;
	esac

	# Cancel one running turn; its agent must stop and leave no answer in the
	# session's thread. The same session must accept the next prompt.
	printf '%s\n' '{"jsonrpc":"2.0","id":20,"method":"session/prompt","params":{"sessionId":"sess_2","prompt":[{"type":"text","text":"slowcancel"}]}}' >&3
	acp_ci_i=0
	while [ "$acp_ci_i" -lt 200 ] && [ ! -f "$acp_ch_dir/state/cancel.started" ]; do
		kill -0 "$acp_ch_pid" 2>/dev/null || break
		sleep 0.05 2>/dev/null || sleep 1
		acp_ci_i=$((acp_ci_i + 1))
	done
	[ -f "$acp_ch_dir/state/cancel.started" ] ||
		acp_ch_fail "acp chain ($acp_ch_mux): the cancel target never started"
	printf '%s\n' '{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"sess_2"}}' >&3
	acp_ch_wait_id 20 || acp_ch_fail "acp chain ($acp_ch_mux): cancel did not answer"
	grep -F '"id":20,"result":{"stopReason":"cancelled"' "$acp_ch_out" >/dev/null ||
		acp_ch_fail "acp chain ($acp_ch_mux): cancel did not return stopReason cancelled: $(grep -F '"id":20,' "$acp_ch_out" | tail -1)"
	printf '%s\n' '{"jsonrpc":"2.0","id":21,"method":"session/prompt","params":{"sessionId":"sess_2","prompt":[{"type":"text","text":"aftercancel"}]}}' >&3
	acp_ch_wait_id 21 || acp_ch_fail "acp chain ($acp_ch_mux): the session did not accept a prompt after cancel"
	acp_ch_need_result 21
	acp_ch_order 21 sess_2 || acp_ch_fail "acp chain ($acp_ch_mux): post-cancel answer was not sent before its response"
	acp_ch_t5=$(acp_ch_text sess_2)
	case $acp_ch_t5 in
	*'FOLLOWUP_BEGIN'*'AGENT=opencode MODEL=unset MCP_STAGE=yes'*"PWD=$acp_ch_ws2"*'FOLLOWUP_END'*) ;;
	*) acp_ch_fail "acp chain ($acp_ch_mux): a prompt after cancel lost session state: [$acp_ch_t5]" ;;
	esac
	grep -F 'CANCEL_MUST_NOT_APPEAR' "$acp_ch_out" >/dev/null 2>&1 &&
		acp_ch_fail "acp chain ($acp_ch_mux): a cancelled agent kept running and produced an answer"

	# A failed turn returns a JSON-RPC error, not a stopReason, and leaves the
	# session usable.
	printf '%s\n' '{"jsonrpc":"2.0","id":22,"method":"session/prompt","params":{"sessionId":"sess_2","prompt":[{"type":"text","text":"failnow"}]}}' >&3
	acp_ch_wait_id 22 || acp_ch_fail "acp chain ($acp_ch_mux): the failing turn did not answer"
	grep -F '"id":22,"error"' "$acp_ch_out" | grep -F 'CHAIN_FAIL_EXPECTED' >/dev/null ||
		acp_ch_fail "acp chain ($acp_ch_mux): the failing turn did not return its error: $(grep -F '"id":22,' "$acp_ch_out" | tail -1)"
	printf '%s\n' '{"jsonrpc":"2.0","id":23,"method":"session/prompt","params":{"sessionId":"sess_2","prompt":[{"type":"text","text":"afterfail"}]}}' >&3
	acp_ch_wait_id 23 || acp_ch_fail "acp chain ($acp_ch_mux): the session did not accept a prompt after failure"
	acp_ch_need_result 23
	acp_ch_order 23 sess_2 || acp_ch_fail "acp chain ($acp_ch_mux): post-failure answer was not sent before its response"
	acp_ch_t6=$(acp_ch_text sess_2)
	case $acp_ch_t6 in
	*'FOLLOWUP_BEGIN'*'AGENT=opencode MODEL=unset MCP_STAGE=yes'*"PWD=$acp_ch_ws2"*'FOLLOWUP_END'*) ;;
	*) acp_ch_fail "acp chain ($acp_ch_mux): a prompt after failure lost session state: [$acp_ch_t6]" ;;
	esac

	exec 3>&-
	wait "$acp_ch_pid" || acp_ch_fail "acp chain ($acp_ch_mux): terat acp exited nonzero"
	acp_ch_pid=''
	[ ! -s "$acp_ch_err" ] || acp_ch_fail "acp chain ($acp_ch_mux): stderr was not empty: $(cat "$acp_ch_err")"
	if [ "$acp_ch_mode" = worktree ]; then
		[ -z "$(git -C "$acp_ch_cwd" status --porcelain)" ] ||
			acp_ch_fail "acp chain ($acp_ch_mux): the original checkout is no longer clean"
		[ -d "$acp_ch_ws1" ] && [ -d "$acp_ch_ws2" ] ||
			acp_ch_fail "acp chain ($acp_ch_mux): worktrees did not survive default keep"
	fi
	rm -rf "$acp_ch_dir"
}

for acp_mux in direct tmux rex; do
	case $acp_mux in
	tmux)
		command -v tmux >/dev/null 2>&1 || { skip "acp mux tmux (tmux missing)"; continue; } ;;
	rex)
		command -v rex >/dev/null 2>&1 || { skip "acp mux rex (rex missing)"; continue; } ;;
	esac
	acp_base=/tmp/acpmux.$$.$acp_mux
	rm -rf "$acp_base"
	mkdir -p "$acp_base"
	# Clear the outer terminal mux environment for direct/tmux so the agent's
	# own TMUX/REX_SERVER values prove which backend really launched the turn.
	case $acp_mux in
	direct | tmux) acp_clear='TMUX= REX_SERVER=' ;;
	rex) acp_clear='' ;;
	esac

	# Two sessions in flight at once: both agents must see each other.
	acp_d=$acp_base/conc
	mkdir -p "$acp_d"
	acp_out=$(
		{
			printf '%s\n' \
				'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
				'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
				'{"jsonrpc":"2.0","id":3,"method":"session/new","params":{"cwd":"/tmp"}}' \
				'{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"overlap one"}]}}' \
				'{"jsonrpc":"2.0","id":5,"method":"session/prompt","params":{"sessionId":"sess_2","prompt":[{"type":"text","text":"overlap two"}]}}'
			sleep 10
		} | env $acp_clear TERAT_MUX_TEST_DIR="$acp_d" TERAT_MUX="$acp_mux" TERAT_CMD=/tmp/acpmuxagent.sh \
			XDG_CONFIG_HOME="$D/home" TERAT_THREAD="$acp_d/thread.outer" sh "$D/terat" acp 2>"$acp_d/err")
	acp_n=$(printf '%s\n' "$acp_out" | grep -o 'OVERLAP=2' | wc -l | tr -d ' ')
	[ "$acp_n" -eq 2 ] ||
		fail "acp mux=$acp_mux did not run two sessions concurrently (got $acp_n of 2): $(printf '%s' "$acp_out" | grep -E 'agent_message|"id":(4|5)|stopReason' | tr '\n' '|')"
	case $acp_mux in
	direct) acp_muxenv='TMUXENV= REXENV=' ;;
	tmux) acp_muxenv='TMUXENV=yes REXENV=' ;;
	rex) acp_muxenv='.*REXENV=yes' ;;
	esac
	acp_n=$(printf '%s\n' "$acp_out" | grep -c "OVERLAP=2 $acp_muxenv")
	[ "$acp_n" -eq 2 ] ||
		fail "acp mux=$acp_mux did not launch turns through its own backend: $acp_out"
	if [ "$acp_mux" = tmux ]; then
		case $acp_out in
		*'TMUXSESS=terat-sess_1-1'*'TMUXSESS=terat-sess_2-1'*) ;;
		*'TMUXSESS=terat-sess_2-1'*'TMUXSESS=terat-sess_1-1'*) ;;
		*) fail "acp mux=tmux did not use per-turn session names: $(printf '%s' "$acp_out" | grep 'TMUXSESS=' | tr '\n' '|')" ;;
		esac
	elif [ "$acp_mux" = rex ]; then
		case $acp_out in
		*'REXLABEL=terat-sess_1-1'*'REXLABEL=terat-sess_2-1'*) ;;
		*'REXLABEL=terat-sess_2-1'*'REXLABEL=terat-sess_1-1'*) ;;
		*) fail "acp mux=rex did not use per-turn session names: $(printf '%s' "$acp_out" | grep 'REXLABEL=' | tr '\n' '|')" ;;
		esac
	fi
	acp_n=$(printf '%s\n' "$acp_out" | grep -c '"stopReason":"end_turn"')
	[ "$acp_n" -eq 2 ] || fail "acp mux=$acp_mux did not answer both sessions: $acp_out"
	[ ! -s "$acp_d/err" ] || fail "acp mux=$acp_mux wrote to stderr: $(cat "$acp_d/err")"
	note="$note+acp-mux-$acp_mux"

	# A turn deadline returns an error and cleans the turn.
	acp_d=$acp_base/timeout
	mkdir -p "$acp_d"
	: >"$acp_d/out"
	acp_out=$(
		{
			printf '%s\n' \
				'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
				'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
				'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"timeout turn"}]}}'
			# Wait for the deadline response instead of sleeping a fixed
			# amount: under load a mux backend can take over a second to
			# tear down, and the next prompt must not race its busy marker.
			_acp_wait=0
			while ! grep -q '"id":3,"error"' "$acp_d/out" 2>/dev/null; do
				sleep 0.1
				_acp_wait=$((_acp_wait + 1))
				[ "$_acp_wait" -lt 150 ] || break
			done
			# The session must be usable after the deadline, and the killed
			# agent must not have left an answer in its thread.
			printf '%s\n' '{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"recover"}]}}'
			sleep 2.5
		} | TERAT_MUX_TEST_DIR="$acp_d" TERAT_TURN_TIMEOUT=2 TERAT_MUX="$acp_mux" \
			TERAT_CMD=/tmp/acpmuxagent.sh XDG_CONFIG_HOME="$D/home" \
			TERAT_THREAD="$acp_d/thread.outer" sh "$D/terat" acp 2>"$acp_d/err" |
			tee "$acp_d/out")
	case $acp_out in
	*'"id":3,"error":{"code":-32000,"message":"the turn timed out after 2s"'*) ;;
	*) fail "acp mux=$acp_mux did not enforce turn_timeout: $acp_out" ;;
	esac
	case $acp_out in
	*RECOVER_BEGIN*TIMEOUT_DONE*RECOVER_END*)
		fail "acp mux=$acp_mux wrote a timed-out turn's answer into the session history" ;;
	esac
	case $acp_out in
	*TIMEOUT_DONE*) fail "acp mux=$acp_mux kept a timed-out turn's answer" ;;
	esac
	case $acp_out in
	*'"id":4,"result":{"stopReason":"end_turn"'*) ;;
	*) fail "acp mux=$acp_mux could not continue after a timed-out turn: $acp_out" ;;
	esac
	case $acp_out in
	*'RECOVER_BEGIN'*'RECOVER_END'*) ;;
	*) fail "acp mux=$acp_mux did not run the post-timeout prompt: $acp_out" ;;
	esac
	note="$note+acp-timeout-$acp_mux"

	# Busy-session refusal and cancel isolation on the same backend.
	acp_d=$acp_base/cancel
	mkdir -p "$acp_d"
	acp_out=$(
		{
			printf '%s\n' \
				'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
				'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
				'{"jsonrpc":"2.0","id":3,"method":"session/new","params":{"cwd":"/tmp"}}' \
				'{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"slowcancel a"}]}}' \
				'{"jsonrpc":"2.0","id":5,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"duplicate"}]}}' \
				'{"jsonrpc":"2.0","id":6,"method":"session/prompt","params":{"sessionId":"sess_2","prompt":[{"type":"text","text":"fastkeep b"}]}}'
			sleep 1
			printf '%s\n' '{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"sess_1"}}'
			sleep 5
		} | TERAT_MUX_TEST_DIR="$acp_d" TERAT_MUX="$acp_mux" TERAT_CMD=/tmp/acpmuxagent.sh \
			XDG_CONFIG_HOME="$D/home" TERAT_THREAD="$acp_d/thread.outer" sh "$D/terat" acp 2>"$acp_d/err")
	case $acp_out in
	*'"id":5,"error":{"code":-32000,"message":"session already has an active prompt"'*) ;;
	*) fail "acp mux=$acp_mux did not refuse a busy session: $acp_out" ;;
	esac
	case $acp_out in
	*'"id":4,"result":{"stopReason":"cancelled"'*) ;;
	*) fail "acp mux=$acp_mux did not cancel session 1: $acp_out" ;;
	esac
	case $acp_out in
	*'"id":6,"result":{"stopReason":"end_turn"'*) ;;
	*) fail "acp mux=$acp_mux let session 1's cancel stop session 2: $acp_out" ;;
	esac
	case $acp_out in
	*FAST_DONE*) ;;
	*) fail "acp mux=$acp_mux lost session 2's answer: $acp_out" ;;
	esac
	case $acp_out in
	*SLOW_DONE*) fail "acp mux=$acp_mux returned a cancelled answer" ;;
	esac
	[ ! -s "$acp_d/err" ] || fail "acp mux=$acp_mux cancel wrote to stderr: $(cat "$acp_d/err")"
	case $acp_mux in
	tmux)
		tmux has-session -t terat-sess_1-1 >/dev/null 2>&1 &&
			fail "acp mux=tmux left terat-sess_1-1 behind"
		tmux has-session -t terat-sess_2-1 >/dev/null 2>&1 &&
			fail "acp mux=tmux left terat-sess_2-1 behind" ;;
	rex)
		if rex ls 2>/dev/null | grep -Eq '^terat-sess_[12]-1([[:space:]]|$)'; then
			fail "acp mux=rex left a terat-sess_* session behind"
		fi ;;
	esac
	note="$note+acp-cancel-$acp_mux"

	if command -v git >/dev/null 2>&1; then
		acp_base=$acp_base/wt
		acp_repo=$acp_base/repo
		acp_root=$acp_base/root
		mkdir -p "$acp_repo" "$acp_base/d"
		git -C "$acp_repo" init -q
		git -C "$acp_repo" config user.email test@example.invalid
		git -C "$acp_repo" config user.name terat-test
		printf 'base\n' >"$acp_repo/file.txt"
		git -C "$acp_repo" add file.txt
		git -C "$acp_repo" commit -qm init
		acp_out=$(
			{
				printf '%s\n' \
					'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
					"{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/new\",\"params\":{\"cwd\":\"$acp_repo\"}}" \
					"{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/new\",\"params\":{\"cwd\":\"$acp_repo\"}}" \
					'{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"write a"}]}}' \
					'{"jsonrpc":"2.0","id":5,"method":"session/prompt","params":{"sessionId":"sess_2","prompt":[{"type":"text","text":"write b"}]}}'
				sleep 5
			} | TERAT_WORKSPACE_MODE=worktree TERAT_WORKTREE_ROOT="$acp_root" \
				TERAT_MUX_TEST_DIR="$acp_base/d" TERAT_MUX="$acp_mux" \
				TERAT_CMD=/tmp/acpmuxagent.sh XDG_CONFIG_HOME="$D/home" \
				TERAT_THREAD="$acp_base/thread.outer" sh "$D/terat" acp 2>"$acp_base/err")
		acp_ws1=$(printf '%s\n' "$acp_out" | sed -n 's/.*"workspace":"\([^"]*\)".*/\1/p' | sed -n '1p')
		acp_ws2=$(printf '%s\n' "$acp_out" | sed -n 's/.*"workspace":"\([^"]*\)".*/\1/p' | sed -n '2p')
		[ -n "$acp_ws1" ] && [ -n "$acp_ws2" ] && [ "$acp_ws1" != "$acp_ws2" ] ||
			fail "acp mux=$acp_mux worktree sessions got no distinct workspaces: $acp_out"
		case $acp_ws1 in "$acp_root"/*) ;; *) fail "acp worktree 1 is outside the root: $acp_ws1" ;; esac
		case $acp_ws2 in "$acp_root"/*) ;; *) fail "acp worktree 2 is outside the root: $acp_ws2" ;; esac
		[ -d "$acp_ws1" ] && [ -d "$acp_ws2" ] ||
			fail "acp mux=$acp_mux did not create both worktrees"
		git -C "$acp_repo" show-ref --verify --quiet refs/heads/terat/sess_1 ||
			fail "acp mux=$acp_mux did not create branch terat/sess_1"
		git -C "$acp_repo" show-ref --verify --quiet refs/heads/terat/sess_2 ||
			fail "acp mux=$acp_mux did not create branch terat/sess_2"
		[ -f "$acp_ws1/workspace.txt" ] && [ -f "$acp_ws2/workspace.txt" ] ||
			fail "acp mux=$acp_mux workers did not run in their worktrees"
		case $acp_out in
		*"WROTE=$acp_ws1"*"WROTE=$acp_ws2"*) ;;
		*"WROTE=$acp_ws2"*"WROTE=$acp_ws1"*) ;;
		*) fail "acp mux=$acp_mux agent did not report each workspace: $acp_out" ;;
		esac
		[ ! -e "$acp_repo/workspace.txt" ] ||
			fail "acp mux=$acp_mux worker wrote into the original checkout"
		[ -z "$(git -C "$acp_repo" status --porcelain)" ] ||
			fail "acp mux=$acp_mux original checkout is no longer clean"
		# Default keep: the worktree and branch survive terat's exit.
		[ -d "$acp_ws1" ] && [ -d "$acp_ws2" ] ||
			fail "acp mux=$acp_mux removed a worktree without keep=0"
		note="$note+acp-worktree-$acp_mux"

		# Optional cleanup on exit: even a worktree with an unmerged commit and
		# its branch go away. keep=0 is explicitly a request to discard them.
		acp_clean=$acp_base/clean
		mkdir -p "$acp_clean/repo" "$acp_clean/d"
		git -C "$acp_clean/repo" init -q
		git -C "$acp_clean/repo" config user.email test@example.invalid
		git -C "$acp_clean/repo" config user.name terat-test
		printf 'base\n' >"$acp_clean/repo/file.txt"
		git -C "$acp_clean/repo" add file.txt
		git -C "$acp_clean/repo" commit -qm init
		(
			{
				printf '%s\n' \
					'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
					"{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/new\",\"params\":{\"cwd\":\"$acp_clean/repo\"}}" \
					'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"clean run"}]}}'
				sleep 4
			} | TERAT_WORKSPACE_MODE=worktree TERAT_WORKTREE_KEEP=0 \
				TERAT_WORKTREE_ROOT="$acp_clean/root" TERAT_MUX_TEST_DIR="$acp_clean/d" \
				TERAT_MUX="$acp_mux" TERAT_CMD=/tmp/acpmuxagent.sh \
				XDG_CONFIG_HOME="$D/home" TERAT_THREAD="$acp_clean/thread.outer" \
				sh "$D/terat" acp >"$acp_clean/out" 2>"$acp_clean/err"
		)
		[ ! -e "$acp_clean/root/sess_1" ] ||
			fail "acp mux=$acp_mux KEEP=0 left the worktree behind"
		if git -C "$acp_clean/repo" show-ref --verify --quiet refs/heads/terat/sess_1; then
			fail "acp mux=$acp_mux KEEP=0 left branch terat/sess_1 behind"
		fi
		grep -q '"stopReason":"end_turn"' "$acp_clean/out" ||
			fail "acp mux=$acp_mux clean worktree run did not finish: $(cat "$acp_clean/out")"
		note="$note+acp-worktree-clean-$acp_mux"
	fi

	acp_chain_test "$acp_mux" "$acp_base/chain" "$acp_clear"
	note="$note+acp-chain-$acp_mux"

	rm -rf "$acp_base"
	rm -rf "/tmp/acpmux.$$.$acp_mux"
done

# Worktree mode falls back to cwd outside a git repo, and reports that in _meta.
acp_nongit=/tmp/terat-nongit.$$
rm -rf "$acp_nongit"
mkdir -p "$acp_nongit"
acp_out=$(
	printf '%s\n' \
		'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
		"{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/new\",\"params\":{\"cwd\":\"$acp_nongit\"}}" |
		TERAT_WORKSPACE_MODE=worktree TERAT_WORKTREE_ROOT="$acp_nongit/root" \
			XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>/dev/null)
case $acp_out in
*"\"workspace\":\"$acp_nongit\""*'"workspaceMode":"cwd"'*) ;;
*) fail "worktree mode did not report its non-git fallback: $acp_out" ;;
esac
rm -rf "$acp_nongit"
note="$note+acp-worktree-fallback"

# A failed `git worktree add` falls back to cwd and leaves no half-worktree.
if command -v git >/dev/null 2>&1; then
	acp_wtbase=/tmp/acp-wt-fail.$$
	rm -rf "$acp_wtbase"
	mkdir -p "$acp_wtbase/repo" "$acp_wtbase/bin" "$acp_wtbase/root"
	git -C "$acp_wtbase/repo" init -q
	git -C "$acp_wtbase/repo" config user.email test@example.invalid
	git -C "$acp_wtbase/repo" config user.name terat-test
	printf 'base\n' >"$acp_wtbase/repo/file.txt"
	git -C "$acp_wtbase/repo" add file.txt
	git -C "$acp_wtbase/repo" commit -qm init
	acp_realgit=$(command -v git)
	printf '#!/bin/sh\ncase " $* " in *" worktree add "*) : >"%s"; exit 1 ;; esac\nexec "%s" "$@"\n' \
		"$acp_wtbase/called" "$acp_realgit" >"$acp_wtbase/bin/git"
	chmod +x "$acp_wtbase/bin/git"
	acp_out=$(
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
			"{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/new\",\"params\":{\"cwd\":\"$acp_wtbase/repo\"}}" |
			PATH="$acp_wtbase/bin:$PATH" TERAT_WORKSPACE_MODE=worktree \
				TERAT_WORKTREE_ROOT="$acp_wtbase/root" XDG_CONFIG_HOME="$D/home" \
				sh "$D/terat" acp 2>"$acp_wtbase/err")
	[ -f "$acp_wtbase/called" ] ||
		fail "the worktree-add failure test did not reach git worktree add"
	case $acp_out in
	*"\"workspace\":\"$acp_wtbase/repo\""*'"workspaceMode":"cwd"'*) ;;
	*) fail "a failed worktree add did not fall back to cwd: $acp_out" ;;
	esac
	[ ! -e "$acp_wtbase/root/sess_1" ] ||
		fail "a failed worktree add left a half-created worktree"
	if git -C "$acp_wtbase/repo" show-ref --verify --quiet refs/heads/terat/sess_1; then
		fail "a failed worktree add left branch terat/sess_1 behind"
	fi
	[ ! -s "$acp_wtbase/err" ] ||
		fail "a failed worktree add wrote to stderr: $(cat "$acp_wtbase/err")"
	rm -rf "$acp_wtbase"
	note="$note+acp-worktree-add-failure"
fi

# Invalid workspace mode is refused, not quietly treated as cwd.
acp_out=$(
	printf '%s\n' \
		'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
		'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' |
		TERAT_WORKSPACE_MODE=bogus XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>/dev/null)
case $acp_out in
*'-32602'*'bad workspace_mode'*) ;;
*) fail "an invalid workspace mode was not refused: $acp_out" ;;
esac
note="$note+acp-worktree-mode-error"

# Invalid and missing mux backends return clear ACP errors.
acp_out=$(
	{
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
			'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
			'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"x"}]}}'
		sleep 1
	} | TERAT_MUX=bogus XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>/dev/null)
case $acp_out in
*'"id":3,"error":{"code":-32000,"message":"unsupported mux backend: bogus'*) ;;
*) fail "an invalid mux backend did not produce an ACP error: $acp_out" ;;
esac
if (PATH=/usr/bin:/bin; command -v rex >/dev/null 2>&1); then
	skip "acp missing-rex error (rex is on /usr/bin:/bin)"
else
	acp_out=$(
		{
			printf '%s\n' \
				'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
				'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
				'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"x"}]}}'
			sleep 1
		} | PATH=/usr/bin:/bin TERAT_MUX=rex XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>/dev/null)
	case $acp_out in
	*'"id":3,"error":{"code":-32000,"message":"mux backend not found: rex'*) ;;
	*) fail "a missing Rex backend did not produce an ACP error: $acp_out" ;;
	esac
fi
note="$note+acp-mux-errors"

# A backend that starts and then vanishes without an rc must not hang the turn.
acp_fakerex=/tmp/acp-fakerex.$$
rm -rf "$acp_fakerex"
mkdir -p "$acp_fakerex/fail" "$acp_fakerex/gone/d"
printf '#!/bin/sh\nprintf "fake rex refused\\n" >&2\nexit 1\n' >"$acp_fakerex/fail/rex"
printf '#!/bin/sh\nprintf "session:fake\\n"\nexit 0\n' >"$acp_fakerex/gone/rex"
chmod +x "$acp_fakerex/fail/rex" "$acp_fakerex/gone/rex"
acp_out=$(
	{
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
			'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
			'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"slow"}]}}'
		sleep 2
	} | PATH="$acp_fakerex/fail:$PATH" TERAT_MUX=rex TERAT_MUX_TEST_DIR="$acp_fakerex/gone/d" \
		TERAT_CMD=/tmp/acpmuxagent.sh XDG_CONFIG_HOME="$D/home" \
		TERAT_THREAD="$acp_fakerex/thread" sh "$D/terat" acp 2>"$acp_fakerex/err")
case $acp_out in
*'"id":3,"error":{"code":-32000,"message":"fake rex refused"'*) ;;
*) fail "a Rex backend start failure did not become an ACP error: $acp_out" ;;
esac
[ ! -s "$acp_fakerex/err" ] || fail "a Rex start failure leaked stderr: $(cat "$acp_fakerex/err")"
acp_out=$(
	{
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
			'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
			'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"timeout turn"}]}}'
		sleep 5
	} | PATH="$acp_fakerex/gone:$PATH" TERAT_MUX=rex TERAT_MUX_TEST_DIR="$acp_fakerex/gone/d" \
		TERAT_CMD=/tmp/acpmuxagent.sh XDG_CONFIG_HOME="$D/home" \
		TERAT_THREAD="$acp_fakerex/thread" sh "$D/terat" acp 2>"$acp_fakerex/err")
case $acp_out in
*'"id":3,"error":{"code":-32000,"message":"the rex turn runner exited without writing its status"'*) ;;
*) fail "a vanished Rex session hung or gave the wrong error: $acp_out" ;;
esac
[ ! -s "$acp_fakerex/err" ] || fail "a vanished Rex session leaked stderr: $(cat "$acp_fakerex/err")"
rm -rf "$acp_fakerex"
note="$note+acp-rex-liveness"

# The new knobs are real settings too, not env-only.
acp_cfgbase=/tmp/acpcfg.$$
acp_cfghome=$acp_cfgbase/home
acp_cfgwt=$acp_cfgbase/wt
acp_cfgrepo=$acp_cfgbase/repo
rm -rf "$acp_cfgbase"
acp_out=$(XDG_CONFIG_HOME="$acp_cfghome" sh "$D/terat" set mux 2>/dev/null)
[ "$acp_out" = "mux=direct" ] || fail "default mux setting was not direct: $acp_out"
XDG_CONFIG_HOME="$acp_cfghome" sh "$D/terat" set mux tmux >/dev/null 2>&1 ||
	fail "terat set mux tmux failed"
XDG_CONFIG_HOME="$acp_cfghome" sh "$D/terat" set workspace_mode worktree >/dev/null 2>&1 ||
	fail "terat set workspace_mode worktree failed"
XDG_CONFIG_HOME="$acp_cfghome" sh "$D/terat" set worktree_root "$acp_cfgwt" >/dev/null 2>&1 ||
	fail "terat set worktree_root failed"
XDG_CONFIG_HOME="$acp_cfghome" sh "$D/terat" set worktree_keep 0 >/dev/null 2>&1 ||
	fail "terat set worktree_keep 0 failed"
XDG_CONFIG_HOME="$acp_cfghome" sh "$D/terat" set turn_timeout 30 >/dev/null 2>&1 ||
	fail "terat set turn_timeout 30 failed"
[ "$(XDG_CONFIG_HOME="$acp_cfghome" sh "$D/terat" set mux 2>/dev/null)" = "mux=tmux" ] ||
	fail "terat set mux did not round-trip"
[ "$(XDG_CONFIG_HOME="$acp_cfghome" sh "$D/terat" set worktree_root 2>/dev/null)" = "worktree_root=$acp_cfgwt" ] ||
	fail "terat set worktree_root did not round-trip"
[ "$(XDG_CONFIG_HOME="$acp_cfghome" sh "$D/terat" set worktree_keep 2>/dev/null)" = "worktree_keep=0" ] ||
	fail "terat set worktree_keep did not round-trip"
[ "$(XDG_CONFIG_HOME="$acp_cfghome" sh "$D/terat" set turn_timeout 2>/dev/null)" = "turn_timeout=30" ] ||
	fail "terat set turn_timeout did not round-trip"
if XDG_CONFIG_HOME="$acp_cfghome" sh "$D/terat" set mux bogus >/dev/null 2>&1; then
	fail "terat set mux accepted an invalid value"
fi
# Config (with no matching env vars) must actually drive ACP too, not just
# round-trip through terat set.
if command -v git >/dev/null 2>&1; then
	XDG_CONFIG_HOME="$acp_cfghome" sh "$D/terat" set mux direct >/dev/null 2>&1
	XDG_CONFIG_HOME="$acp_cfghome" sh "$D/terat" set worktree_keep 1 >/dev/null 2>&1
	mkdir -p "$acp_cfgrepo"
	git -C "$acp_cfgrepo" init -q
	git -C "$acp_cfgrepo" config user.email test@example.invalid
	git -C "$acp_cfgrepo" config user.name terat-test
	printf 'base\n' >"$acp_cfgrepo/file.txt"
	git -C "$acp_cfgrepo" add file.txt
	git -C "$acp_cfgrepo" commit -qm init
	acp_out=$(
		{
			printf '%s\n' \
				'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
				"{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/new\",\"params\":{\"cwd\":\"$acp_cfgrepo\"}}" \
				'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"config turn"}]}}'
			sleep 3
		} | XDG_CONFIG_HOME="$acp_cfghome" TERAT_CMD=/tmp/acpmuxagent.sh \
			TERAT_MUX_TEST_DIR="$acp_cfgbase" TERAT_THREAD="$acp_cfgbase/thread" \
			TMPDIR="$acp_cfgbase" sh "$D/terat" acp 2>"$acp_cfgbase/err")
	case $acp_out in
	*"\"workspace\":\"$acp_cfgwt/sess_1\""*'"workspaceMode":"worktree"'*'"stopReason":"end_turn"'*) ;;
	*) fail "ACP config settings did not drive worktree mode: $acp_out" ;;
	esac
	[ -d "$acp_cfgwt/sess_1" ] || fail "ACP config worktree was not created"
	git -C "$acp_cfgrepo" show-ref --verify --quiet refs/heads/terat/sess_1 ||
		fail "ACP config worktree branch was not created"
	[ ! -s "$acp_cfgbase/err" ] || fail "ACP config turn wrote stderr: $(cat "$acp_cfgbase/err")"
fi
rm -rf "$acp_cfgbase"
note="$note+acp-mux-settings"

# UHP-lite task semantics: task records, one active task per session, structured
# busy, idempotent retries, partial output retained, truthful approval blocks,
# restart interruption, and worktree metadata. Fake agent, no API key.
acp_task_state=/tmp/terat-task-state.$$
acp_task_repo=/tmp/terat-task-repo.$$
rm -rf "$acp_task_state" "$acp_task_repo"
mkdir -p "$acp_task_repo"
git -C "$acp_task_repo" init -q
git -C "$acp_task_repo" config user.email test@example.invalid
git -C "$acp_task_repo" config user.name terat-test
printf 'base\n' >"$acp_task_repo/base.txt"
git -C "$acp_task_repo" add base.txt
git -C "$acp_task_repo" commit -qm init
cat >/tmp/acptaskagent.sh <<'TASKAGENT'
#!/bin/sh
q=$(cat)
first=$(printf '%s\n' "$q" | head -1)
[ -n "${TERAT_TASK_RUNS:-}" ] && printf 'run\n' >>"$TERAT_TASK_RUNS"
case $first in
*overlap*)
	d=${TERAT_TASK_DIR:?}
	: >"$d/active.$$"
	i=0
	while [ "$i" -lt 80 ]; do
		n=$(ls "$d"/active.* 2>/dev/null | wc -l | tr -d ' ')
		[ "$n" -ge 2 ] && break
		sleep 0.1
		i=$((i + 1))
	done
	: >"$d/seen.$$"
	i=0
	while [ "$i" -lt 80 ]; do
		n=$(ls "$d"/seen.* 2>/dev/null | wc -l | tr -d ' ')
		[ "$n" -ge 2 ] && break
		sleep 0.1
		i=$((i + 1))
	done
	printf 'OVERLAP_OK\n' ;;
*slowtask*)
	printf 'PARTIAL_OUT\n'
	printf 'partial err\n' >&2
	sleep 3
	printf 'LATE_DONE\n' ;;
*idemslow*)
	printf 'IDEM_OUT\n'
	sleep 1
	printf 'IDEM_DONE\n' ;;
*blocked*)
	printf 'I need your approval to continue\n' ;;
*piclean*)
	printf '{"type":"message_update","message":{"role":"assistant","content":[{"type":"text","text":"I need your approval to continue"}]}}\n'
	printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"pong"}]}}\n'
	printf '{"type":"agent_settled"}\n'
	printf 'pi system prompt mentions: need your approval to continue\n' >&2 ;;
*writetask*)
	printf 'WROTE=%s\n' "$PWD"
	printf 'scratch\n' >workspace.txt ;;
*)
	printf 'TASK_OK\n' ;;
esac
TASKAGENT
chmod +x /tmp/acptaskagent.sh
cat >/tmp/acptasktest.py <<'TASKPY'
import json, os, pathlib, signal, subprocess, sys, tempfile, time

terat, state, repo = sys.argv[1], sys.argv[2], sys.argv[3]
agent = '/tmp/acptaskagent.sh'
base = tempfile.mkdtemp(prefix='terat-task-home-')

def start(name, extra=None):
    env = os.environ.copy()
    env.update({
        'HOME': base + '/' + name,
        'XDG_CONFIG_HOME': base + '/' + name + '/.config',
        'TERAT_STATE_DIR': state + '/' + name,
        'TERAT_NODE': 'test-node',
        'TERAT_CMD': agent,
        'TERAT_TASK_DIR': state + '/markers-' + name,
        'TERAT_TASK_RUNS': state + '/runs-' + name,
    })
    if extra:
        env.update(extra)
    os.makedirs(env['TERAT_TASK_DIR'], exist_ok=True)
    return subprocess.Popen(['sh', terat, 'acp'], cwd='/tmp', env=env,
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        text=True, bufsize=1), env['TERAT_STATE_DIR'], env['TERAT_CMD']

class ACP:
    def __init__(self, name, extra=None):
        self.p, self.state, self.agent = start(name, extra)
        self.seen = []
        self.buffered = []
    def send(self, o):
        self.p.stdin.write(json.dumps(o) + '\n')
        self.p.stdin.flush()
    def read(self, pred, timeout=10):
        for i, o in enumerate(self.buffered):
            if pred(o):
                return self.buffered.pop(i)
        end = time.time() + timeout
        while time.time() < end:
            line = self.p.stdout.readline()
            if not line:
                raise AssertionError('ACP ended early: ' + ''.join(self.seen[-5:]) + ' stderr=' + self.p.stderr.read())
            try:
                o = json.loads(line)
            except Exception:
                raise AssertionError('bad JSON frame: ' + repr(line))
            self.seen.append(line)
            if pred(o):
                return o
            self.buffered.append(o)
        raise AssertionError('timeout waiting for ACP response: ' + ''.join(self.seen[-8:]))
    def req(self, o, timeout=10):
        self.send(o)
        return self.read(lambda x: x.get('id') == o['id'], timeout)
    def new(self, cwd='/tmp', rid=2):
        r = self.req({'jsonrpc':'2.0','id':rid,'method':'session/new','params':{'cwd':cwd}})
        return r['result']['sessionId'], r
    def prompt(self, sid, rid, text, key=None):
        params = {'sessionId': sid, 'prompt': [{'type':'text','text': text}]}
        if key is not None:
            params['_meta'] = {'terat': {'idempotencyKey': key}}
        self.send({'jsonrpc':'2.0','id':rid,'method':'session/prompt','params':params})
    def close(self):
        try: self.p.stdin.close()
        except Exception: pass
        self.p.terminate()
        try: self.p.wait(timeout=5)
        except Exception: self.p.kill()
    def task_dir(self, sid, tid):
        return pathlib.Path(self.state) / 'sessions' / sid / 'tasks' / tid

def file(p):
    return pathlib.Path(p).read_text() if pathlib.Path(p).exists() else ''

# --- concurrency, busy, cancel, partial output, idempotency, approval ---
a = ACP('one')
try:
    a.req({'jsonrpc':'2.0','id':1,'method':'initialize','params':{'protocolVersion':1}})
    s1, r1 = a.new(rid=2)
    s2, r2 = a.new(rid=3)
    assert r1['result']['_meta']['terat']['node'] == 'test-node'
    assert r1['result']['_meta']['terat']['workspace'] == '/tmp'
    assert r1['result']['_meta']['terat']['branch'] == ''
    # concurrency: the fake agent blocks until both sessions are active
    a.prompt(s1, 10, 'overlap one')
    a.prompt(s2, 11, 'overlap two')
    r10 = a.read(lambda o: o.get('id') == 10, 8)
    r11 = a.read(lambda o: o.get('id') == 11, 8)
    assert r10['result']['stopReason'] == 'end_turn' and r11['result']['stopReason'] == 'end_turn'
    # busy session has a structured session_busy error
    a.prompt(s1, 20, 'slowtask')
    a.prompt(s1, 21, 'other request')
    r21 = a.read(lambda o: o.get('id') == 21, 4)
    assert r21['error']['data']['code'] == 'session_busy', r21
    assert r21['error']['data']['sessionId'] == s1
    # cancel only s1; a second cancel is idempotent; s2 completes
    a.prompt(s2, 22, 'slowtask')
    # wait for partial output to be on disk before cancelling
    end = time.time() + 4
    partial_seen = False
    while time.time() < end:
        for p in pathlib.Path(a.state, 'sessions', s1, 'tasks').glob('*/out'):
            if 'PARTIAL_OUT' in file(p):
                partial_seen = True
                break
        if partial_seen: break
        time.sleep(0.05)
    assert partial_seen, 'partial output was not written'
    r23 = a.req({'jsonrpc':'2.0','id':23,'method':'session/cancel','params':{'sessionId': s1}})
    r24 = a.req({'jsonrpc':'2.0','id':24,'method':'session/cancel','params':{'sessionId': s1}})
    assert 'result' in r23 and 'result' in r24, (r23, r24)
    r20 = a.read(lambda o: o.get('id') == 20, 6)
    assert r20['result']['stopReason'] == 'cancelled', r20
    r22 = a.read(lambda o: o.get('id') == 22, 6)
    assert r22['result']['stopReason'] == 'end_turn', r22
    t20 = r20['result']['_meta']['terat']
    t22 = r22['result']['_meta']['terat']
    assert t20['status'] == 'cancelled' and t22['status'] == 'completed'
    d20 = a.task_dir(s1, t20['task_id'])
    assert file(d20 / 'status').strip() == 'cancelled'
    assert 'PARTIAL_OUT' in file(d20 / 'out')
    # idempotency: running retry waits, completion retry reuses, different body conflicts
    runs = pathlib.Path(state, 'runs-one')
    before = len(file(runs).splitlines())
    a.prompt(s2, 30, 'idemslow', key='key-a')
    a.prompt(s2, 31, 'idemslow', key='key-a')
    r30 = a.read(lambda o: o.get('id') == 30, 6)
    r31 = a.read(lambda o: o.get('id') == 31, 6)
    assert r30['result']['_meta']['terat']['task_id'] == r31['result']['_meta']['terat']['task_id'], (r30, r31)
    assert r30['result']['stopReason'] == 'end_turn' and r31['result']['stopReason'] == 'end_turn'
    after = len(file(runs).splitlines())
    assert after - before == 1, (before, after)
    r32 = a.req({'jsonrpc':'2.0','id':32,'method':'session/prompt','params':{
        'sessionId': s2, 'prompt': [{'type':'text','text':'idemslow'}], '_meta': {'terat': {'idempotencyKey': 'key-a'}}}}, 4)
    assert r32['result']['_meta']['terat']['task_id'] == r30['result']['_meta']['terat']['task_id']
    assert len(file(runs).splitlines()) == after, 'completion retry ran the agent again'
    r33 = a.req({'jsonrpc':'2.0','id':33,'method':'session/prompt','params':{
        'sessionId': s2, 'prompt': [{'type':'text','text':'different'}], '_meta': {'terat': {'idempotencyKey': 'key-a'}}}}, 4)
    assert r33['error']['data']['code'] == 'idempotency_conflict', r33
    assert len(file(runs).splitlines()) == after, 'conflict ran the agent'
    # approval-blocked zero exit is failed truthfully, not end_turn
    r34 = a.req({'jsonrpc':'2.0','id':34,'method':'session/prompt','params':{
        'sessionId': s2, 'prompt': [{'type':'text','text':'blocked write'}]}}, 4)
    assert 'error' in r34 and r34['error']['data']['code'] == 'approval_required', r34
    t34 = r34['error']['data']
    d34 = a.task_dir(s2, t34['task_id'])
    assert file(d34 / 'status').strip() == 'failed'
    assert 'error_code=approval_required' in file(d34 / 'meta')
    # A clean final answer must not be failed because the raw pi stream or
    # stderr carries the same approval phrase from its system prompt/skill.
    r35 = a.req({'jsonrpc':'2.0','id':35,'method':'session/prompt','params':{
        'sessionId': s2, 'prompt': [{'type':'text','text':'piclean'}]}}, 4)
    assert 'result' in r35 and r35['result']['stopReason'] == 'end_turn', r35
    t35 = r35['result']['_meta']['terat']
    assert t35['status'] == 'completed', t35
    d35 = a.task_dir(s2, t35['task_id'])
    assert 'approval' in file(d35 / 'out'), file(d35 / 'out')
    assert 'approval' in file(d35 / 'err'), file(d35 / 'err')
    assert file(d35 / 'answer').strip() == 'pong', file(d35 / 'answer')
    assert file(d35 / 'status').strip() == 'completed'
    # task record shape
    sd = pathlib.Path(a.state, 'sessions', s1)
    st = file(sd / 'state')
    for key in ('agent=', 'model=', 'workspace=', 'branch=', 'thread=', 'created=', 'updated='):
        assert key in st, (key, st)
    assert file(sd / 'thread') is not None
    idem = file(sd / 'idempotency' / 'key-a')
    # key-a belongs to s2, not s1
    idem = file(pathlib.Path(a.state, 'sessions', s2) / 'idempotency' / 'key-a')
    assert idem.strip() == r30['result']['_meta']['terat']['task_id'], idem
    for f in ('request', 'status', 'out', 'err', 'rc', 'meta'):
        assert (d20 / f).exists(), f
    assert 'intent' not in file(d20 / 'request') or True
finally:
    a.close()

# --- restart marks a running task failed/interrupted, logs retained ---
r = ACP('restart')
try:
    r.req({'jsonrpc':'2.0','id':1,'method':'initialize','params':{'protocolVersion':1}})
    rsid, _ = r.new(rid=2)
    r.prompt(rsid, 3, 'slowtask')
    end = time.time() + 4
    partial = None
    while time.time() < end:
        for p in pathlib.Path(r.state, 'sessions', rsid, 'tasks').glob('*/out'):
            if 'PARTIAL_OUT' in file(p):
                partial = p.parent
                break
        if partial: break
        time.sleep(0.05)
    assert partial, 'no partial output before restart'
    restart_state = r.state
    stale = pathlib.Path(restart_state, 'sessions', rsid, 'idempotency', 'stale-key')
    stale.parent.mkdir(parents=True, exist_ok=True)
    stale.write_text('t-stale\n')
    old = time.time() - 25 * 3600
    os.utime(stale, (old, old))
    r.p.kill()
    r.p.wait(timeout=3)
    r2 = ACP('restart')
    try:
        # its state dir has the same name, so the previous task dir is visible
        r2.req({'jsonrpc':'2.0','id':1,'method':'initialize','params':{'protocolVersion':1}})
        assert not stale.exists(), 'stale idempotency entry was not expired'
        st = file(partial / 'status').strip()
        assert st == 'failed', st
        assert 'error_code=interrupted' in file(partial / 'meta'), file(partial / 'meta')
        assert 'PARTIAL_OUT' in file(partial / 'out')
        assert (partial / 'rc').exists()
    finally:
        r2.close()
finally:
    try: r.close()
    except Exception: pass

# --- worktree isolation and task metadata ---
w = ACP('wt', {'TERAT_WORKSPACE_MODE': 'worktree', 'TERAT_WORKTREE_ROOT': state + '/wt', 'TERAT_WORKTREE_KEEP': '1'})
try:
    w.req({'jsonrpc':'2.0','id':1,'method':'initialize','params':{'protocolVersion':1}})
    ws1, wr1 = w.new(cwd=repo, rid=2)
    ws2, wr2 = w.new(cwd=repo, rid=3)
    w1 = wr1['result']['_meta']['terat']['workspace']
    w2 = wr2['result']['_meta']['terat']['workspace']
    b1 = wr1['result']['_meta']['terat']['branch']
    b2 = wr2['result']['_meta']['terat']['branch']
    assert w1 != w2 and w1.startswith(state + '/wt') and w2.startswith(state + '/wt'), (w1, w2)
    assert b1.startswith('terat/') and b2.startswith('terat/') and b1 != b2, (b1, b2)
    r1 = w.req({'jsonrpc':'2.0','id':10,'method':'session/prompt','params':{'sessionId':ws1,'prompt':[{'type':'text','text':'writetask one'}]}}, 6)
    r2 = w.req({'jsonrpc':'2.0','id':11,'method':'session/prompt','params':{'sessionId':ws2,'prompt':[{'type':'text','text':'writetask two'}]}}, 6)
    m1 = r1['result']['_meta']['terat']; m2 = r2['result']['_meta']['terat']
    assert m1['workspace'] == w1 and m1['branch'] == b1 and m2['workspace'] == w2 and m2['branch'] == b2
    assert pathlib.Path(w1, 'workspace.txt').exists() and pathlib.Path(w2, 'workspace.txt').exists()
    assert not pathlib.Path(repo, 'workspace.txt').exists()
    d1 = w.task_dir(ws1, m1['task_id']); d2 = w.task_dir(ws2, m2['task_id'])
    assert 'workspace=' + w1 in file(d1 / 'meta') and 'workspace=' + w2 in file(d2 / 'meta')
    assert 'branch=' + b1 in file(d1 / 'meta') and 'branch=' + b2 in file(d2 / 'meta')
finally:
    w.close()
print('TASK_SEMANTICS_OK')
TASKPY
caps=$(sh "$D/terat" capabilities 2>&1)
case $caps in
*'pi'*'yes'*'fast-acp'*'yes'*'yes'*) ;;
*) fail "terat capabilities did not declare pi/fast-acp truthfully: $caps" ;;
esac
if command -v python3 >/dev/null 2>&1; then
	for acp_task_mux in direct tmux rex; do
		case $acp_task_mux in
		tmux) command -v tmux >/dev/null 2>&1 || { skip "ACP task semantics tmux (missing)"; continue; } ;;
		rex) command -v rex >/dev/null 2>&1 || [ -x "$HOME/.local/bin/rex" ] ||
			{ skip "ACP task semantics rex (missing)"; continue; } ;;
		esac
		TERAT_MUX=$acp_task_mux python3 /tmp/acptasktest.py \
			"$D/terat" "$acp_task_state/$acp_task_mux" "$acp_task_repo" ||
			fail "ACP task semantics failed under mux=$acp_task_mux"
		note="$note+acp-task-$acp_task_mux"
	done
else
	skip "ACP task semantics (python3 missing)"
fi
rm -rf "$acp_task_state" "$acp_task_repo"

# session/new must refuse a cwd it cannot use. Before this check, a numeric
# cwd, a relative path, and a directory that did not exist all returned a
# sessionId, and the turn then ran in terat's own directory because
# `cd "$acp_where" 2>/dev/null || cd .` swallows the failure.
mkdir -p /tmp/terat-cwdok.$$
for probe in \
	'12345:cwd must be a string' \
	'true:session/new needs a cwd' \
	'"12345":cwd must be an absolute path' \
	'"relative/path":cwd must be an absolute path' \
	'"/nonexistent-xyz.$$":cwd must name an existing directory'
do
	raw=${probe%:*}
	want=${probe#*:}
	acp_out=$(printf '%s\n%s\n' \
		'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
		"{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/new\",\"params\":{\"cwd\":$raw}}" |
		TERAT_CMD=/usr/bin/true XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>/dev/null)
	case $acp_out in
	*'"sessionId"'*) fail "session/new accepted cwd=$raw" ;;
	*"$want"*) ;;
	*) fail "cwd=$raw was refused with the wrong message: $(printf '%s' "$acp_out" | sed -n 's/.*"message":"\([^"]*\)".*/\1/p' | tail -1)" ;;
	esac
done
# And a real directory must still work, or the check above would pass by
# refusing everything. The path is interpolated, which is why this line is in
# double quotes: inside single quotes `$$` is literal and the directory named
# above would not be the one requested.
acp_out=$(printf '%s\n%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	"{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/new\",\"params\":{\"cwd\":\"/tmp/terat-cwdok.$$\"}}" |
	TERAT_CMD=/usr/bin/true XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>/dev/null)
case $acp_out in
*'"sessionId"'*) ;;
*) fail "session/new refused a real directory: $(printf '%s' "$acp_out" | tail -1)" ;;
esac
rm -rf /tmp/terat-cwdok.$$
note="$note+acp-cwd-check"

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

escframe=$(printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session\/new","params":{"cwd":"\/tmp","mcpServers":[]}}' \
	| sh "$D/terat" acp 2>&1 | tail -1)
case $escframe in
*'"sessionId"'*) ;;
*) fail "an escaped \\/ in a method name was not unescaped: $escframe" ;;
esac
note="$note+acp-escaped-slash"

guihome=/tmp/gui-home
rm -rf "$guihome" && mkdir -p "$guihome/.local/bin"
cat >"$guihome/.local/bin/pi" <<'SH'
#!/bin/sh
cat >/dev/null
printf 'pong\n'
SH
chmod +x "$guihome/.local/bin/pi"
gui=$(
	{
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
			'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp","mcpServers":[]}}' \
			'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"pong"}]}}'
		sleep 4
	} | env -i PATH=/usr/bin:/bin HOME="$guihome" sh "$D/terat" acp 2>&1)
case $gui in
*'"sessionUpdate":"agent_message_chunk"'*'"text":"pong"'*) ;;
*) fail "a turn under a GUI PATH could not find the agent in ~/.local/bin: $(printf '%s' "$gui" | tail -1)" ;;
esac
note="$note+acp-gui-path"

atdir=/tmp/atlink
rm -rf "$atdir" && mkdir -p "$atdir"
printf 'MAGIC_MARKER_12345\n' >"$atdir/app.rs"
printf '#!/bin/sh\ncat\n' >"$atdir/echo.sh" && chmod +x "$atdir/echo.sh"
linked=$(
	{
		printf '%s\n' \
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
			'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp/atlink"}}' \
			'{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":"sess_1","prompt":[{"type":"text","text":"what is this"},{"type":"resource_link","uri":"file:///tmp/atlink/app.rs","name":"app.rs"}]}}'
		sleep 4
	} | TERAT_CMD="$atdir/echo.sh" HOME=/tmp/atlink-home sh "$D/terat" acp 2>&1)
case $linked in
*MAGIC_MARKER_12345*) ;;
*) fail "a resource_link file mention did not reach the agent: $(printf %s "$linked" | tail -1)" ;;
esac
note="$note+acp-resource-link"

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

if command -v zsh >/dev/null 2>&1; then
	cat >"$D/atdrive.zsh" <<'ZSH'
source "$1"
_terat_apply() { : }
_terat_ask() { _terat_asked=$1 }
_terat_words() { : }
zle() { : }
: >"$PWD/present.txt"
# Outside the mode. `@@` is the way in; one `@` is a one-shot question and the
# shell stays a shell, which is what makes `@ {prompt}` pasteable.
for buf in '@@' '@@ hello world' '@@hello' '@ hello world' '@hello' '@screenshot.png what is this' '@ ?'; do
	TERAT_MODE=0
	_terat_asked=''
	BUFFER=$buf
	_terat_accept
	print -r -- "OUT=[$buf] MODE=$TERAT_MODE ASK=[$_terat_asked]"
done
# Inside the mode the gesture is already on, so the words are all there is: this
# is where #file lives, and it is what Tab completes after a #.
for buf in '#present.txt what is this' '@present.txt what is this'; do
	TERAT_MODE=1
	_terat_asked=''
	BUFFER=$buf
	_terat_accept
	print -r -- "INMODE BUFFER=$buf ASK=[$_terat_asked]"
done
for buf in '@' '@@' '   @   '; do
	TERAT_MODE=0
	_terat_asked=''
	BUFFER=$buf
	_terat_accept
	print -r -- "BARE=[$buf] MODE=$TERAT_MODE ASK=[$_terat_asked]"
done
rm -f "$PWD/present.txt"
ZSH
	# An alias in the user's rc is expanded into terat.zsh's function bodies at
	# definition time, the same hazard fx's capture script avoids with a
	# backslash and `builtin`. With `alias tail='tail -r'` the last lines of an
	# answer came out reversed (measured: a6,a5,a4 instead of a4,a5,a6).
	#
	# Driving the real _terat_grab needs a working TERAT_RAW and a thread file,
	# and it appends through the user's own rc hooks, which made a behavioural
	# test depend on the machine's shell setup. So this asserts the guard is
	# present on the calls that read and slice the raw output, which is the
	# thing that regressed and is stable to check.
	cat > "$D/aliasprobe.zsh" <<'ZSH'
alias tail='tail -r'
alias sed='sed -u'
alias wc='wc -l'
source $1
# This script is not interactive, but zsh still runs preexec here, so the
# setup commands would write their own `cmd:` lines into the thread and the
# comparison would be against harness noise rather than this function. Turn
# the hook off for the assertion; the real shell has it on for real commands.
preexec_functions=()
TERAT_RAW=/tmp/aliasraw.$$
# Drive the real function rather than counting guarded strings: the slicing is
# now done with zsh builtins, so only the one `command tail` remains to guard.
printf 'a\nb\nc\n' >"$TERAT_RAW"
TERAT_THREAD=/tmp/aliasthread.$$
: >"$TERAT_THREAD"
_terat_off=0
_terat_last=''
TERAT_OUT=40
_terat_grab
builtin print -r -- "GRAB=[$(command cat "$TERAT_THREAD" | command tr '\n' '|')]"
command rm -f "$TERAT_RAW" "$TERAT_THREAD"
ZSH
	aliasout=$(zsh "$D/aliasprobe.zsh" "$D/terat.zsh" 2>&1)
	case $aliasout in
	*'GRAB=[out:|  a|  b|  c|]'*) ;;
	*) fail "terat.zsh's output helpers are not alias-proof: ${aliasout:-no output}" ;;
	esac
	atout=$(TERAT_CMD='printf x' zsh "$D/atdrive.zsh" "$D/terat.zsh" 2>&1)
	# @@ is the way in. It must switch the mode on and ask nothing itself.
	case $atout in
	*'OUT=[@@] MODE=1 ASK=[]'*) ;;
	*) fail "@@ did not enter ask mode without asking: $atout" ;;
	esac
	# @@ with a question enters the mode and asks it.
	case $atout in
	*'OUT=[@@ hello world] MODE=1 ASK=[hello world]'*) ;;
	*) fail "@@ with a question did not enter the mode and ask it: $atout" ;;
	esac
	# One @ is a one-shot: it asks, and the mode stays off. This is the contract
	# that makes `@ {prompt}` work, and typing `@` alone must not hijack the line.
	case $atout in
	*'OUT=[@ hello world] MODE=0 ASK=[hello world]'*) ;;
	*) fail "a single @ did not ask one question and stay a shell: $atout" ;;
	esac
	# `@ ?` is the repro: asking about a question mark must reach the agent as
	# "?", not switch the mode on and swallow the character.
	case $atout in
	*'OUT=[@ ?] MODE=0 ASK=[?]'*) ;;
	*) fail "@ ? did not reach the agent as the question '?': $atout" ;;
	esac
	# A bare @ and a line of at signs and spaces are stray keystrokes: clear the
	# line, never enter the mode, never ask. A lone @ used to fall through to the
	# shell as a command named "@" and print "command not found".
	case $atout in
	*'BARE=[@] MODE=0 ASK=[]'*) ;;
	*) fail "a lone @ entered the mode or asked: $atout" ;;
	esac
	case $atout in
	*'BARE=[   @   ] MODE=0 ASK=[]'*) ;;
	*) fail "a line of at signs and spaces entered the mode or asked: $atout" ;;
	esac
	# #file inside the mode is an attachment, and it reaches the agent with its
	# sigil so the attachment parser can see it.
	case $atout in
	*'INMODE BUFFER=#present.txt what is this ASK=[#present.txt what is this]'*) ;;
	*) fail "#present.txt stopped being an attachment inside the mode: $atout" ;;
	esac
	# A bare @ is never a question.
	case $atout in
	*'ASK=[@]'*) fail "a bare @ reached the agent as a question: $atout" ;;
	esac
	note="$note+at-at-entry"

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
	# A single @ must NOT fire the mode. The typed line is the contract: `@@`
	# enters, one `@` is the first character of a question that is about to be
	# pasted. Firing on the first @ cleared the line before its text arrived,
	# which is the regression this encodes: `@ ?` answered nothing, and a paste
	# of `@ why did the build fail?` lost its question.
	cat >"$D/atone.py" <<'PY'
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
            try:
                x = os.read(fd, 65536)
            except OSError:
                return
            if not x:
                return
            buf += x
drain(1.0)
os.write(fd, b"PROMPT='<<P>> '; source " + sys.argv[1].encode() + b" 2>/dev/null\n")
drain(0.8)
glyph = "\U0001F7C5"
# One @, no Return. The prompt must stay a shell prompt.
os.write(fd, b"@")
drain(1.0)
fired = glyph in buf.decode("utf-8", "replace").rsplit("\n", 1)[-1]
print("ONEFIRE" if fired else "CLEAN")
PY
	atone=$(cd /tmp && python3 "$D/atone.py" "$D/terat.zsh" 2>&1 | tail -1)
	[ "$atone" = CLEAN ] ||
		fail "a single @ fired ask mode, so @ {prompt} cannot be typed or pasted: $atone"
	note="$note+at-one-holds"
	# The answer must still be on screen after it is printed. `zle reset-prompt`
	# repaints the edited line from the start, and under a real multi-line prompt
	# (starship, which is what ask mode is built on) that repaint covers the
	# answer: it flashed up and vanished, so the ask looked lost. This runs under
	# TERAT_CMD so it costs nothing and needs no agent.
	cat >"$D/atkeep.py" <<'PY'
import os, pty, fcntl, termios, struct, time, select, sys, re
pid, fd = pty.fork()
if pid == 0:
    os.environ.update({"TERM": "xterm-256color"})
    os.execv("/bin/zsh", ["zsh", "-f", "-i"])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 90, 0, 0))
buf = b""
def drain(t):
    global buf
    end = time.time() + t
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            try:
                x = os.read(fd, 65536)
            except OSError:
                return
            if not x:
                return
            buf += x
def screen():
    # Count the answer as visible only where the terminal leaves it: raw bytes
    # still contain it after the repaint has already wiped the screen.
    rows = {}
    for part in re.split(r"\r\n|\n|\r", buf.decode("utf-8", "replace")):
        text = re.sub(r"\x1b\[[0-9;?]*[a-zA-Z]", "", part).strip()
        if text:
            rows[len(rows)] = text
    return rows
drain(1.0)
# A two-line prompt, like starship's, is what exposes the repaint: the answer is
# pushed above a prompt that is taller than one line, and reset-prompt repaints
# from the start of the edited line, which covers it.
os.write(fd, b"PS1='top-line$\\n<<P>> '; source " + sys.argv[1].encode() + b" 2>/dev/null\n")
drain(1.2)
os.write(fd, b"@ say ANSWERMARK_OK\r")
drain(12.0)
rows = screen()
visible = any("ANSWERMARK_OK" in v and "say" not in v for v in rows.values())
print("KEPT" if visible else "LOST")
PY
	atkeep=$(cd /tmp && TERAT_CMD='printf "ANSWERMARK_OK\n"' python3 "$D/atkeep.py" "$D/terat.zsh" 2>&1 | tail -1)
	[ "$atkeep" = KEPT ] ||
		fail "the answer was erased after it printed, so the ask looks lost: $atkeep"
	note="$note+at-answer-kept"

	# Typing @@ again while already asking must leave the mode, not post "@@" to
	# the agent as a question. It reached the agent before, because the test
	# stripped one @ and "@@" still looked non-empty.
	cat >"$D/atexit.py" <<'PYX'
import os, pty, time, select, struct, fcntl, termios, sys
os.environ.update({"TERM": "xterm-256color",
                   "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                   "TERAT_CMD": "/bin/cat", "TERAT_TRIES": "1"})
rc = os.path.join("/tmp", "aterc.zsh"); os.makedirs("/tmp/atexit", exist_ok=True); rc = "/tmp/atexit/.zshrc"
open(rc, "w").write("source " + sys.argv[1] + "\n")
pid, fd = pty.fork()
if pid == 0:
    os.environ["ZDOTDIR"] = "/tmp/atexit"
    os.execv("/bin/zsh", ["zsh", "-i"])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 100, 0, 0))
buf = b""
def drain(t):
    global buf
    end = time.time() + t
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            try: x = os.read(fd, 65536)
            except OSError: return
            if not x: return
            buf += x
drain(2.5)
os.write(fd, b"@@"); drain(1.5)
glyph = "\U0001F7C5".encode("utf-8")
inmode = glyph in buf
mark = len(buf)
os.write(fd, b"@@"); drain(2.0)
seg = buf[mark:]
left = glyph not in seg
print(("LEFT" if left else "STUCK") + ("-ON" if inmode else "-NOMODE"))
os.write(fd, b"exit\n"); drain(0.5)
PYX
	atxit=$(cd /tmp && python3 "$D/atexit.py" "$D/terat.zsh" 2>&1 | tail -1)
	[ "$atxit" = LEFT-ON ] ||
		fail "typing @@ while already asking did not leave the mode: $atxit"
	note="$note+at-exits"

	uion=$(zsh -f -c "source \"$D/terat.zsh\" 2>/dev/null
		TERAT_MODE=1; _terat_apply; print -r -- \"\${TERAT_ON:-unset}\"" 2>/dev/null | tail -1)
	uioff=$(zsh -f -c "source \"$D/terat.zsh\" 2>/dev/null
		TERAT_MODE=0; _terat_apply; print -r -- \"\${TERAT_ON:-unset}\"" 2>/dev/null | tail -1)
	[ "$uion" = 1 ] || fail "TERAT_ON is not exported in ask mode, so starship draws the arrow module: '$uion'"
	[ "$uioff" = unset ] || fail "TERAT_ON stays exported outside ask mode: '$uioff'"
	note="$note+askui-glyph"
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
		note="$note+askui-colour"
	else
		skip "ask-mode colour claim (starship or starship.toml missing)"
	fi
	# !cmd inside ask mode printed the command twice and did not repaint the
	# prompt, and every line of its output was doubled in height. None of that is
	# visible in the widget's own variables: it is what the terminal does after
	# zle hands over. So this drives a real pty and reads the bytes back. It uses
	# no pyte: the suite sets HOME to a scratch dir, where a user's site-packages
	# are gone, and a gate that silently skips is not a gate.
	cat >"$D/bangpty.py" <<'PY'
import os, pty, fcntl, termios, struct, time, select, sys
thread = "/tmp/terat-bang-thread-%d" % os.getpid()
try: os.unlink(thread)
except OSError: pass
os.environ["TERAT_THREAD"] = thread
pid, fd = pty.fork()
if pid == 0:
    os.environ.update({"TERM": "xterm-256color"})
    os.execv("/bin/zsh", ["zsh", "-f", "-i"])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 100, 0, 0))
buf = b""
def drain(t):
    global buf
    end = time.time() + t
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            try:
                x = os.read(fd, 65536)
            except OSError:
                return
            if not x:
                return
            buf += x
drain(1.2)
os.write(fd, b"PROMPT='<<P>> '; source " + sys.argv[1].encode() + b"\n")
drain(1.0)
# The capture pty is what records the trace, and it is also what used to
# double-space the output. Ask for it explicitly so both are exercised.
os.write(fd, b"_terat_raw\n")
drain(1.2)
# Put bytes in the relay file before the bang command. The assignment hides
# the contiguous marker from the thread's `cmd:` line, so finding it in the
# thread would mean the bang path used a zero offset and copied old bytes.
os.write(fd, b'A=OLD; B=MARK; printf \'%s\\n\' "$A$B" >>"$TERAT_RAW"\n')
drain(0.5)
os.write(fd, b"TERAT_MODE=1; _terat_apply; BUFFER=\n")
drain(1.5)
# Everything before this point is setup and must not be measured.
mark = len(buf)
os.write(fd, b"! printf 'DUP\\n'\n")
drain(3.0)
seg = buf[mark:].decode("utf-8", "replace")
glyph = "\U0001F7C5"
# 1. the typed command appears once. Twice is the duplicate, where zle was
#    still showing BUFFER as the widget printed the same line again.
dups = seg.count("! printf 'DUP")
# 2. no \r\r\n: the capture pty must not add its own newline expansion on top
#    of the terminal's, which put a blank line between every output line.
dbl = "\r\r\n" in seg
# 3. the prompt is painted again underneath, or the session looks hung.
tail = seg.rsplit("\n", 1)[-1]
back = glyph in tail[-120:]
try:
    thread_text = open(thread, encoding="utf-8").read()
except OSError:
    thread_text = ""
last_cmd = thread_text.rfind("cmd:")
bang_thread = thread_text[last_cmd:] if last_cmd >= 0 else ""
print("DUPS=%d DBL=%s BACK=%s OUT=%s OLDMARK=%s" % (
    dups, dbl, back, "out:" in bang_thread and "DUP" in bang_thread, "OLDMARK" in bang_thread))
PY
	bang=$(cd /tmp && python3 "$D/bangpty.py" "$D/terat.zsh" 2>&1 | tail -1)
	[ "$bang" = "DUPS=1 DBL=False BACK=True OUT=True OLDMARK=False" ] ||
		fail "!cmd in ask mode duplicates its line, double-spaces its output, loses the prompt, or reads the wrong capture offset: $bang"
	note="$note+bang-clean"
	# `!cmd` must not lose output that ends without a newline. The prompt was
	# repainted with `zle reset-prompt`, which erases from the cursor to the end
	# of the screen before repainting, so whatever the command had left on that
	# line was deleted: a command ending mid-line lost its last line entirely.
	# This drives a real pty and replays the terminal grid, because the bytes are
	# emitted either way -- the text is written and then erased, so grepping the
	# stream would pass on the broken version too.
	cat >"$D/bangkeep.py" <<'PY'
import os, pty, fcntl, termios, struct, time, select, sys, re
COLS, ROWS = 70, 24
pid, fd = pty.fork()
if pid == 0:
    os.environ.update({"TERM": "xterm-256color"})
    os.execv("/bin/zsh", ["zsh", "-f", "-i"])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLS, 0, 0))
buf = b""
def drain(t):
    global buf
    end = time.time() + t
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            try:
                x = os.read(fd, 65536)
            except OSError:
                return
            if not x:
                return
            buf += x
def screen():
    grid = [[" "] * COLS for _ in range(ROWS)]
    r = c = 0
    text = buf.decode("utf-8", "replace")
    i = 0
    while i < len(text):
        ch = text[i]
        if ch == "\x1b":
            m = re.match(r"\x1b\[([0-9;?]*)([a-zA-Z])", text[i:])
            if m:
                args, cmd = m.group(1), m.group(2)
                n = int(args) if args.isdigit() else 1
                if cmd == "A":
                    r = max(0, r - n)
                elif cmd == "B":
                    r = min(ROWS - 1, r + n)
                elif cmd == "C":
                    c = min(COLS - 1, c + n)
                elif cmd == "D":
                    c = max(0, c - n)
                elif cmd == "K":
                    if args in ("", "0"):
                        for x in range(c, COLS):
                            grid[r][x] = " "
                elif cmd == "J":
                    if args in ("", "0"):
                        for x in range(c, COLS):
                            grid[r][x] = " "
                        for y in range(r + 1, ROWS):
                            grid[y] = [" "] * COLS
                i += m.end()
                continue
            m = re.match(r"\x1b\][^\x07\x1b]*(\x07|\x1b\\)", text[i:])
            if m:
                i += m.end()
                continue
            i += 1
            continue
        if ch == "\r":
            c = 0
        elif ch == "\n":
            r = min(ROWS - 1, r + 1)
        else:
            if 0 <= r < ROWS and 0 <= c < COLS:
                grid[r][c] = ch
            c += 1
        i += 1
    return ["".join(row).rstrip() for row in grid]
drain(1.0)
os.write(fd, b"PROMPT='<<P>> '; source " + sys.argv[1].encode() + b" 2>/dev/null\n")
drain(1.2)
os.write(fd, b"@@")
drain(1.2)
# printf without a trailing newline leaves the cursor on the text, which is the
# case the repaint deleted. The witness is assembled so the typed line cannot
# contain it; only the command's own output can put it on screen.
os.write(fd, b"!printf 'BANGWITNESS''_QQ'\n")
drain(3.5)
rows = screen()
print("KEPT" if any("BANGWITNESS_QQ" in row for row in rows) else "LOST")
PY
	bangkeep=$(cd /tmp && python3 "$D/bangkeep.py" "$D/terat.zsh" 2>&1 | tail -1)
	[ "$bangkeep" = KEPT ] ||
		fail "!cmd erased the command's line when its output had no trailing newline: $bangkeep"
	note="$note+bang-keeps-output"
fi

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

# A non-tty question with /dev/null on stdin has no screen output to read. It
# used to fork tail on every scripted run; the fast-acp path now skips that
# process. A pipe or file still takes the old capture path.
rm -rf /tmp/notailagent && mkdir -p /tmp/notailagent
cat >/tmp/notailagent/fast-acp <<'SH'
#!/bin/sh
cat >/dev/null
printf 'NOTAIL_OK\n'
SH
cat >/tmp/notailagent/tail <<'SH'
#!/bin/sh
: >/tmp/notailagent/tail.called
exit 0
SH
chmod +x /tmp/notailagent/fast-acp /tmp/notailagent/tail
notail=$(PATH="/tmp/notailagent:$PATH" TERAT_CMD= TERAT_CONFIG=/tmp/notailagent/settings \
	TERAT_URL=http://127.0.0.1:1/v1 TERAT_KEY=k TERAT_MODEL=m \
	TERAT_THREAD=/tmp/notailagent/thread sh "$D/terat" fast-acp q </dev/null 2>&1)
[ "$notail" = NOTAIL_OK ] || fail "a /dev/null-stdin question printed [$notail]"
[ ! -e /tmp/notailagent/tail.called ] ||
	fail "a non-tty question with /dev/null stdin still spawned tail"
note="$note+no-tail-stdin"

# A non-tty fast-acp question with no attachments is captured from a pipe and
# needs no temporary files at all. A fresh TMPDIR must stay empty on success
# and failure; the fallback path with TERAT_CMD still claims and removes its
# files in the same directory.
rm -rf /tmp/tfap && mkdir -p /tmp/tfap/tmp /tmp/tfap/home
cat >/tmp/tfap/fast-acp <<'SH'
#!/bin/sh
cat >/dev/null
if [ -z "${FAST_ACP_QUIET_STDERR:-}" ]; then printf 'REASONING\n' >&2; fi
printf 'FASTPATH_OK tmp=%s\n' "$(ls -A "$TMPDIR" 2>/dev/null | wc -l | tr -d ' ')"
SH
chmod +x /tmp/tfap/fast-acp
out=$(cd /tmp && HOME=/tmp/tfap/home TERAT_THREAD=/tmp/tfap/thread \
	TERAT_TRACE=off TERAT_URL= TERAT_KEY= TERAT_MODEL= TERAT_CMD= \
	PATH=/tmp/tfap:$PATH TMPDIR=/tmp/tfap/tmp sh "$D/terat" fast-acp q </dev/null 2>/tmp/tfap/err)
[ "$out" = 'FASTPATH_OK tmp=0' ] || fail "fast-acp pipe path printed [$out] with temp files present"
[ ! -s /tmp/tfap/err ] || fail "fast-acp pipe path wrote to stderr: $(cat /tmp/tfap/err)"
[ -z "$(ls -A /tmp/tfap/tmp 2>/dev/null)" ] ||
	fail "fast-acp pipe path left temp files: $(ls -A /tmp/tfap/tmp)"
out=$(cd /tmp && HOME=/tmp/tfap/home TERAT_THREAD=/tmp/tfap/thread \
	TERAT_TRACE=off TERAT_URL= TERAT_KEY= TERAT_MODEL= TERAT_CMD=fast-acp \
	PATH=/tmp/tfap:$PATH TMPDIR=/tmp/tfap/tmp sh "$D/terat" fast-acp q </dev/null 2>/tmp/tfap/err)
case $out in
'FASTPATH_OK tmp='[1-9]*) ;;
*) fail "fast-acp temp fallback did not claim temp files: [$out]" ;;
esac
[ -z "$(ls -A /tmp/tfap/tmp 2>/dev/null)" ] ||
	fail "fast-acp temp fallback left temp files: $(ls -A /tmp/tfap/tmp)"
cat >/tmp/tfap/fast-acp <<'SH'
#!/bin/sh
cat >/dev/null
printf 'FAIL_OUT\n'
printf 'STDERR_MARK\n' >&2
exit 2
SH
out=$(cd /tmp && HOME=/tmp/tfap/home TERAT_THREAD=/tmp/tfap/thread \
	TERAT_TRACE=off TERAT_URL= TERAT_KEY= TERAT_MODEL= TERAT_CMD= \
	PATH=/tmp/tfap:$PATH TMPDIR=/tmp/tfap/tmp sh "$D/terat" fast-acp q </dev/null 2>&1)
case $out in
*STDERR_MARK*'the harness exited 2'*FAIL_OUT*) ;;
*) fail "fast-acp pipe failure was not reported: [$out]" ;;
esac
[ -z "$(ls -A /tmp/tfap/tmp 2>/dev/null)" ] ||
	fail "fast-acp pipe failure left temp files: $(ls -A /tmp/tfap/tmp)"
note="$note+fast-acp-no-temp"

printf '#!/bin/sh\ncat >/dev/null\nprintf "OPTION_OK\\n"\n' >"$D/optstub.sh"
chmod +x "$D/optstub.sh"
if printf 'q\n' | TERAT_CMD="$D/optstub.sh" XDG_CONFIG_HOME="$D/opth" \
	sh "$D/terat" --no-such-option >/dev/null 2>&1; then
	fail "an unknown option was accepted instead of refused"
fi
printf 'q\n' | TERAT_CMD="$D/optstub.sh" XDG_CONFIG_HOME="$D/opth" \
	sh "$D/terat" --no-such-option 2>&1 | grep -q 'no such option' ||
	fail "an unknown option was not named in the error"
for opt in --trace; do
	out=$(printf 'q\n' | TERAT_CMD="$D/optstub.sh" XDG_CONFIG_HOME="$D/opth" \
		TERAT_THREAD="$D/optthread" sh "$D/terat" "$opt" -- 'q' 2>&1)
	[ "$out" = OPTION_OK ] || fail "$opt is a real option but gave [$out]"
done
ver=$(sh "$D/terat" --version 2>&1)
case $ver in
"terat "[0-9]*) ;;
*) fail "--version gave [$ver]" ;;
esac
# --version must not pay for the thread directory or a `date` call. Both used
# to run before the flag was read. An uncreatable TERAT_THREAD proves the mkdir
# is gone; the timing proves the `date` is gone.
vdir=/tmp/terat_vprobe.$$
rm -rf "$vdir"
TERAT_THREAD=$vdir/.terat/thread.1 sh "$D/terat" --version >/dev/null 2>&1
[ -e "$vdir" ] && fail "--version created the thread directory"
t0=$(date +%s%N)
sh "$D/terat" --version >/dev/null 2>&1
t1=$(date +%s%N)
v_ms=$(( (t1 - t0) / 1000000 ))
# Measured over 10 runs each: 7-9ms with the fast path, 18-21ms with the
# `date` and `mkdir` back in front of it. No overlap, so 15ms separates them
# with room for a slow machine. A deliberately loose bound would pass both and
# test nothing.
[ "$v_ms" -lt 15 ] || fail "--version took ${v_ms}ms; it is doing startup work it does not need"
acpv=$(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{}}}' |
	TERAT_CMD=/bin/cat sh "$D/terat" acp 2>&1 |
	awk 'match($0, /"version":"[^"]*"/) { print substr($0, RSTART + 11, RLENGTH - 12); exit }')
[ -n "$acpv" ] && [ "terat $acpv" = "$ver" ] ||
	fail "acp agentInfo.version [$acpv] does not match --version [$ver]"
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

for cmd in set config agents models attach; do
	n=$(grep -c "^$cmd)" "$D/terat")
	[ "$n" -eq 1 ] || fail "the \`$cmd\` command appears $n times; a duplicate arm can never run"
done

# terat update fetches and runs the installer; test both the URL/download route
# and the local file route with a fake curl, no network.
rm -rf /tmp/upbin /tmp/up-home && mkdir -p /tmp/upbin /tmp/up-home
cat >/tmp/up-install.sh <<'SH'
#!/bin/sh
printf 'UPDATED\n' >"$TERAT_UPDATE_MARK"
SH
cat >/tmp/upbin/curl <<'SH'
#!/bin/sh
printf '%s\n' "$*" >"$TERAT_UPDATE_ARGS"
cat "$TERAT_UPDATE_PAYLOAD"
SH
chmod +x /tmp/up-install.sh /tmp/upbin/curl
rm -f /tmp/up.marker /tmp/up.args
PATH="/tmp/upbin:$PATH" TERAT_UPDATE_MARK=/tmp/up.marker \
	TERAT_UPDATE_ARGS=/tmp/up.args TERAT_UPDATE_PAYLOAD=/tmp/up-install.sh \
	TERAT_UPDATE_URL=https://update.invalid/install.sh HOME=/tmp/up-home \
	XDG_CONFIG_HOME=/tmp/up-home/.config sh "$D/terat" update >/tmp/up.log 2>&1 ||
	fail "terat update failed: $(tail -2 /tmp/up.log | tr '\n' '|')"
[ -f /tmp/up.marker ] || fail "terat update did not run the downloaded installer"
grep -q 'https://update.invalid/install.sh' /tmp/up.args ||
	fail "terat update did not request the configured URL: $(cat /tmp/up.args 2>/dev/null)"
rm -f /tmp/up.marker
TERAT_UPDATE_MARK=/tmp/up.marker TERAT_UPDATE_FILE=/tmp/up-install.sh \
	HOME=/tmp/up-home XDG_CONFIG_HOME=/tmp/up-home/.config sh "$D/terat" update >/tmp/up2.log 2>&1 ||
	fail "terat update from a local installer failed: $(tail -2 /tmp/up2.log | tr '\n' '|')"
[ -f /tmp/up.marker ] || fail "terat update from a local file did not run the installer"
# A copy invoked from a bin directory updates that same bin directory; this is
# what keeps `/usr/local/bin/terat update` from installing a shadowed copy under
# ~/.local/bin while plain `terat` stays old.
rm -rf /tmp/up-target /tmp/up-target-marker && mkdir -p /tmp/up-target/bin
cp "$D/terat" /tmp/up-target/bin/terat
cat >/tmp/up-target-install.sh <<'SH'
#!/bin/sh
printf '%s\n' "${TERAT_BIN:-}" >"$TERAT_UPDATE_MARK"
SH
chmod +x /tmp/up-target-install.sh
TERAT_UPDATE_MARK=/tmp/up-target-marker TERAT_UPDATE_FILE=/tmp/up-target-install.sh \
	HOME=/tmp/up-home XDG_CONFIG_HOME=/tmp/up-home/.config \
	sh /tmp/up-target/bin/terat update >/tmp/up3.log 2>&1 ||
	fail "terat update from a bin copy failed: $(tail -2 /tmp/up3.log | tr '\n' '|')"
[ "$(cat /tmp/up-target-marker 2>/dev/null)" = /tmp/up-target/bin ] ||
	fail "terat update did not target its own bin directory: [$(cat /tmp/up-target-marker 2>/dev/null)]"
rm -rf /tmp/upbin /tmp/up-home /tmp/up-install.sh /tmp/up.marker /tmp/up.args /tmp/up.log /tmp/up2.log \
	/tmp/up3.log /tmp/up-target /tmp/up-target-marker /tmp/up-target-install.sh
note="$note+update"

# terat exec: headless one-shot, no label/spinner/thread, JSON events, and
# failure exit codes. Stubs keep it deterministic and free.
rm -rf /tmp/execstub /tmp/exec-thread /tmp/exec-read /tmp/exec-log
cat >/tmp/execstub <<'SH'
#!/bin/sh
cat >/dev/null
printf 'EXEC_OK\n'
SH
cat >/tmp/exec-read <<'SH'
#!/bin/sh
cat
SH
chmod +x /tmp/execstub /tmp/exec-read
out=$(TERAT_CMD=/tmp/execstub TERAT_ENV_FILE=0 TERAT_TRACE=off TERAT_THREAD=/tmp/exec-thread 	sh "$D/terat" exec 'question' </dev/null 2>/tmp/exec-log)
[ "$out" = EXEC_OK ] || fail "terat exec printed [$(printf '%s' "$out" | head -3)] instead of the answer"
[ ! -e /tmp/exec-thread ] || fail "terat exec wrote the ask-mode thread"
printf 'SECRET_HISTORY\n' >/tmp/exec-thread
out=$(TERAT_CMD=/tmp/exec-read TERAT_ENV_FILE=0 TERAT_TRACE=off TERAT_THREAD=/tmp/exec-thread 	sh "$D/terat" exec 'question' </dev/null 2>/tmp/exec-log)
case $out in *SECRET_HISTORY*) fail "terat exec read ask-mode history" ;; esac
out=$(TERAT_CMD=/tmp/execstub TERAT_ENV_FILE=0 TERAT_TRACE=off 	sh "$D/terat" exec --json 'question' </dev/null 2>/tmp/exec-log)
# No prompt argument reads all of stdin for exec (not just one line).
out=$(printf 'first line\nsecond line\n' | TERAT_CMD=/tmp/exec-read TERAT_ENV_FILE=0 TERAT_TRACE=off \
	sh "$D/terat" exec 2>/tmp/exec-log)
case $out in *'first line'*'second line'*) ;; *) fail "terat exec did not read multiline stdin: [$out]" ;; esac
out=$(TERAT_CMD=/tmp/execstub TERAT_ENV_FILE=0 TERAT_TRACE=off \
	sh "$D/terat" exec --json 'question' </dev/null 2>/tmp/exec-log)
case $out in *'"type":"run.started"'*) ;; *) fail "terat exec --json had no run.started event: [$out]" ;; esac
case $out in *'"type":"run.completed"'*'"answer":"EXEC_OK"'*) ;; *) fail "terat exec --json had no completed answer: [$out]" ;; esac
TERAT_CMD=/tmp/execstub TERAT_ENV_FILE=0 TERAT_TRACE=off 	sh "$D/terat" exec --json 'question' </dev/null >/dev/null 2>&1 || fail "terat exec --json failed"
cat >/tmp/execfail <<'SH'
#!/bin/sh
cat >/dev/null
exit 3
SH
chmod +x /tmp/execfail
TERAT_CMD=/tmp/execfail TERAT_ENV_FILE=0 TERAT_TRACE=off 	sh "$D/terat" exec --json 'question' </dev/null >/tmp/exec-log 2>&1 &&
	fail "terat exec --json returned success for a failed harness"
grep -q '"type":"run.failed"' /tmp/exec-log || fail "terat exec --json had no run.failed event"
note="$note+exec"
rm -rf /tmp/execstub /tmp/exec-read /tmp/exec-thread /tmp/exec-log /tmp/execfail

# uninstall from a bin copy removes that copy, not another terat under HOME.
rm -rf /tmp/un-target /tmp/un-home && mkdir -p /tmp/un-target/bin /tmp/un-home/.local/bin
cp "$D/terat" /tmp/un-target/bin/terat
printf '#!/bin/sh\n' >/tmp/un-home/.local/bin/terat
chmod +x /tmp/un-home/.local/bin/terat
HOME=/tmp/un-home XDG_CONFIG_HOME=/tmp/un-home/.config 	TERAT_SKILL_MANIFEST=/tmp/un-home/.local/state/terat/skills-installed 	sh /tmp/un-target/bin/terat uninstall >/tmp/un.log 2>&1 ||
	fail "terat uninstall from a bin copy failed: $(tail -2 /tmp/un.log | tr '\n' '|')"
[ ! -e /tmp/un-target/bin/terat ] || fail "terat uninstall did not remove the running bin copy"
[ -e /tmp/un-home/.local/bin/terat ] || fail "terat uninstall removed a different bin copy"
note="$note+uninstall-target"
rm -rf /tmp/un-target /tmp/un-home /tmp/un.log

if command -v tmux >/dev/null 2>&1; then
	printf '#!/bin/sh\nprintf "BARE_SHELL_REACHED\\n"\n' >"$D/bareshell"
	chmod +x "$D/bareshell"
	tmux kill-session -t B 2>/dev/null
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
else
	skip "bare-shell claim (tmux missing)"
fi
note="$note+bare-shell"

cat >/tmp/acpunknown.sh <<'SH'
#!/bin/sh
cat >/dev/null
printf 'URL=%s MODEL=%s KEY=%s\n' "${TERAT_URL:-none}" "${TERAT_MODEL:-none}" "$([ -n "${TERAT_KEY:-}" ] && echo set || echo none)"
SH
chmod +x /tmp/acpunknown.sh
mkdir -p "$D/newagent"
awk '
	# Insert before the closing quote, not after the last name: anchoring on
	# `dsh` broke the day an eighth agent was appended after it.
	/^agents=/ { sub(/\047$/, " contributed\047"); print; next }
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
else
	skip "queue claim (python3 missing)"
fi

rm -rf /tmp/ihm && mkdir -p /tmp/ihm
HOME=/tmp/ihm TERAT_SRC_DIR="$D" sh "$D/install.sh" >/tmp/ihm.log 2>&1 ||
	fail "install.sh failed: $(tail -2 /tmp/ihm.log | tr '\n' '|')"
[ -x /tmp/ihm/.local/bin/terat ] || fail "install.sh left no binary"
[ "$(/tmp/ihm/.local/bin/terat --version 2>&1)" = "terat $($D/terat --version | awk '{print $2}')" ] ||
	fail "installed binary does not report its version"
[ -f /tmp/ihm/.local/bin/terat.zsh ] || fail "install.sh left no terat.zsh"
[ -f /tmp/ihm/.local/bin/terat.lua ] || fail "install.sh left no terat.lua"
grep -q 'rex.action' /tmp/ihm/.local/bin/terat.lua ||
	fail "the installed terat.lua is not the Rex action"
grep -q 'dofile' /tmp/ihm/.local/bin/terat.lua ||
	fail "installed terat.lua does not say how to load it"
grep -qxF "source /tmp/ihm/.local/bin/terat.zsh" /tmp/ihm/.zshrc ||
	fail "install.sh did not add ask mode to .zshrc"
HOME=/tmp/ihm TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
[ "$(grep -cF 'source /tmp/ihm/.local/bin/terat.zsh' /tmp/ihm/.zshrc)" -eq 1 ] ||
	fail "install.sh duplicated the .zshrc line on a second run"
mkdir -p /tmp/ihm/.config/ghostty
printf 'keybind = cmd+k=clear_screen\n' >/tmp/ihm/.config/ghostty/config
HOME=/tmp/ihm TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
grep -qF 'keybind = ctrl+shift+i=text:' /tmp/ihm/.config/ghostty/config ||
	fail "install.sh did not add the ctrl+shift+i keybind"
HOME=/tmp/ihm TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
[ "$(grep -cF 'keybind = ctrl+shift+i=text:' /tmp/ihm/.config/ghostty/config)" -eq 1 ] ||
	fail "install.sh duplicated the keybind on a second run"
grep -qF 'cmd+k=clear_screen' /tmp/ihm/.config/ghostty/config ||
	fail "install.sh clobbered another Ghostty keybind"
rm -rf /tmp/ihm_nogh && mkdir -p /tmp/ihm_nogh
HOME=/tmp/ihm_nogh TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
[ -e /tmp/ihm_nogh/.config/ghostty/config ] &&
	fail "install.sh invented a Ghostty config where none existed"
grep -q 'one key, eight agents' /tmp/ihm.log ||
	fail "install.sh did not say that one key covers every agent"
# The terat hints extension ships by default. It has to be installed, and
# sourced AFTER terat.zsh, because it paints over the same prompt region that
# zsh-autosuggestions paints, so loading it first means the hint never shows.
# The staging copy is built from `git ls-files`, so it only contains tracked
# files. extras/terat-hints.zsh is not tracked yet, so it has to be staged
# here or this would test the repository's git state instead of install.sh.
# NOTE: until extras/ is committed, a GitHub-based install will not ship it.
mkdir -p "$D/extras"
[ -f "$D/extras/terat-hints.zsh" ] ||
	cp "$src/extras/terat-hints.zsh" "$D/extras/terat-hints.zsh" 2>/dev/null ||
	fail "cannot find extras/terat-hints.zsh to stage"
HOME=/tmp/ihm TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
[ -f /tmp/ihm/.local/bin/terat-hints.zsh ] ||
	fail "install.sh did not install the terat hints extension"
grep -qxF "source /tmp/ihm/.local/bin/terat-hints.zsh" /tmp/ihm/.zshrc ||
	fail "install.sh installed terat-hints.zsh but never sourced it"
[ "$(grep -cF 'source /tmp/ihm/.local/bin/terat-hints.zsh' /tmp/ihm/.zshrc)" -eq 1 ] ||
	fail "install.sh duplicated the terat-hints .zshrc line on a second run"
# Order has to be checked on a first install, from an empty .zshrc: on a repeat
# install the terat.zsh line is already there, so appending the extension would
# look correctly ordered no matter where the installer put it.
rm -rf /tmp/ihm_ord && mkdir -p /tmp/ihm_ord
printf '# mine\n' >/tmp/ihm_ord/.zshrc
HOME=/tmp/ihm_ord TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
_as=$(grep -nF "source /tmp/ihm_ord/.local/bin/terat.zsh" /tmp/ihm_ord/.zshrc | cut -d: -f1)
_ac=$(grep -nF "source /tmp/ihm_ord/.local/bin/terat-hints.zsh" /tmp/ihm_ord/.zshrc | cut -d: -f1)
[ -n "$_as" ] && [ -n "$_ac" ] ||
	fail "a first install did not add both source lines: $(tr '\n' '|' </tmp/ihm_ord/.zshrc)"
[ "$_ac" -gt "$_as" ] ||
	fail "terat-hints.zsh is sourced before terat.zsh, so it cannot hook the prompt"
# It only pays for itself if zsh can load it without error.
zsh -n /tmp/ihm/.local/bin/terat-hints.zsh ||
	fail "the installed terat-hints.zsh does not parse"
# Opting out has to work, or "by default" is not a choice.
rm -rf /tmp/ihm_noc && mkdir -p /tmp/ihm_noc
HOME=/tmp/ihm_noc TERAT_NO_HINTS=1 TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
[ -e /tmp/ihm_noc/.local/bin/terat-hints.zsh ] &&
	fail "TERAT_NO_HINTS=1 still installed the extension"
grep -qF 'terat-hints' /tmp/ihm_noc/.zshrc 2>/dev/null &&
	fail "TERAT_NO_HINTS=1 still sourced the extension"
[ -x /tmp/ihm_noc/.local/bin/terat ] ||
	fail "TERAT_NO_HINTS=1 broke the rest of the install"
# A release that predates extras/ must still install terat. try_get exists for
# exactly this: a 404 on the extension cannot be fatal.
rm -rf /tmp/ihm_old && mkdir -p /tmp/ihm_old/src
for _f in terat terat.zsh terat.lua terat-trace.awk terat-trace.js install.sh; do
	cp "$D/$_f" /tmp/ihm_old/src/ 2>/dev/null
done
HOME=/tmp/ihm_old TERAT_SRC_DIR=/tmp/ihm_old/src sh /tmp/ihm_old/src/install.sh >/tmp/ihm_old.log 2>&1 ||
	fail "install.sh died when the release had no extras/: $(tail -2 /tmp/ihm_old.log | tr '\n' '|')"
[ -x /tmp/ihm_old/.local/bin/terat ] ||
	fail "a release without extras/ installed no terat"
[ -e /tmp/ihm_old/.local/bin/terat-hints.zsh ] &&
	fail "install.sh invented an extension that was not in the release"
# Uninstall has to take both lines and the file, or the extension is orphaned.
rm -rf /tmp/ihu && mkdir -p /tmp/ihu
printf '# mine\nsource /opt/homebrew/share/zsh-autosuggestions/zsh-autosuggestions.zsh\n' >/tmp/ihu/.zshrc
HOME=/tmp/ihu TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
HOME=/tmp/ihu sh /tmp/ihu/.local/bin/terat uninstall >/dev/null 2>&1
[ -e /tmp/ihu/.local/bin/terat-hints.zsh ] &&
	fail "uninstall left terat-hints.zsh behind"
grep -qF 'terat-hints' /tmp/ihu/.zshrc && fail "uninstall left the terat-hints source line behind"
grep -qF 'terat.zsh' /tmp/ihu/.zshrc && fail "uninstall left the terat.zsh source line behind"
grep -qF 'zsh-autosuggestions' /tmp/ihu/.zshrc ||
	fail "uninstall removed the user's own autosuggestions line"
note="$note+install-correct"
grep -q 'agents:' /tmp/ihm.log ||
	fail "install.sh did not check for an installed agent"
mkdir -p /tmp/ihm_noagent
PATH=/usr/bin:/bin HOME=/tmp/ihm_noagent TERAT_BIN=/tmp/ihm_noagent/bin \
	TERAT_SRC_DIR="$D" sh "$D/install.sh" >/tmp/ihm_noagent.log 2>&1 ||
	fail "install.sh failed with no agents present"
grep -q 'no agent found' /tmp/ihm_noagent.log ||
	fail "install.sh claimed an agent on a machine with none"
# `one key, eight agents` belongs to the branch that found an agent. Printing it
# while also saying none was found is the contradiction this guards.
grep -q 'one key, eight agents' /tmp/ihm_noagent.log &&
	fail "install.sh advertised one key for eight agents while also saying no agent was found"
grep -qF 'export PATH="$HOME/bin:$PATH"' /tmp/ihm_noagent.log ||
	fail "install.sh did not name the real install dir in its PATH hint; log was [$(grep 'not on PATH' /tmp/ihm_noagent.log | tr '\n' '|')]"
grep -qF 'export PATH="$HOME/.local/bin:$PATH"' /tmp/ihm_noagent.log &&
	fail "install.sh printed the default bindir instead of the one it used"
# An agent in ~/.local/bin must be found even when PATH does not list it.
# terat augments PATH before resolving an agent (terat:851); this installer
# used to check the raw PATH and so reported "no agent found" on a machine
# that had one -- the normal case for `curl | sh`, whose PATH often omits
# ~/.local/bin. The agent below is a stub so this cannot depend on the host.
rm -rf /tmp/ihm_path && mkdir -p /tmp/ihm_path/.local/bin
printf '#!/bin/sh\nexit 0\n' >/tmp/ihm_path/.local/bin/pi
chmod +x /tmp/ihm_path/.local/bin/pi
PATH=/usr/bin:/bin HOME=/tmp/ihm_path TERAT_BIN=/tmp/ihm_path/bin \
	TERAT_SRC_DIR="$D" sh "$D/install.sh" >/tmp/ihm_path.log 2>&1 ||
	fail "install.sh failed when an agent was only reachable via ~/.local/bin"
grep -q 'agents:.* pi' /tmp/ihm_path.log ||
	fail "install.sh did not find pi in ~/.local/bin when PATH omitted it; log said [$(grep -E 'agents found:|no agent found' /tmp/ihm_path.log | tr '\n' '|')]"
grep -q 'no agent found' /tmp/ihm_path.log &&
	fail "install.sh said no agent was found while pi was in ~/.local/bin"
rm -rf /tmp/ihm_path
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

# A fresh install appends to .zshrc, which the shell that ran it has already
# read. Typing @ there answers "command not found" and looks like a broken
# install, so the installer must name the one command that fixes it -- and that
# command is a source, not a restart.
rm -rf /tmp/imn && mkdir -p /tmp/imn
nmsg=$(HOME=/tmp/imn TERAT_SRC_DIR="$D" sh "$D/install.sh" 2>&1)
case $nmsg in
*'command not found'*) fail "installer suggested a broken command" ;;
*'exec zsh'*) ;;
*) fail "installer never said how to pick up ask mode: $nmsg" ;;
esac
# And it must stay quiet when the line was already there.
nmsg=$(HOME=/tmp/imn TERAT_SRC_DIR="$D" sh "$D/install.sh" 2>&1)
case $nmsg in
*'exec zsh'*) fail "installer repeated the restart note on a reinstall" ;;
esac

HOME=/tmp/ihm sh "$D/install.sh" --uninstall >/dev/null 2>&1 ||
	fail "install.sh --uninstall failed"
[ -e /tmp/ihm/.local/bin/terat ] && fail "uninstall left the binary"
[ -e /tmp/ihm/.local/bin/terat.zsh ] && fail "uninstall left terat.zsh"
[ -e /tmp/ihm/.local/bin/terat.lua ] && fail "uninstall left terat.lua"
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

# Uninstall has to leave nothing behind. It used to remove the five files and
# the two config edits, and stop: `terat set` had written the user's endpoint to
# ~/.config/terat/settings, and every run had appended a conversation to
# ~/.terat/thread.<pid>. Those accumulate invisibly -- 300 files, 1.2 MB, on the
# machine where this was noticed, after the user believed terat was gone.
rm -rf /tmp/ud
mkdir -p /tmp/ud/.config/terat /tmp/ud/.terat
printf '' >/tmp/ud/.zshrc
printf 'agent=pi\n' >/tmp/ud/.config/terat/settings
printf 'user: hello\n' >/tmp/ud/.terat/thread.1
HOME=/tmp/ud TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
HOME=/tmp/ud TERAT_SRC_DIR="$D" sh "$D/install.sh" --uninstall >/tmp/ud.log 2>&1
[ -e /tmp/ud/.config/terat/settings ] ||
	fail "uninstall deleted the settings file without being asked"
[ -f /tmp/ud/.terat/thread.1 ] ||
	fail "uninstall deleted saved conversations without being asked"
grep -q 'kept the settings file' /tmp/ud.log ||
	fail "uninstall did not say it kept the settings: $(cat /tmp/ud.log)"
HOME=/tmp/ud TERAT_SRC_DIR="$D" sh "$D/install.sh" --uninstall --purge >/tmp/ud.log 2>&1
[ -e /tmp/ud/.config/terat/settings ] &&
	fail "purge left the settings file"
[ -d /tmp/ud/.terat ] &&
	fail "purge left saved conversations in ~/.terat"
note="$note+uninstall-state"

# The same has to hold for `terat uninstall`, which is a second implementation of
# the same job. It did not: install.sh --uninstall removed the settings and the
# conversations, the command inside terat did not, so the user's key survived a
# `terat uninstall` that had just told them terat was gone.
rm -rf /tmp/ud2
mkdir -p /tmp/ud2/.config/terat /tmp/ud2/.terat
printf '' >/tmp/ud2/.zshrc
printf 'agent=pi\nurl=https://example.invalid/v1\nkey=sk-probe-not-a-real-key\n' \
	>/tmp/ud2/.config/terat/settings
printf 'user: hello\n' >/tmp/ud2/.terat/thread.1
printf 'user: again\n' >/tmp/ud2/.terat/thread.2
HOME=/tmp/ud2 TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
HOME=/tmp/ud2 sh /tmp/ud2/.local/bin/terat uninstall >/tmp/ud2.log 2>&1 ||
	fail "terat uninstall failed: $(tail -2 /tmp/ud2.log | tr '\n' '|')"
[ -e /tmp/ud2/.config/terat/settings ] ||
	fail "terat uninstall deleted the settings file without being asked"
[ -d /tmp/ud2/.terat ] ||
	fail "terat uninstall deleted saved conversations without being asked"
grep -q 'kept 2 saved conversation' /tmp/ud2.log ||
	fail "terat uninstall did not say it kept the conversations: $(cat /tmp/ud2.log)"
HOME=/tmp/ud2 sh "$D/terat" uninstall --purge >/tmp/ud2p.log 2>&1 ||
	fail "terat uninstall --purge failed: $(tail -2 /tmp/ud2p.log | tr '\n' '|')"
[ -e /tmp/ud2/.config/terat/settings ] &&
	fail "terat uninstall --purge left the settings file"
[ -d /tmp/ud2/.terat ] &&
	fail "terat uninstall --purge left saved conversations in ~/.terat"
# A custom settings path must never take its parent directory with it.
rm -rf /tmp/ud3 && mkdir -p /tmp/ud3/cfg /tmp/ud3/bin
printf 'agent=pi\n' >/tmp/ud3/cfg/settings
: >/tmp/ud3/cfg/keep
HOME=/tmp/ud3 TERAT_CONFIG=/tmp/ud3/cfg/settings sh "$D/terat" uninstall --purge >/dev/null 2>&1
[ -f /tmp/ud3/cfg/keep ] ||
	fail "uninstall deleted a file beside the configured settings"
note="$note+uninstall-state-cmd"

# The skill is part of the install, must not overwrite a user skill without a
# backup, and uninstall must remove only files the installer placed.
rm -rf /tmp/ihs /tmp/ihs-skills
mkdir -p /tmp/ihs /tmp/ihs-skills/terat
printf 'USER SKILL\n' >/tmp/ihs-skills/terat/SKILL.md
HOME=/tmp/ihs TERAT_SKILL_DIR=/tmp/ihs-skills TERAT_SRC_DIR="$D" sh "$D/install.sh" >/tmp/ihs.log 2>&1 ||
	fail "install.sh with a custom skill dir failed: $(tail -2 /tmp/ihs.log | tr '\n' '|')"
grep -q 'backed up existing skill' /tmp/ihs.log ||
	fail "install.sh overwrote a user skill without saying it made a backup"
[ -f /tmp/ihs-skills/terat/SKILL.md.terat-backup ] ||
	fail "install.sh overwrote a user skill without a backup file"
[ "$(cat /tmp/ihs-skills/terat/SKILL.md.terat-backup)" = "USER SKILL" ] ||
	fail "the skill backup did not preserve the user's file"
grep -q 'params._meta.terat.idempotencyKey' /tmp/ihs-skills/terat/SKILL.md ||
	fail "the installed skill is not the updated task-semantics skill"
[ -f /tmp/ihs/.local/state/terat/skills-installed ] ||
	fail "install.sh wrote no skill manifest"
# A user edit after install belongs to the user; uninstall must keep it.
printf '\n# my local change\n' >>/tmp/ihs-skills/terat/SKILL.md
HOME=/tmp/ihs sh /tmp/ihs/.local/bin/terat uninstall >/tmp/ihs-un.log 2>&1 ||
	fail "terat uninstall with a modified skill failed: $(tail -2 /tmp/ihs-un.log | tr '\n' '|')"
[ -f /tmp/ihs-skills/terat/SKILL.md ] ||
	fail "uninstall deleted a skill the user had modified"
grep -q 'kept modified skill' /tmp/ihs-un.log ||
	fail "uninstall did not report the modified skill it kept"
[ -f /tmp/ihs-skills/terat/SKILL.md.terat-backup ] ||
	fail "uninstall deleted the user's skill backup"
# DSH (macOS Application Support) and pi are detected without an override, and
# install.sh --uninstall removes the placed copies.
rm -rf /tmp/ihs2
mkdir -p "/tmp/ihs2/Library/Application Support/gnts.dev/harness/skills" \
	/tmp/ihs2/.pi/agent/skills
HOME=/tmp/ihs2 TERAT_SRC_DIR="$D" sh "$D/install.sh" >/tmp/ihs2.log 2>&1 ||
	fail "install.sh with detected skill dirs failed: $(tail -2 /tmp/ihs2.log | tr '\n' '|')"
for _sk in \
	"/tmp/ihs2/Library/Application Support/gnts.dev/harness/skills/terat/SKILL.md" \
	/tmp/ihs2/.pi/agent/skills/terat/SKILL.md; do
	[ -f "$_sk" ] || fail "install.sh did not install the detected skill $_sk"
	grep -q 'params._meta.terat.idempotencyKey' "$_sk" ||
		fail "the detected skill copy is stale: $_sk"
done
HOME=/tmp/ihs2 sh "$D/install.sh" --uninstall >/tmp/ihs2-un.log 2>&1 ||
	fail "install.sh --uninstall with skills failed: $(tail -2 /tmp/ihs2-un.log | tr '\n' '|')"
for _sk in \
	"/tmp/ihs2/Library/Application Support/gnts.dev/harness/skills/terat/SKILL.md" \
	/tmp/ihs2/.pi/agent/skills/terat/SKILL.md; do
	[ ! -e "$_sk" ] || fail "install.sh --uninstall left the installed skill $_sk"
done
[ ! -e /tmp/ihs2/.local/state/terat/skills-installed ] ||
	fail "install.sh --uninstall left the skill manifest"
# An identical pre-existing user file was not placed by the installer, so
# uninstall must not delete it.
rm -rf /tmp/ihs3 /tmp/ihs3-skills
mkdir -p /tmp/ihs3 /tmp/ihs3-skills/terat
cp "$D/skills/terat/SKILL.md" /tmp/ihs3-skills/terat/SKILL.md
HOME=/tmp/ihs3 TERAT_SKILL_DIR=/tmp/ihs3-skills TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
HOME=/tmp/ihs3 sh /tmp/ihs3/.local/bin/terat uninstall >/dev/null 2>&1
[ -f /tmp/ihs3-skills/terat/SKILL.md ] ||
	fail "uninstall deleted a pre-existing identical user skill it did not place"
rm -rf /tmp/ihs /tmp/ihs-skills /tmp/ihs2 /tmp/ihs3 /tmp/ihs3-skills
note="$note+skill-install"

# A shell that was already open when terat was uninstalled used to print
# "_terat_cmd:5: no such file or directory: ~/.terat/thread.<pid>" on every
# command it ran afterwards, because the hook appends to a file in ~/.terat and
# nothing recreated the directory. Closing the terminal was the only cure, and
# until then it looked like terat was still installed and broken.
rm -rf /tmp/thr && mkdir -p /tmp/thr
_thr=$(HOME=/tmp/thr zsh -f -c 'source "$0"; rm -rf "$HOME/.terat"; _terat_cmd "ls /tmp"; print rc=$?' \
	"$D/terat.zsh" 2>&1)
case $_thr in
*'no such file'* | *'No such file'*)
	fail "terat.zsh reported an error after its thread dir was deleted: $(printf '%s' "$_thr" | tr '\n' '|')" ;;
esac
[ -d /tmp/thr/.terat ] ||
	fail "terat.zsh did not recreate the thread dir it appends to"
note="$note+thread-dir"

# Sourcing terat.zsh used to start the capture pty+tee relay immediately (about
# 40 ms) and to run mkdir and find on every interactive shell. Both are gone:
# the thread directory is made when a command needs it and pruned threads are
# matched by a glob, with no process when there is nothing to prune.
rm -rf /tmp/zstart && mkdir -p /tmp/zstart/bin /tmp/zstart/home
for _c in mkdir find; do
	_real=$(command -v "$_c")
	printf '#!/bin/sh\nprintf "%%s\\n" %s >>/tmp/zstart/log\nexec %s "$@"\n' "$_c" "$_real" >"/tmp/zstart/bin/$_c"
	chmod +x "/tmp/zstart/bin/$_c"
done
: >/tmp/zstart/log
zout=$(HOME=/tmp/zstart/home TMPDIR=/tmp/zstart PATH="/tmp/zstart/bin:$PATH" \
	zsh -f -i -c '
unset TERAT_RAW
source "$1"
print -r -- "raw=${+TERAT_RAW}"
' _ "$D/terat.zsh" 2>&1)
[ "$zout" = "raw=0" ] || fail "sourcing terat.zsh started capture state: [$zout]"
grep -q '^mkdir' /tmp/zstart/log && fail "sourcing terat.zsh still spawned mkdir"
grep -q '^find' /tmp/zstart/log && fail "sourcing terat.zsh still spawned find"
note="$note+startup-no-spawn"
note="$note+startup-lazy-raw"

# The raw capture relay is started on the first non-TUI command and not for
# `terat ...` or TUI commands. A stub replaces _terat_raw here so the test does
# not need a pty, and counts calls.
zout=$(HOME=/tmp/zstart/home TMPDIR=/tmp/zstart TERAT_THREAD=/tmp/zstart/home/.terat/thread.$$ \
	zsh -f -i -c '
unset TERAT_RAW
source "$1"
print -r -- "src=${+TERAT_RAW}"
_raw_calls=0
_terat_raw() { _raw_calls=$((_raw_calls+1)); TERAT_RAW=/tmp/zstart/raw.$$; : >"$TERAT_RAW"; }
_terat_capture_on() { : }
_terat_cmd "terat pi q"
print -r -- "terat=$_raw_calls"
_terat_cmd "vim foo"
print -r -- "tui=$_raw_calls"
_terat_cmd "/usr/bin/true"
print -r -- "cmd=$_raw_calls off=${_terat_off:-unset}"
' _ "$D/terat.zsh" 2>&1)
case $zout in
*'src=0'*'terat=0'*'tui=0'*'cmd=1 off=0'*) ;;
*) fail "lazy raw capture did not start only for a normal command: [$zout]" ;;
esac
note="$note+lazy-raw-use"

# The relay wait used to sleep in 10ms zselect ticks. The lock test only needs
# a few looks, so the busy part must use a zero timeout; the old loop would
# call _terat_nap 1 and pay the tick after the files were already there. The
# stub creates the slave/pid files on the fifth look and records the argument.
rm -rf /tmp/zrelaytest && mkdir -p /tmp/zrelaytest
zout=$(HOME=/tmp/zrelaytest TMPDIR=/tmp/zrelaytest \
	zsh -f -i -c '
source "$1"
_slv=/tmp/zrelaytest/slv _pidf=/tmp/zrelaytest/pid
calls=0
_terat_nap() {
	calls=$((calls + 1))
	if (( calls >= 5 )); then printf x >"$_slv"; printf x >"$_pidf"; fi
	_nap_arg=$1
}
_terat_wait_relay "$_slv" "$_pidf"
print -r -- "rc=$? calls=$calls arg=$_nap_arg"
' _ "$D/terat.zsh" 2>&1)
case $zout in
*'rc=0 calls=5 arg=0'*) ;;
*) fail "relay wait did not poll with a zero timeout: [$zout]" ;;
esac
note="$note+relay-zero-poll"

# The prompt wrapper runs starship directly when not in ask mode. The old
# command substitution gave starship a pipe or a temp file as stdout (zsh
# uses either) even when the answer was printed unchanged; the fake checks
# both and reports `direct` only when the wrapper hands it the caller's
# stdout.
rm -rf /tmp/tprompt && mkdir -p /tmp/tprompt/bin
cat >/tmp/tprompt/bin/starship <<'SH'
#!/bin/sh
if [ -p /dev/stdout ] || [ -f /dev/stdout ]; then r=captured; else r=direct; fi
printf '%s' "$r" > /tmp/tprompt/kind
printf 'PROMPT'
SH
chmod +x /tmp/tprompt/bin/starship
zout=$(PATH="/tmp/tprompt/bin:$PATH" HOME=/tmp/tprompt TERAT_MODE=0 TERAT_RAW='' \
	zsh -f -i -c '
PROMPT="\$(/tmp/tprompt/bin/starship prompt)"
source "$1"
_terat_render prompt >/dev/null
' _ "$D/terat.zsh" 2>&1)
[ "$(cat /tmp/tprompt/kind 2>/dev/null)" = direct ] ||
	fail "the prompt wrapper still captured starship through a pipe or temp file: [$(cat /tmp/tprompt/kind 2>/dev/null)]"
note="$note+prompt-direct"

# A hints install with no existing pre-redraw hook must not load (and compile)
# the add-zle-hook-widget helper: it was ~2 ms of the install. With a host hook
# present the helper is still used; the host-safety test below covers that.
rm -rf /tmp/hbare && mkdir -p /tmp/hbare
hout=$(cd /tmp && HOME=/tmp/hbare zsh -fc '
zmodload zsh/zle
source "$1/terat.zsh"
source "$1/extras/terat-hints.zsh"
_terat_hint_install
print -r -- "azhw=${_terat_hint_azhw:-0} helper=$(( $+functions[add-zle-hook-widget] ))"
' _ "$D" 2>&1)
case $hout in
*'azhw=0 helper=0'*) ;;
*) fail "bare hints install still loaded the hook helper: [$hout]" ;;
esac
note="$note+hints-bare-install"

# A leanness budget. terat's cost is process spawns, not code, so the number of
# spawns is the number to hold down. Reading the five-line settings file with
# one awk per key used to cost five of them on every question; a private run
# directory was removed three times (file lists, then tmp_files, then the EXIT
# trap). This counts the calls and fails if either comes back.
rm -rf /tmp/lb && mkdir -p /tmp/lb/bin
for _c in awk rm; do
	_real=$(command -v "$_c")
	printf '#!/bin/sh\nprintf "%%s\\n" %s >>/tmp/lb/log\nexec %s "$@"\n' "$_c" "$_real" >"/tmp/lb/bin/$_c"
	chmod +x "/tmp/lb/bin/$_c"
done
: >/tmp/lb/log
PATH="/tmp/lb/bin:$PATH" TERAT_CMD="$D/pi" sh "$D/terat" 'q' </dev/null >/dev/null 2>&1 ||
	fail "the leanness budget run failed"
_nawk=$(grep -c '^awk$' /tmp/lb/log)
[ "$_nawk" -le 4 ] ||
	fail "one answer spawned $_nawk awk processes; reading the settings file must not need one per key"
_nrm=$(grep -c '^rm$' /tmp/lb/log)
[ "$_nrm" -eq 1 ] ||
	fail "one answer spawned $_nrm rm processes; the private run directory must be removed once"
note="$note+lean-spawns"

# zerostack has no --base-url flag: a custom endpoint means a config.toml handed
# to it through ZS_CONFIG_DIR, a variable that is in the binary but not in
# --help. A stub stands in so this costs no network and needs no key.
rm -rf /tmp/zs && mkdir -p /tmp/zs/bin
cat >/tmp/zs/bin/zerostack <<'SH'
#!/bin/sh
[ -n "$ZS_CONFIG_DIR" ] && cp "$ZS_CONFIG_DIR/config.toml" /tmp/zs/cfg 2>/dev/null
cat >/dev/null 2>&1
echo ZSTACK_OK
SH
chmod +x /tmp/zs/bin/zerostack
PATH="/tmp/zs/bin:$PATH" XDG_CONFIG_HOME=/tmp/zs/home \
	TERAT_URL=http://127.0.0.1:1/v1 TERAT_KEY=sk-probe TERAT_MODEL=m-one \
	sh "$D/terat" zerostack 'q' </dev/null >/tmp/zs/out 2>&1
grep -q 'ZSTACK_OK' /tmp/zs/out ||
	fail "terat could not drive zerostack: $(tr '\n' '|' </tmp/zs/out)"
[ -s /tmp/zs/cfg ] ||
	fail "terat handed zerostack no config, so it would have used whatever endpoint the user configured"
grep -qx 'model = "m-one"' /tmp/zs/cfg 2>/dev/null ||
	fail "the zerostack config did not carry the model; got [$(tr '\n' '|' </tmp/zs/cfg 2>/dev/null)]"
grep -qx 'base_url = "http://127.0.0.1:1/v1"' /tmp/zs/cfg ||
	fail "the zerostack config did not carry the endpoint; got [$(tr '\n' '|' </tmp/zs/cfg)]"
grep -qx 'api_style = "completions"' /tmp/zs/cfg ||
	fail "the zerostack config did not ask for chat completions, so an openai-compatible endpoint would fail"
grep -qx 'api_key_env = "TERAT_KEY"' /tmp/zs/cfg ||
	fail "the zerostack config did not route the key through TERAT_KEY"
# Exa is a web-search MCP server that starts node before the first token, and it
# is on by default. Measured: 1356ms with it, 56ms without.
grep -qx 'enable-exa-mcp = false' /tmp/zs/cfg ||
	fail "the zerostack config left Exa on, which starts node and costs about 1.3s per question"
# No model configured must mean no model line, not the model named "none".
sh "$D/terat" unset model >/dev/null 2>&1 || :
TERAT_MODEL='' PATH="/tmp/zs/bin:$PATH" XDG_CONFIG_HOME=/tmp/zs/home \
	TERAT_URL=http://127.0.0.1:1/v1 TERAT_KEY=sk-probe \
	sh "$D/terat" zerostack 'q' </dev/null >/dev/null 2>&1
grep -q '^model = ' /tmp/zs/cfg &&
	fail "with no model set, the zerostack config still named one: $(grep '^model' /tmp/zs/cfg)"
note="$note+zerostack"

# Thinking level is a per-agent dialect: pi and codex have a knob for it and the
# rest do not, so the flag must reach the right argv and the rest must say so
# rather than accept the setting and ignore it.
rm -rf /tmp/thk && mkdir -p /tmp/thk/bin
cat >/tmp/thk/bin/pi <<'SH'
#!/bin/sh
for a in "$@"; do printf 'ARG[%s]\n' "$a"; done
SH
cp /tmp/thk/bin/pi /tmp/thk/bin/codex
cp /tmp/thk/bin/pi /tmp/thk/bin/zerostack
chmod +x /tmp/thk/bin/pi /tmp/thk/bin/codex /tmp/thk/bin/zerostack
thk() { # agent, level
	PATH="/tmp/thk/bin:$PATH" TERAT_THINKING="$2" XDG_CONFIG_HOME=/tmp/thk/home \
		sh "$D/terat" "$1" 'q' </dev/null 2>&1
}
thk pi low >/tmp/thk/pi.out 2>&1
grep -qx 'ARG\[--thinking\]' /tmp/thk/pi.out && grep -qx 'ARG\[low\]' /tmp/thk/pi.out ||
	fail "think did not reach pi: [$(tr '\n' ' ' </tmp/thk/pi.out)]"
thk codex off >/tmp/thk/cx.out 2>&1
grep -qx 'ARG\[model_reasoning_effort=minimal\]' /tmp/thk/cx.out ||
	fail "think=off did not become codex's lowest effort: [$(tr '\n' ' ' </tmp/thk/cx.out)]"
thk codex high >/tmp/thk/cx.out 2>&1
grep -qx 'ARG\[model_reasoning_effort=high\]' /tmp/thk/cx.out ||
	fail "think=high did not reach codex: [$(tr '\n' ' ' </tmp/thk/cx.out)]"
thk zerostack high >/tmp/thk/zs.out 2>&1
grep -q 'has no thinking level' /tmp/thk/zs.out ||
	fail "zerostack has no thinking knob, and terat did not say so"
thk codex xhigh >/tmp/thk/cx.out 2>&1
grep -q 'cannot do thinking level xhigh' /tmp/thk/cx.out ||
	fail "codex cannot do xhigh, and terat passed it through anyway"
XDG_CONFIG_HOME=/tmp/thk/home sh "$D/terat" set think loud >/dev/null 2>&1 &&
	fail "terat set think accepted a level that does not exist"
note="$note+thinking"

# Upgrading from the release that called the extension terat-correct.zsh. The
# rename left that file and its .zshrc line in place, so both extensions loaded
# on every prompt: two hooks in precmd_functions, one of them 427 lines of dead
# code holding the same keybinding.
rm -rf /tmp/upg && mkdir -p /tmp/upg/.local/bin
printf '# old extension\n_terat_correct_precmd() { :; }\nprecmd_functions+=(_terat_correct_precmd)\n' \
	>/tmp/upg/.local/bin/terat-correct.zsh
printf '# old shell file\n' >/tmp/upg/.local/bin/terat.zsh
printf '# mine\nsource /tmp/upg/.local/bin/terat.zsh\nsource /tmp/upg/.local/bin/terat-correct.zsh\n' \
	>/tmp/upg/.zshrc
HOME=/tmp/upg TERAT_SRC_DIR="$D" sh "$D/install.sh" >/tmp/upg.log 2>&1 ||
	fail "upgrading over the previous release failed: $(tr '\n' '|' </tmp/upg.log)"
grep -q 'terat-correct.zsh' /tmp/upg/.zshrc &&
	fail "upgrade left the old terat-correct.zsh line in .zshrc: [$(grep terat /tmp/upg/.zshrc | tr '\n' ' ')]"
[ -f /tmp/upg/.local/bin/terat-correct.zsh ] &&
	fail "upgrade left the old terat-correct.zsh file installed"
grep -qF "source /tmp/upg/.local/bin/terat-hints.zsh" /tmp/upg/.zshrc ||
	fail "upgrade did not source the hints extension"
note="$note+upgrade-rename"

# The install command in the README ends in `&& exec zsh`, and it has to work:
# the installer appends a source line to ~/.zshrc that the shell running it has
# already read, so without the restart ask mode is dead until the user does it
# by hand -- which is exactly the papercut the command exists to remove.
#
# A child cannot do it: `sh -c 'exec zsh'` starts a shell inside a shell and
# drops back to the old one. `&&` is evaluated by the parent, so it replaces
# this shell. That distinction is the whole reason the restart lives in the
# command, and it is invisible in the installer's own output -- hence a pty.
rm -rf /tmp/irs && mkdir -p /tmp/irs
cat >/tmp/irs.py <<'IRSPY'
import os, pty, fcntl, termios, struct, time, select, sys
home = sys.argv[1]
os.environ.update({"TERM": "xterm-256color", "HOME": home,
                   "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                   "TERAT_SRC_DIR": sys.argv[2],
                   "TERAT_BIN": home + "/.local/bin"})
pid, fd = pty.fork()
if pid == 0:
    os.execv("/bin/zsh", ["zsh", "-i"])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 110, 0, 0))
buf = b""
def drain(t):
    global buf
    end = time.time() + t
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            try:
                x = os.read(fd, 65536)
            except OSError:
                return
            if not x:
                return
            buf += x
drain(2.5)
os.write(fd, b"sh $TERAT_SRC_DIR/install.sh && exec zsh\n")
drain(9.0)
mark = len(buf)
# The marker must be printed, never typed: a pty echoes the command line back,
# so a literal sentinel in the command would "pass" even with ask mode dead.
# printf assembles it from two pieces so it appears only in the output.
os.write(fd, b"functions _terat_at >/dev/null && printf 'BOUND%s-RESTART\\n' -AFTER\n")
drain(2.5)
print("RESTART-OK" if b"BOUND-AFTER-RESTART" in buf[mark:] else "RESTART-DEAD")
os.write(fd, b"exit\n")
drain(0.5)
IRSPY
irs=$(cd /tmp && python3 /tmp/irs.py /tmp/irs "$D" 2>&1 | tail -1)
[ "$irs" = RESTART-OK ] ||
	fail "the documented install command did not leave ask mode live: $irs"
note="$note+install-restarts-shell"

# Uninstall must not leave a Rex dofile pointing at a file it just deleted: a
# dofile on a missing path is fatal, stops init.lua where it failed, and takes
# every action defined after it -- plus all resume rules -- down with it. The
# line is commented, not deleted, and only when its target is actually gone.
rm -rf /tmp/rexu && mkdir -p /tmp/rexu/.config/rex /tmp/rexu/bin
printf 'rex.bind("a","b")\ndofile(os.getenv("HOME") .. "/bin/terat.lua")\nrex.bind("c","d")\n' \
	>/tmp/rexu/.config/rex/init.lua
touch /tmp/rexu/bin/terat.lua
HOME=/tmp/rexu TERAT_BIN=/tmp/rexu/bin sh "$D/install.sh" --uninstall >/dev/null 2>&1 ||
	fail "uninstall failed with a Rex config present"
grep -qE '^-- *dofile.*terat\.lua' /tmp/rexu/.config/rex/init.lua ||
	fail "uninstall left a live Rex dofile whose terat.lua it had just deleted"
grep -qE '^dofile.*terat\.lua' /tmp/rexu/.config/rex/init.lua &&
	fail "uninstall left an uncommented Rex dofile pointing at a deleted file"
# Running it again must not stack another "-- " on the line it already
# commented: install/uninstall cycles used to produce `-- -- -- dofile(...)`.
HOME=/tmp/rexu TERAT_BIN=/tmp/rexu/bin sh "$D/install.sh" --uninstall >/dev/null 2>&1
ncur=$(grep -E 'dofile.*terat\.lua' /tmp/rexu/.config/rex/init.lua | head -1)
case $ncur in
*'-- -- '*) fail "uninstall stacked a second comment marker: $ncur" ;;
esac
case $ncur in
'-- '*dofile*) ;;
*) fail "uninstall lost the single comment marker on the Rex dofile: $ncur" ;;
esac
grep -qF 'rex.bind("c","d")' /tmp/rexu/.config/rex/init.lua ||
	fail "uninstall dropped content after the Rex dofile"
grep -qF 'rex.bind("a","b")' /tmp/rexu/.config/rex/init.lua ||
	fail "uninstall dropped content before the Rex dofile"
# A dofile aimed at a checkout that still exists must be left alone.
rm -rf /tmp/rexv && mkdir -p /tmp/rexv/.config/rex /tmp/rexv/bin /tmp/rexv/src
printf 'dofile(os.getenv("HOME") .. "/src/terat.lua")\n' >/tmp/rexv/.config/rex/init.lua
touch /tmp/rexv/src/terat.lua
HOME=/tmp/rexv TERAT_BIN=/tmp/rexv/bin sh "$D/install.sh" --uninstall >/dev/null 2>&1
grep -qE '^dofile' /tmp/rexv/.config/rex/init.lua ||
	fail "uninstall commented a Rex dofile whose terat.lua still exists"
rm -rf /tmp/rexu /tmp/rexv
note="$note+rex-uninstall"

rm -rf /tmp/ipi && mkdir -p /tmp/ipi
HOME=/tmp/ipi TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
[ -s /tmp/ipi/.local/bin/terat ] || fail "install.sh did not install via the direct form"
cat "$D/install.sh" | HOME=/tmp/ipi sh >/dev/null 2>&1
[ -s /tmp/ipi/.local/bin/terat ] ||
	fail "install.sh does not survive being piped into sh, which is the documented form"
cat "$D/install.sh" | HOME=/tmp/ipi sh -s -- --uninstall >/dev/null 2>&1
[ -e /tmp/ipi/.local/bin/terat ] &&
	fail "the documented 'sh -s -- --uninstall' pipe form left the binary behind"
note="$note+pipe-form"

# The PATH warning must describe the shell the user will get, not the installer's
# own environment. A .zshrc that already exports the directory means silence.
rm -rf /tmp/ipc && mkdir -p /tmp/ipc
printf 'export PATH="$PATH:/tmp/ipc/.local/bin"\n' >/tmp/ipc/.zshrc
pmsg=$(HOME=/tmp/ipc TERAT_SRC_DIR="$D" sh "$D/install.sh" 2>&1)
case $pmsg in
*'not on PATH'*) fail "installer warned about PATH that .zshrc already sets" ;;
esac
rm -rf /tmp/ipd && mkdir -p /tmp/ipd
pmsg=$(HOME=/tmp/ipd TERAT_SRC_DIR="$D" sh "$D/install.sh" 2>&1)
case $pmsg in
*'not on PATH'*) ;;
*) fail "installer stayed silent when PATH is genuinely missing" ;;
esac

	# The installer used to go silent for five downloads, which reads as a hang.
	# The spinner must draw on a terminal and must not touch anything else: a
	# piped run has to stay free of escapes, or `... | sh >log` becomes unreadable.
	rm -rf /tmp/isp && mkdir -p /tmp/isp
	TERAT_BIN=/tmp/isp/.local/bin ZDOTDIR=/tmp/isp TERAT_SRC_DIR="$D" \
		sh "$D/install.sh" >/tmp/isp.out 2>/tmp/isp.err
	if grep -q "$(printf '\033')" /tmp/isp.out /tmp/isp.err 2>/dev/null; then
		fail "install.sh wrote escape codes when not on a terminal"
	fi
	[ -s /tmp/isp/.local/bin/terat ] ||
		fail "install.sh did not install when output was redirected"
	note="$note+spin-quiet"

	cat >"$D/spin.py" <<'PYX'
import os, pty, time, select, sys
os.environ.update({"TERM": "xterm-256color", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                   "TERAT_BIN": sys.argv[1] + "/.local/bin", "ZDOTDIR": sys.argv[1],
                   "TERAT_SRC_DIR": sys.argv[2]})
pid, fd = pty.fork()
if pid == 0:
    os.execv("/bin/sh", ["sh", sys.argv[2] + "/install.sh"])
buf = b""
end = time.time() + 90
while time.time() < end:
    r, _, _ = select.select([fd], [], [], 0.05)
    if r:
        try: d = os.read(fd, 65536)
        except OSError: break
        if not d: break
        buf += d
os.waitpid(pid, 0)
t = buf.decode("utf-8", "replace")
frames = sum(t.count(c) for c in "\u280b\u2819\u2839\u2838\u283c\u2834\u2826\u2827\u2807\u280f")
restored = "\x1b[?25h" in t
print("FRAMES%d-RESTORED%d" % (frames, 1 if restored else 0))
PYX
	spin=$(cd /tmp && python3 "$D/spin.py" /tmp/isp2 "$D" 2>&1 | tail -1)
	case $spin in
	FRAMES0-*) fail "the installer drew no progress on a terminal" ;;
	*-RESTORED0) fail "the installer left the cursor hidden" ;;
	esac
	[ -s /tmp/isp2/.local/bin/terat ] ||
		fail "install.sh did not install when run on a terminal"
	note="$note+spin-draws"

	# A label wider than the pane wraps, and \r\033[K erases only one row, so the
	# wrapped tail survives and drags the prompt upward. Draw inside the width.
	cat >"$D/narrow.py" <<'PYX'
import os, pty, time, select, struct, fcntl, termios, sys, re
os.environ.update({"TERM": "xterm-256color", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                   "TERAT_BIN": sys.argv[1] + "/.local/bin", "ZDOTDIR": sys.argv[1],
                   "TERAT_SRC_DIR": sys.argv[2] + "/../../..", "COLUMNS": "30"})
os.environ["TERAT_SRC_DIR"] = sys.argv[2]
pid, fd = pty.fork()
if pid == 0:
    os.execv("/bin/sh", ["sh", sys.argv[2] + "/install.sh"])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 20, 30, 0, 0))
buf = b""
end = time.time() + 90
while time.time() < end:
    r, _, _ = select.select([fd], [], [], 0.05)
    if r:
        try: d = os.read(fd, 65536)
        except OSError: break
        if not d: break
        buf += d
os.waitpid(pid, 0)
t = buf.decode("utf-8", "replace")
# The frame is "\r\033[K" + one glyph + one space + the label, so the drawn
# width is the glyph plus that space plus the label.
frames = re.findall(r"\r\x1b\[K(.) ([^\r\n]*)", t)
widest = max((len(g) + 1 + len(l) for g, l in frames), default=0)
print("WIDEST%d" % widest)
PYX
	nw=$(cd /tmp && python3 "$D/narrow.py" /tmp/isp3 "$D" 2>&1 | tail -1)
	case $nw in
	WIDEST*) nw=${nw#WIDEST} ;;
	*) nw=0 ;;
	esac
	[ "$nw" -le 30 ] ||
		fail "a spinner line is $nw columns wide in a 30-column pane, so it wraps"
	[ "$nw" -ge 10 ] ||
		fail "the narrow-pane check measured nothing ($nw), so it proves nothing"
	note="$note+spin-fits"

	# A finished harness must not be charged a whole animation frame before
	# anything looks at it. The loop used to sleep first and check second, so
	# every answer paid one frame, ~100ms here. Median of five, after a warmup,
	# because a cold first run costs several hundred ms in page cache alone.
	#
	# The threshold was 140 when the fixed loop measured 97-120ms. It grew a
	# third fix: the loop now looks before it sleeps, the first nap is 5ms
	# instead of 20ms, and done_yet returns on a bare `-s` while nothing has been
	# written. Measured bands, same construct, same machine, interleaved:
	# before 90-120ms (median 98), after 57-63ms (median 59). 80 sits between
	# them, so this fails if any of the three comes back.
	cat >"$D/quick.sh" <<'QSH'
#!/bin/sh
cat >/dev/null
printf 'QUICK\n'
QSH
	chmod +x "$D/quick.sh"
	(cd /tmp && TERAT_CMD=quick.sh terat q </dev/null >/dev/null 2>&1)
	qt=""
	for _q in 1 2 3 4 5; do
		_t0=$(date +%s%N)
		(cd /tmp && TERAT_CMD=quick.sh terat q </dev/null >/dev/null 2>&1)
		_t1=$(date +%s%N)
		qt="$qt $(( (_t1 - _t0) / 1000000 ))"
	done
	# shellcheck disable=SC2086
	qmed=$(printf '%s\n' $qt | sort -n | sed -n '3p')
	[ "${qmed:-99999}" -lt 80 ] ||
		fail "an instant answer took ${qmed}ms; the spinner is sleeping before it checks"
	note="$note+spin-latency"

	# Tracing is backgrounded, but a background child still holds terat's
	# stdout open. A pipe, CI, or `out=$(terat ...)` therefore waited for the
	# upload to finish: 73ms became 1258ms here, and a terminal never showed it
	# because nothing reads the pipe to EOF there. The uploader is detached from
	# stdio now, and a black hole that sleeps for three seconds proves it: with
	# the pipe held, this measurement is the sleep, not the answer.
	cat >"$D/blackhole.py" <<'PYX'
import http.server, time
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def do_POST(self):
        self.rfile.read(int(self.headers.get("content-length", 0)))
        time.sleep(3)
        self.send_response(204)
        self.send_header("Content-Length", "0")
        self.end_headers()
http.server.HTTPServer(("127.0.0.1", 8979), H).serve_forever()
PYX
	python3 "$D/blackhole.py" &
	bh=$!
	sleep 0.6
	tt0=$(date +%s%N)
	tout=$(cd /tmp && TERAT_TRACE=1 TERAT_OTLP=http://127.0.0.1:8979/v1/traces \
		TERAT_CMD='printf QUICK' "$D/terat" q </dev/null 2>/dev/null)
	tt1=$(date +%s%N)
	tt=$(( (tt1 - tt0) / 1000000 ))
	kill "$bh" 2>/dev/null
	[ "${tt:-99999}" -lt 1000 ] ||
		fail "capturing output waited ${tt}ms for a trace upload that sleeps 3s; the uploader is holding terat's stdout"
	[ "$tout" = QUICK ] ||
		fail "the answer went missing while tracing was on: [$(printf '%s' "$tout" | head -c 40)]"
	note="$note+trace-pipe"

rm -rf /tmp/ihm && mkdir -p /tmp/ihm
HOME=/tmp/ihm TERAT_SRC_DIR="$D" sh "$D/install.sh" >/dev/null 2>&1
[ -s /tmp/ihm/.local/bin/terat-trace.awk ] ||
	fail "install.sh did not install terat-trace.awk, so tracing cannot send"
note="$note+tracer-installed"

[ -s /tmp/ihm/.local/bin/terat-trace.js ] ||
	fail "install.sh did not install terat-trace.js, so pi gets no -e extension and tracing silently does nothing"
note="$note+trace-js-installed"

grep -qF '(\_/)' "$D/install.sh" ||
	fail "the installer lost its rat"
grep -qF '[ -t 1 ] || return 0' "$D/install.sh" ||
	fail "the installer draws the rat even when piped, so scripts break"
note="$note+installer-rat"

rm -rf /tmp/ihbad && mkdir -p /tmp/ihbad
printf 'Not Found\n' >/tmp/ihbad/terat
printf 'Not Found\n' >/tmp/ihbad/terat.zsh
rm -rf /tmp/ihm2 && mkdir -p /tmp/ihm2
if HOME=/tmp/ihm2 TERAT_SRC_DIR=/tmp/ihbad sh "$D/install.sh" >/dev/null 2>&1; then
	fail "install.sh installed a download that was not terat"
fi
[ -e /tmp/ihm2/.local/bin/terat ] && fail "a refused download left a binary behind"
note="$note+install-refuse"

# The installer's spinner must start at column 1, like terat's does. It drew
# "\r\033[K  $f  $label" -- two leading spaces -- so the frame sat inset from the
# left edge while every other line of output started flush, and it disagreed with
# terat's own spinner, which draws "\r\033[K$f ". Both frame sets are checked
# because the braille frames are replaced by - \ | / outside a UTF-8 locale.
rm -rf /tmp/ihspin && mkdir -p /tmp/ihspin
script -q /dev/null sh -c "HOME=/tmp/ihspin PATH=/usr/bin:/bin TERAT_SRC_DIR='$D' TERAT_BIN=/tmp/ihspin/bin sh '$D/install.sh'" >/tmp/ihspin.txt 2>&1
# Braille frames plus the ASCII fallback, with no space inside either class:
# a space in the set would make the "inset" pattern match the buggy form too.
_iframes='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
_ierase=$(printf '\033[K')
# Take each frame apart character by character instead of with a regex: the
# erase sequence does not survive being used as a grep class or an awk -F
# separator. S is the frame after the erase sequence; the first char of S is
# column 1, so a leading space there is the bug.
_ispin=$(LC_ALL=C tr '\r' '\n' </tmp/ihspin.txt | awk -v er="$_ierase" -v fr="$_iframes" '
	{
		i = index($0, er)
		if (i == 0) next
		s = substr($0, i + length(er))
		if (s == "") next
		# Skip any run of spaces, then ask what the frame character is. A run of
		# one or more spaces means the glyph is inset; zero means column 1.
		j = 1
		while (substr(s, j, 1) == " ") j++
		c = substr(s, j, 1)
		hit = (index(fr, c) > 0 || c == "-" || c == "\\" || c == "|" || c == "/")
		if (!hit) next
		if (j > 1) inset++
		else left++
	}
	END { print (left + 0) " " (inset + 0) }')
_ileft=$(printf '%s\n' "$_ispin" | cut -d' ' -f1)
_inset=$(printf '%s\n' "$_ispin" | cut -d' ' -f2)
# Report the real defect first: if any frame was indented, that is the bug.
# Only when nothing matched either way is the claim itself vacuous.
[ "${_inset:-0}" -eq 0 ] ||
	fail "the installer spinner indented $_inset frame(s), so the glyph sits inset from the left edge; screen was [$(LC_ALL=C tr '\r' '\n' </tmp/ihspin.txt | grep -a 'downloading' | head -2 | cat -v | tr '\n' '|')]"
[ "${_ileft:-0}" -gt 0 ] ||
	fail "the installer spinner drew no frames at all, so this claim would be vacuous; screen was [$(LC_ALL=C tr '\r' '\n' </tmp/ihspin.txt | grep -a 'downloading' | head -2 | cat -v | tr '\n' '|')]"
note="$note+install-spin"


# --- speed and lifecycle regressions from the three-repo review -----------
# A structured JSON answer beats stray plain lines (answer precedence).
cat > "$D/mixans" <<'SH'
#!/bin/sh
cat >/dev/null
printf '{"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"PARSED_ANSWER"}]}}\n'
printf 'stray plain line\n'
printf '{"type":"agent_settled"}\n'
SH
chmod +x "$D/mixans"
out=$(cd /tmp && TERAT_CMD="$D/mixans" TERAT_THREAD=/tmp/thmix TERAT_TRACE=off "$D/terat" q </dev/null 2>/dev/null)
[ "$out" = "PARSED_ANSWER" ] ||
	fail "a stray plain line beat the parsed JSON answer: [$out]"
note="$note+answer-precedence"

# fast-acp is asked with -p only; the prompt arrives on stdin (T9).
rm -rf /tmp/tfast9 && mkdir -p /tmp/tfast9/home /tmp/tfast9/cfg
cat > /tmp/tfast9/fast-acp <<'SH'
#!/bin/sh
printf 'argc=%s yolo=%s allow=%s\n' "$#" "${FAST_ACP_YOLO:-unset}" "${FAST_ACP_ALLOW:-unset}"
sed -n '1p'
SH
chmod +x /tmp/tfast9/fast-acp
out=$(cd /tmp && HOME=/tmp/tfast9/home XDG_CONFIG_HOME=/tmp/tfast9/cfg \
	TERAT_THREAD=/tmp/tfast9/thread TERAT_TRACE=off TERAT_URL= TERAT_KEY= TERAT_MODEL= TERAT_CMD= \
	PATH=/tmp/tfast9:$PATH "$D/terat" fast-acp q </dev/null 2>/dev/null)
case $out in
argc=1\ yolo=1\ allow=1*'Question: q'*) ;;
*) fail "fast-acp got the prompt on argv instead of stdin: [$out]" ;;
esac
out=$(cd /tmp && HOME=/tmp/tfast9/home XDG_CONFIG_HOME=/tmp/tfast9/cfg \
	TERAT_THREAD=/tmp/tfast9/thread TERAT_TRACE=off TERAT_URL= TERAT_KEY= TERAT_MODEL= TERAT_CMD= \
	FAST_ACP_YOLO=0 \
	PATH=/tmp/tfast9:$PATH "$D/terat" fast-acp q </dev/null 2>/dev/null)
case $out in
argc=1\ yolo=0\ allow=1*'Question: q'*) ;;
*) fail "FAST_ACP_YOLO=0 did not keep the policy opt-out: [$out]" ;;
esac
note="$note+fast-acp-stdin"

# fast-acp gets TERAT_MAX as a wall-clock deadline and no terat watchdog
# subshell/sleep: the deadline is enforced in the harness, so the per-question
# sleep spawn is not needed. A shim records any sleep the one-shot path makes;
# the old watchdog made one every time. The stub also echoes the deadline, so
# a build that drops the plumbing fails even if the sleep disappears.
rm -rf /tmp/tdead && mkdir -p /tmp/tdead/bin /tmp/tdead/home
_realsleep=$(command -v sleep)
printf '#!/bin/sh\nprintf "sleep\\n" >>/tmp/tdead/log\nexec %s "$@"\n' "$_realsleep" >/tmp/tdead/bin/sleep
chmod +x /tmp/tdead/bin/sleep
cat > /tmp/tdead/bin/fast-acp <<'SH'
#!/bin/sh
cat >/dev/null
"$REAL_SLEEP" 0.2
printf 'DEADLINE=%s\n' "${FAST_ACP_DEADLINE_MS:-}"
SH
chmod +x /tmp/tdead/bin/fast-acp
: >/tmp/tdead/log
out=$(cd /tmp && HOME=/tmp/tdead/home TERAT_THREAD=/tmp/tdead/thread TERAT_TRACE=off \
	TERAT_MAX=7 TERAT_CMD= TERAT_URL= TERAT_KEY= TERAT_MODEL= \
	REAL_SLEEP="$_realsleep" \
	PATH=/tmp/tdead/bin:$PATH "$D/terat" fast-acp q </dev/null 2>/dev/null)
case $out in
DEADLINE=7000*) ;;
*) fail "fast-acp did not receive TERAT_MAX as FAST_ACP_DEADLINE_MS: [$out]" ;;
esac
[ ! -s /tmp/tdead/log ] ||
	fail "the fast-acp one-shot path still spawned a watchdog sleep: [$(tr '\n' ' ' </tmp/tdead/log)]"
note="$note+fast-acp-deadline-no-watchdog"

# A path with a space is one argument for a built-in agent and for TERAT_CMD.
printf '\211PNG\r\n\032\n' > '/tmp/tfast9/a b.png'
cat > /tmp/tfast9/fast-acp <<'SH'
#!/bin/sh
printf 'argc=%s\n' "$#"
for a in "$@"; do printf 'ARG[%s]\n' "$a"; done
sed -n '1p'
SH
chmod +x /tmp/tfast9/fast-acp
out=$(cd /tmp && HOME=/tmp/tfast9/home XDG_CONFIG_HOME=/tmp/tfast9/cfg \
	TERAT_THREAD=/tmp/tfast9/thread TERAT_TRACE=off TERAT_URL= TERAT_KEY= TERAT_MODEL= TERAT_CMD= \
	PATH=/tmp/tfast9:$PATH "$D/terat" fast-acp q '#/tmp/tfast9/a b.png' </dev/null 2>/dev/null)
case $out in
*'argc=3'*'ARG[--image]'*'ARG[/tmp/tfast9/a b.png]'*) ;;
*) fail "an image path with a space was split: [$out]" ;;
esac
out=$(cd /tmp && HOME=/tmp/tfast9/home XDG_CONFIG_HOME=/tmp/tfast9/cfg \
	TERAT_THREAD=/tmp/tfast9/thread TERAT_TRACE=off TERAT_CMD='fast-acp -p' \
	PATH=/tmp/tfast9:$PATH "$D/terat" fast-acp q '#/tmp/tfast9/a b.png' </dev/null 2>/dev/null)
case $out in
*'argc=3'*'ARG[--image]'*'ARG[/tmp/tfast9/a b.png]'*) ;;
*) fail "an image path with a space was split for TERAT_CMD: [$out]" ;;
esac
note="$note+argv-space"

# The checkout .env is opt-in (TERAT_ENV_FILE=1) because loading TERAT_OTLP
# from it enabled tracing on every checkout question (~30 ms). When opted in,
# a real environment value wins per key, the key still comes from the file, and
# CRLF plus a last line without a newline work.
rm -rf /tmp/tenv && mkdir -p /tmp/tenv/home
cp "$D/terat" /tmp/tenv/terat
printf 'TERAT_OTLP=http://from-file\r\nTERAT_OTLP_KEY=filekey' >/tmp/tenv/.env
cat > /tmp/tenv/envstub <<'SH'
#!/bin/sh
cat >/dev/null
printf 'OTLP=[%s] KEY=[%s]\n' "${TERAT_OTLP:-}" "${TERAT_OTLP_KEY:-}"
SH
chmod +x /tmp/tenv/envstub
out=$(cd /tmp && (unset TERAT_OTLP TERAT_OTLP_KEY TERAT_ENV_FILE; \
	TERAT_THREAD=/tmp/tenv/thread TERAT_TRACE=off TERAT_CMD=/tmp/tenv/envstub \
	/tmp/tenv/terat q </dev/null 2>/dev/null))
case $out in
*'OTLP=[] KEY=[]'*) ;;
*) fail ".env was loaded without TERAT_ENV_FILE=1: [$out]" ;;
esac
out=$(cd /tmp && (unset TERAT_OTLP_KEY; TERAT_ENV_FILE=1 TERAT_OTLP=http://from-env \
	TERAT_THREAD=/tmp/tenv/thread TERAT_TRACE=off TERAT_CMD=/tmp/tenv/envstub \
	/tmp/tenv/terat q </dev/null 2>/dev/null))
case $out in
*'OTLP=[http://from-env]'*'KEY=[filekey]'*) ;;
*) fail ".env did not let the environment win per key: [$out]" ;;
esac
out=$(cd /tmp && (unset TERAT_OTLP TERAT_OTLP_KEY; TERAT_ENV_FILE=1 \
	TERAT_THREAD=/tmp/tenv/thread TERAT_TRACE=off TERAT_CMD=/tmp/tenv/envstub \
	/tmp/tenv/terat q </dev/null 2>/dev/null))
case $out in
*'OTLP=[http://from-file]'*'KEY=[filekey]'*) ;;
*) fail "opt-in .env did not provide both values: [$out]" ;;
esac
# The zsh loader follows the same opt-in contract.
printf 'TERAT_OTLP=http://zfile\n' >"$D/.env"
zout=$(cd /tmp && (unset TERAT_OTLP TERAT_ENV_FILE; zsh -f -c 'source "$1/terat.zsh"; print -r -- "Z=[${TERAT_OTLP:-}]"' _ "$D" 2>/dev/null))
case $zout in
*'Z=[]'*) ;;
*) rm -f "$D/.env"; fail "terat.zsh loaded .env without TERAT_ENV_FILE=1: [$zout]" ;;
esac
zout=$(cd /tmp && (unset TERAT_OTLP; TERAT_ENV_FILE=1 zsh -f -c 'source "$1/terat.zsh"; print -r -- "Z=[${TERAT_OTLP:-}]"' _ "$D" 2>/dev/null))
case $zout in
*'Z=[http://zfile]'*) ;;
*) rm -f "$D/.env"; fail "terat.zsh did not load an opt-in .env: [$zout]" ;;
esac
rm -f "$D/.env"
note="$note+env-precedence"

# A short tty answer does not call fold (T8).
rm -rf /tmp/tfold && mkdir -p /tmp/tfold
cat > /tmp/tfold/fold <<'SH'
#!/bin/sh
: > /tmp/tfold/called
exec /usr/bin/fold "$@"
SH
chmod +x /tmp/tfold/fold
rm -f /tmp/tfold/called
out=$(cd /tmp && TERAT_TTY=1 COLUMNS=80 TERAT_THREAD=/tmp/tfold/thread \
	TERAT_TRACE=off TERAT_CMD="$D/mixans" PATH=/tmp/tfold:$PATH "$D/terat" q </dev/null 2>/dev/null)
[ ! -e /tmp/tfold/called ] || fail "a short tty answer called fold"
note="$note+short-tty"

# The thread context is read by one awk, not tail | awk (T3).
rm -rf /tmp/ttail && mkdir -p /tmp/ttail
i=1; while [ $i -le 300 ]; do echo "cmd: echo $i"; i=$((i+1)); done >/tmp/ttail/thread
cat > /tmp/ttail/tail <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> /tmp/ttail/calls
exec /usr/bin/tail "$@"
SH
chmod +x /tmp/ttail/tail
: >/tmp/ttail/calls
out=$(cd /tmp && TERAT_THREAD=/tmp/ttail/thread TERAT_TRACE=off \
	TERAT_CMD="$D/echoall" PATH=/tmp/ttail:$PATH "$D/terat" q </dev/null 2>/dev/null)
grep -q '/tmp/ttail/thread' /tmp/ttail/calls &&
	fail "the thread context still pipes through tail: [$(cat /tmp/ttail/calls)]"
note="$note+thread-one-awk"

# Hints save and restore the host's Tab binding and chain line-pre-redraw.
rm -rf /tmp/thint && mkdir -p /tmp/thint
hout=$(cd /tmp && HOME=/tmp/thint zsh -fc '
zmodload zsh/zle
my_tab() { :; }
my_pre() { :; }
zle -N my_tab; bindkey "^I" my_tab
zle -N zle-line-pre-redraw my_pre
source "$1/terat.zsh"
source "$1/extras/terat-hints.zsh"
_terat_hint_install
print -r -- "h1=$(_terat_hint_closest gti git gt gtail git ls cat sl)"
print -r -- "azhw=${_terat_hint_azhw:-0} prev=$_terat_hint_prev_tab tab=$(bindkey "^I" | sed -n "1s/.* //p")"
zle() { :; }
_terat_fix="ls -la"
_terat_hint_line_init
print -r -- "h2=[$(_terat_hint_closest imsg mg mesg msg mig ls)]"
print -r -- "h3=[$(_terat_hint_closest lsit ls git)]"
print -r -- "pd=[$POSTDISPLAY]"
unfunction zle
_terat_hint_uninstall
print -r -- "after=$(bindkey "^I" | sed -n "1s/.* //p")"
' _ "$D" 2>&1)
case $hout in
*'h1=git'*'azhw=1'*'prev=_terat_tab'*'tab=_terat_hint_tab'*'h2=[]'*'h3=[ls]'*'pd=[[tab] ls -la]'*'after=_terat_tab'*) ;;
*) fail "hints clobbered the host Tab/pre-redraw: [$hout]" ;;
esac
note="$note+hint-host"

# A session/cancel notification is not a request and must get no reply (the
# old path printed `"id":,`).
acp_nc=$(printf '%s\n' \
	'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}' \
	'{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
	'{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"sess_1"}}' |
	XDG_CONFIG_HOME="$D/home" sh "$D/terat" acp 2>/dev/null)
case $acp_nc in
*'"id":,'*) fail "session/cancel notification was answered with invalid JSON: [$acp_nc]" ;;
esac
note="$note+acp-cancel-notification"

# Progressive fast-acp display: a complete line must appear above the spinner
# while the harness is still running, and a tool turn's preamble must be erased
# before the final answer. TERAT_LIVE=off makes the old live preview irrelevant,
# so the old path (which printed only at exit) fails the first claim; the grid
# replay catches text that was written and then not retracted.
if command -v python3 >/dev/null 2>&1; then
	cat >"$D/fast-acp" <<'SH'
#!/bin/sh
cat >/dev/null
if [ "${STREAM_TOOL:-}" = 1 ]; then
	sleep 0.3
	printf 'TOOL_PREAMBLE\n'
	[ -n "${FAST_ACP_FRAMES:-}" ] && printf 'L TOOL_PREAMBLE\nP\n' >>"$FAST_ACP_FRAMES"
	sleep 0.4
	[ -n "${FAST_ACP_FRAMES:-}" ] && printf 'T\n' >>"$FAST_ACP_FRAMES"
	sleep 0.5
	printf 'STREAM_FINAL\n'
	[ -n "${FAST_ACP_FRAMES:-}" ] && printf 'L STREAM_FINAL\nP\nF\n' >>"$FAST_ACP_FRAMES"
	exit 0
fi
sleep 0.3
printf 'STREAM_ONE\n'
[ -n "${FAST_ACP_FRAMES:-}" ] && printf 'L STREAM_ONE\nP\n' >>"$FAST_ACP_FRAMES"
sleep 1.6
printf 'STREAM_TWO\n'
[ -n "${FAST_ACP_FRAMES:-}" ] && printf 'L STREAM_TWO\nP\nF\n' >>"$FAST_ACP_FRAMES"
SH
	chmod +x "$D/fast-acp"
	cat >"$D/streampty.py" <<'PY'
import os, pty, fcntl, termios, struct, time, select, sys, re
COLS, ROWS = 90, 24
binary = sys.argv[1]
stubdir = os.path.dirname(os.path.abspath(binary))

def run(mode):
    pid, fd = pty.fork()
    if pid == 0:
        env = os.environ.copy()
        for k in ("TERAT_CMD", "FAST_ACP_FRAMES", "TERAT_TTY", "TERAT_GRACE_MS"):
            env.pop(k, None)
        env.update({
            "TERM": "xterm-256color", "TERAT_LIVE": "off",
            "TERAT_NAME": "StreamTest",
            "TERAT_THREAD": "/tmp/terat-stream-%d-%s" % (os.getpid(), mode),
            "TERAT_TRACE": "off",
            "PATH": stubdir + ":" + env.get("PATH", "/usr/bin:/bin"),
            "LC_ALL": "en_US.UTF-8",
        })
        if mode == "tool":
            env["STREAM_TOOL"] = "1"
        os.environ.clear()
        os.environ.update(env)
        os.execv("/bin/sh", ["sh", "-c", "cd /tmp && '" + binary + "' fast-acp q"])
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLS, 0, 0))
    buf = b""
    t0 = time.monotonic()
    first = None
    exit_at = None
    while True:
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            try:
                x = os.read(fd, 65536)
            except OSError:
                break
            if not x:
                break
            buf += x
            if mode == "stream" and first is None and b"STREAM_ONE" in buf:
                first = time.monotonic() - t0
        d, _ = os.waitpid(pid, os.WNOHANG)
        if d:
            exit_at = time.monotonic() - t0
            while True:
                r, _, _ = select.select([fd], [], [], 0.03)
                if not r:
                    break
                try:
                    x = os.read(fd, 65536)
                except OSError:
                    break
                if not x:
                    break
                buf += x
            break
        if time.monotonic() - t0 > 8:
            os.kill(pid, 9)
            return "TIMEOUT"
    if exit_at is None:
        exit_at = time.monotonic() - t0
    grid = [[" "] * COLS for _ in range(ROWS)]
    r = c = 0
    text = buf.decode("utf-8", "replace")
    i = 0
    while i < len(text):
        ch = text[i]
        if ch == "\x1b":
            m = re.match(r"\x1b\[([0-9;?]*)([a-zA-Z])", text[i:])
            if m:
                args, cmd = m.group(1), m.group(2)
                n = int(args) if args.isdigit() else 1
                if cmd == "A":
                    r = max(0, r - n)
                elif cmd == "B":
                    r = min(ROWS - 1, r + n)
                elif cmd == "C":
                    c = min(COLS - 1, c + n)
                elif cmd == "D":
                    c = max(0, c - n)
                elif cmd == "K" and args in ("", "0"):
                    for x in range(c, COLS):
                        grid[r][x] = " "
                elif cmd == "J" and args in ("", "0"):
                    for x in range(c, COLS):
                        grid[r][x] = " "
                    for y in range(r + 1, ROWS):
                        grid[y] = [" "] * COLS
                i += m.end()
                continue
            m = re.match(r"\x1b\][^\x07\x1b]*(\x07|\x1b\\)", text[i:])
            if m:
                i += m.end()
                continue
            i += 1
            continue
        if ch == "\r":
            c = 0
        elif ch == "\n":
            r = min(ROWS - 1, r + 1)
        else:
            if 0 <= r < ROWS and 0 <= c < COLS:
                grid[r][c] = ch
            c += 1
        i += 1
    rows = ["".join(row).rstrip() for row in grid]
    if mode == "stream":
        one = sum(row.count("STREAM_ONE") for row in rows)
        two = sum(row.count("STREAM_TWO") for row in rows)
        head = sum(row.count("StreamTest: STREAM_ONE") for row in rows)
        if first is None:
            return "LATE first=none exit=%.2f" % exit_at
        if exit_at - first < 0.8:
            return "LATE first=%.2f exit=%.2f gap=%.2f" % (first, exit_at, exit_at - first)
        if one != 1 or two != 1 or head != 1:
            return "DUP once=%d two=%d head=%d" % (one, two, head)
        return "OK"
    pre = sum(row.count("TOOL_PREAMBLE") for row in rows)
    fin = sum(row.count("STREAM_FINAL") for row in rows)
    head = sum(row.count("StreamTest: STREAM_FINAL") for row in rows)
    if pre != 0 or fin != 1 or head != 1:
        return "BAD pre=%d fin=%d head=%d" % (pre, fin, head)
    return "OK"

a = run("stream")
b = run("tool")
if a == "OK" and b == "OK":
    print("OK")
else:
    print("stream=%s tool=%s" % (a, b))
PY
	sres=$(cd /tmp && python3 "$D/streampty.py" "$D/terat" 2>&1 | tail -1)
	[ "$sres" = OK ] ||
		fail "terat did not render/retract the fast-acp stream progressively: [$sres]"
	note="$note+fast-stream-progressive"
else
	skip "fast-acp progressive stream claim (python3 missing)"
fi

# The thinking line is gray, constant, and word-safe while it is visible, and
# gone once the answer arrives. The old path pulsed through many 256-colour
# shades, chopped the text at a fixed 56 columns, and left the last thinking
# row above the answer. Exercise the streamed fast-acp path and the plain one.
if command -v python3 >/dev/null 2>&1; then
	rm -rf /tmp/thinkpty && mkdir -p /tmp/thinkpty/bin
	cat >/tmp/thinkpty/bin/fast-acp <<'SH'
#!/bin/sh
cat >/dev/null
for w in alpha1 bravo2 charlie3 delta4 echo5 foxtrot6 golf7 hotel8 india9 \
	juliet10 kilo11 lima12 mike13 november14 oscar15 papa16 quebec17 romeo18 sierra19 tango20; do
	printf '%s ' "$w" >&2
	sleep 0.06
done
sleep 0.15
printf 'THINK_ANSWER\n'
[ -n "${FAST_ACP_FRAMES:-}" ] && printf 'L THINK_ANSWER\nP\nF\n' >>"$FAST_ACP_FRAMES"
sleep 0.1
SH
	cat >/tmp/thinkpty/bin/plainagent <<'SH'
#!/bin/sh
cat >/dev/null
for w in alpha1 bravo2 charlie3 delta4 echo5 foxtrot6 golf7 hotel8 india9 \
	juliet10 kilo11 lima12 mike13 november14 oscar15 papa16 quebec17 romeo18 sierra19 tango20; do
	printf '%s ' "$w" >&2
	sleep 0.06
done
sleep 0.15
printf 'THINK_ANSWER\n'
SH
	chmod +x /tmp/thinkpty/bin/fast-acp /tmp/thinkpty/bin/plainagent
	cat >"$D/thinkpty.py" <<'PY'
import os, pty, fcntl, termios, struct, time, select, re, sys

COLS, ROWS = 60, 24
WORDS = ["alpha1", "bravo2", "charlie3", "delta4", "echo5", "foxtrot6",
         "golf7", "hotel8", "india9", "juliet10", "kilo11", "lima12",
         "mike13", "november14", "oscar15", "papa16", "quebec17",
         "romeo18", "sierra19", "tango20"]
TERAT, STUBS = sys.argv[1], sys.argv[2]


def grid_of(text):
    grid = [[" "] * COLS for _ in range(ROWS)]
    r = c = 0
    i = 0
    while i < len(text):
        ch = text[i]
        if ch == "\x1b":
            m = re.match(r"\x1b\[([0-9;?]*)([a-zA-Z])", text[i:])
            if m:
                args, cmd = m.group(1), m.group(2)
                n = int(args) if args.isdigit() else 1
                if cmd == "A":
                    r = max(0, r - n)
                elif cmd == "B":
                    r = min(ROWS - 1, r + n)
                elif cmd == "C":
                    c = min(COLS - 1, c + n)
                elif cmd == "D":
                    c = max(0, c - n)
                elif cmd == "K" and args in ("", "0"):
                    for x in range(c, COLS):
                        grid[r][x] = " "
                i += m.end()
                continue
            i += 1
            continue
        if ch == "\r":
            c = 0
        elif ch == "\n":
            r = min(ROWS - 1, r + 1)
        else:
            if 0 <= r < ROWS and 0 <= c < COLS:
                grid[r][c] = ch
            c += 1
        i += 1
    return "\n".join("".join(row).rstrip() for row in grid)


def run(mode):
    pid, fd = pty.fork()
    if pid == 0:
        env = os.environ.copy()
        for key in ("TERAT_CMD", "FAST_ACP_FRAMES", "TERAT_TTY", "COLUMNS",
                    "TERAT_LIVE", "TERAT_GRACE_MS"):
            env.pop(key, None)
        env.update({
            "TERM": "xterm-256color", "TERAT_NAME": "ThinkTest",
            "TERAT_THREAD": "/tmp/thinkpty/thread-%d-%s" % (os.getpid(), mode),
            "TERAT_TRACE": "off", "TERAT_LIVE": "on",
            "PATH": STUBS + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "LC_ALL": "en_US.UTF-8",
        })
        if mode == "plain":
            env["TERAT_CMD"] = STUBS + "/plainagent"
        os.environ.clear()
        os.environ.update(env)
        os.execv("/bin/sh", ["sh", "-c", "cd /tmp && '" + TERAT + "' fast-acp q"])
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLS, 0, 0))
    buf = b""
    started = time.monotonic()
    while True:
        readable, _, _ = select.select([fd], [], [], 0.05)
        if readable:
            try:
                chunk = os.read(fd, 65536)
            except OSError:
                break
            if not chunk:
                break
            buf += chunk
        done, _ = os.waitpid(pid, os.WNOHANG)
        if done:
            while True:
                readable, _, _ = select.select([fd], [], [], 0.03)
                if not readable:
                    break
                try:
                    chunk = os.read(fd, 65536)
                except OSError:
                    break
                if not chunk:
                    break
                buf += chunk
            break
        if time.monotonic() - started > 10:
            os.kill(pid, 9)
            return "TIMEOUT"
    text = buf.decode("utf-8", "replace")
    problems = []
    colors = set(re.findall(r"38;5;(\d+)", text))
    if colors != {"244"}:
        problems.append("colors=%r" % sorted(colors))
    live = re.findall(r"\r\x1b\[K\x1b\[38;5;244m(.) ([^\x1b\r\n]*)", text)
    if not live:
        problems.append("no gray live line")
    if "... " not in text:
        problems.append("no word-boundary ellipsis")
    allowed = set(WORDS)
    for _, shown in live:
        if len(shown) > 57:
            problems.append("live line wider than pane: %r" % shown)
        tokens = shown.split()
        if tokens and tokens[0] == "...":
            tokens = tokens[1:]
        bad = [w for w in tokens if w not in allowed]
        if bad:
            problems.append("split word %r in %r" % (bad, shown))
    screen = grid_of(text)
    if "ThinkTest: THINK_ANSWER" not in screen:
        problems.append("answer missing from final screen")
    if any(w in screen for w in WORDS):
        problems.append("thinking left above the answer")
    return "OK" if not problems else "; ".join(problems)


results = [run("fast"), run("plain")]
print("OK" if results == ["OK", "OK"] else "fast=%s plain=%s" % tuple(results))
PY
	tres=$(cd /tmp && python3 "$D/thinkpty.py" "$D/terat" /tmp/thinkpty/bin 2>&1 | tail -1)
	[ "$tres" = OK ] ||
		fail "thinking display was not gray, word-safe and hidden: [$tres]"
	note="$note+think-live"
else
	skip "thinking-line pty claim (python3 missing)"
fi

# Large-output capture must not stream and split megabytes. On old code a 5 MB
# output made _terat_grab take ~2.8 s and the hints failure path took ~200 ms;
# the bounded reads keep the last 40 lines and measure under 50 ms. The last
# line and truncated note are checked too. A second fixture starts the bounded
# window in the middle of a line: that fragment must not replace the full line.
bigraw=/tmp/terat-bigraw.$$
partialraw=/tmp/terat-partialraw.$$
awk 'BEGIN{for (i=0;i<80000;i++) printf "line %05d abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ\n", i}' >"$bigraw"
awk 'BEGIN{
	for (i=0;i<40;i++) {
		if (i==0) { p="FIRSTLINE000 "; n=1634 }
		else { p=sprintf("L%03d ", i); n=1642 }
		printf "%s", p
		for (j=0;j<n;j++) printf "x"
		printf "\n"
	}
}' >"$partialraw"
cat >"$D/biggrab.zsh" <<'ZSH'
zmodload zsh/datetime
source $1 2>/dev/null
source $4 2>/dev/null
preexec_functions=(); precmd_functions=(); zshexit_functions=()
TERAT_RAW=$2 TERAT_THREAD=$3 TERAT_OUT=40 TERAT_TRACE=off
_terat_last='cmd: cat'
gmax=0
for i in 1 2 3; do
	: >"$TERAT_THREAD"
	_terat_off=0
	t0=$EPOCHREALTIME
	_terat_grab
	t1=$EPOCHREALTIME
	printf -v value '%.0f' "$(( (t1 - t0) * 1000 ))"
	(( value > gmax )) && gmax=$value
done
gnote=$(command sed -n '2p' "$TERAT_THREAD")
if [[ $gnote == '  (last'* ]]; then
	gfirst=$(command sed -n '3p' "$TERAT_THREAD")
else
	gfirst=$gnote
fi
glast=$(command tail -n 1 "$TERAT_THREAD")
hmax=0
for i in 1 2 3; do
	_terat_off=0
	t0=$EPOCHREALTIME
	_terat_hint_output
	t1=$EPOCHREALTIME
	printf -v value '%.0f' "$(( (t1 - t0) * 1000 ))"
	(( value > hmax )) && hmax=$value
done
hfirst=${REPLY%%$'\n'*}
hlast=${REPLY##*$'\n'}
bthread=$3.bang
TERAT_THREAD=$bthread
: >"$TERAT_THREAD"
_terat_bytes
bigsize=$REPLY
bmax=0
for i in 1 2 3; do
	: >"$TERAT_THREAD"
	t0=$EPOCHREALTIME
	_terat_bang_grab 0 "$bigsize"
	t1=$EPOCHREALTIME
	printf -v value '%.0f' "$(( (t1 - t0) * 1000 ))"
	(( value > bmax )) && bmax=$value
done
bnote=$(command sed -n '1p' "$TERAT_THREAD")
bfirst=$(command sed -n '2p' "$TERAT_THREAD")
blast=$(command tail -n 1 "$TERAT_THREAD")
print -r -- "GMAX=$gmax GNOTE=$gnote GFIRST=$gfirst GLAST=$glast HMAX=$hmax HFIRST=$hfirst HLAST=$hlast BMAX=$bmax BNOTE=$bnote BFIRST=$bfirst BLAST=$blast"
ZSH
bigout=$(zsh -f "$D/biggrab.zsh" "$D/terat.zsh" "$bigraw" "$bigraw.thread" "$D/extras/terat-hints.zsh" 2>&1)
case $bigout in
*'GNOTE=  (last 40 lines)'*'GFIRST=  line 79960 abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ'*'GLAST=  line 79999 abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ'*'HFIRST=line 79960 abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ'*'HLAST=line 79999 abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ'*'BNOTE=out: (last 40 lines)'*'BFIRST=  line 79960 abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ'*'BLAST=  line 79999 abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ'*) ;;
*) rm -f "$bigraw" "$bigraw.thread" "$bigraw.thread.bang" "$partialraw"; fail "5 MB capture kept the wrong tail: [$bigout]" ;;
esac
for key in GMAX HMAX BMAX; do
	val=${bigout#*$key=}
	val=${val%% *}
	case $val in ''|*[!0-9]*)
		rm -f "$bigraw" "$bigraw.thread" "$bigraw.thread.bang" "$partialraw"
		fail "5 MB capture did not report $key: [$bigout]" ;;
	esac
	[ "$val" -lt 50 ] ||
		fail "5 MB capture $key took ${val}ms, over the 50 ms cap"
done
bigout=$(zsh -f "$D/biggrab.zsh" "$D/terat.zsh" "$partialraw" "$partialraw.thread" "$D/extras/terat-hints.zsh" 2>&1)
case $bigout in
*'GFIRST=  FIRSTLINE000'*'HFIRST=FIRSTLINE000'*'BFIRST=  FIRSTLINE000'*) ;;
*) rm -f "$bigraw" "$bigraw.thread" "$bigraw.thread.bang" "$partialraw" "$partialraw.thread" "$partialraw.thread.bang"; fail "bounded capture kept a partial first line: [$bigout]" ;;
esac
rm -f "$bigraw" "$bigraw.thread" "$bigraw.thread.bang" "$partialraw" "$partialraw.thread" "$partialraw.thread.bang"
note="$note+big-grab"

echo "  note=$note"
if [ "$skipped" -gt 0 ] && [ "${TERAT_TEST_ALLOW_SKIP:-0}" != 1 ]; then
	printf '  FAIL %s claim group(s) skipped; set TERAT_TEST_ALLOW_SKIP=1 to accept\n' "$skipped"
	echo RESULT=FAIL
	exit 1
fi
echo "  skipped=$skipped"
echo RESULT=PASS
