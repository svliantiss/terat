#!/usr/bin/env python3
"""TERAT_CMD wrapper around OpenHands CLI for the comparison harness."""
import datetime as dt
import glob
import json
import os
import subprocess
import sys

OH = os.environ.get("COMPARE_OPENHANDS_BIN", "/tmp/comp/openhands/openhands")
home = os.environ.get("TERAT_COMPARE_OH_HOME", "")
if not home:
    home = os.path.join(os.path.expanduser("~"), ".cache", "terat-compare-openhands")
os.makedirs(home, exist_ok=True)
prompt = sys.argv[1] if len(sys.argv) > 1 else sys.stdin.read()
env = os.environ.copy()
env.update({
    "HOME": home,
    "LLM_API_KEY": os.environ.get("TERAT_KEY", ""),
    "LLM_BASE_URL": os.environ.get("TERAT_URL", ""),
    "LLM_MODEL": "openai/" + os.environ.get("TERAT_MODEL", ""),
    "OPENHANDS_SUPPRESS_BANNER": "1",
})
conv_dir = os.path.join(home, ".openhands", "conversations")
before = set(glob.glob(os.path.join(conv_dir, "*"))) if os.path.isdir(conv_dir) else set()
p = subprocess.run(
    [OH, "--headless", "--json", "--override-with-envs", "--always-approve", "-t", prompt],
    env=env, cwd=os.getcwd(), stdin=subprocess.DEVNULL, capture_output=True, text=True,
)
events = []
for line in p.stdout.splitlines():
    line = line.strip()
    if not line.startswith("{"):
        continue
    try:
        events.append(json.loads(line))
    except Exception:
        pass

def parse_ts(value):
    return dt.datetime.fromisoformat(value)

def content_text(message):
    content = (message or {}).get("content")
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "".join(str(part.get("text") or "") for part in content if isinstance(part, dict))
    return ""

timed = sorted(((parse_ts(e["timestamp"]), e) for e in events if e.get("timestamp")), key=lambda item: item[0])
user_events = [(t, e) for t, e in timed if e.get("kind") == "MessageEvent" and (e.get("source") == "user" or (e.get("llm_message") or {}).get("role") == "user")]
answer = ""
model_ms = tool_ms = 0.0
model_calls = tool_calls = 0
tool_rows = []
if user_events:
    start = user_events[0][0]
    last = start
    last_action = None
    for t, e in timed:
        if t <= start:
            continue
        kind = e.get("kind")
        if kind == "ActionEvent":
            model_ms += max(0.0, (t - last).total_seconds() * 1000)
            model_calls += 1
            tool_calls += 1
            last_action = (t, e)
            last = t
        elif kind == "ObservationEvent":
            duration = max(0.0, (t - last).total_seconds() * 1000)
            tool_ms += duration
            action = last_action[1] if last_action else {}
            observation = e.get("observation") or {}
            text = content_text({"content": observation.get("content")}) if isinstance(observation, dict) else str(observation)
            tool_rows.append({
                "type": "tool_call",
                "turn": tool_calls,
                "tool": e.get("tool_name") or action.get("tool_name") or "tool",
                "status": "ok",
                "duration_ms": round(duration, 1),
                "result_bytes": len(text),
            })
            last = t
        elif kind == "MessageEvent" and e.get("source") == "agent":
            model_ms += max(0.0, (t - last).total_seconds() * 1000)
            model_calls += 1
            last = t
            answer = content_text(e.get("llm_message"))
after = set(glob.glob(os.path.join(conv_dir, "*"))) if os.path.isdir(conv_dir) else set()
new_dirs = sorted(after - before, key=lambda path: os.path.getmtime(path), reverse=True)
prompt_tokens = cached_tokens = completion_tokens = 0
if new_dirs:
    try:
        state = json.load(open(os.path.join(new_dirs[0], "base_state.json")))
        usage = (state.get("stats") or {}).get("usage_to_metrics") or {}
        for metric in usage.values():
            tok = metric.get("accumulated_token_usage") or {}
            prompt_tokens += int(tok.get("prompt_tokens") or 0)
            cached_tokens += int(tok.get("cache_read_tokens") or 0)
            completion_tokens += int(tok.get("completion_tokens") or 0)
    except Exception:
        pass
usage_path = os.environ.get("TERAT_WORKER_USAGE_FILE", "")
if usage_path:
    values = {
        "model_calls": model_calls,
        "tool_calls": tool_calls,
        "prompt_tokens": prompt_tokens,
        "cached_tokens": cached_tokens,
        "completion_tokens": completion_tokens,
        "request_ms": round(model_ms),
        "tool_ms": round(tool_ms),
        "retries": 0,
    }
    with open(usage_path, "w") as handle:
        for key, value in values.items():
            handle.write(f"{key}={value}\n")
events_path = os.environ.get("TERAT_EVENTS_FILE", "")
if events_path and tool_rows:
    with open(events_path, "w") as handle:
        for row in tool_rows:
            handle.write(json.dumps(row) + "\n")
if p.stderr:
    sys.stderr.write(p.stderr)
if answer and not answer.endswith("\n"):
    answer += "\n"
sys.stdout.write(answer)
sys.exit(p.returncode)
