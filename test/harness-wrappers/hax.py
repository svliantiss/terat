#!/usr/bin/env python3
"""TERAT_CMD wrapper around hax for the comparison harness."""
import json
import os
import subprocess
import sys

HAX = os.environ.get("COMPARE_HAX_BIN", "/tmp/comp/hax/hax")
prompt = sys.argv[1] if len(sys.argv) > 1 else sys.stdin.read()
env = os.environ.copy()
base = os.environ.get("TERAT_COMPARE_HAX_HOME", "")
if base:
    for sub in ("", "state", "data"):
        os.makedirs(os.path.join(base, sub), exist_ok=True)
    env["XDG_CONFIG_HOME"] = base
    env["XDG_STATE_HOME"] = os.path.join(base, "state")
    env["XDG_DATA_HOME"] = os.path.join(base, "data")
env.update({
    "HAX_PROVIDER": "openai-compatible",
    "HAX_OPENAI_BASE_URL": os.environ.get("TERAT_URL", ""),
    "HAX_OPENAI_API_KEY": os.environ.get("TERAT_KEY", ""),
    "HAX_MODEL": os.environ.get("TERAT_MODEL", ""),
    "HAX_EFFORT": "low",
    "HAX_CATALOG_URL": "",
})
p = subprocess.run([HAX, "--no-session", "--json", "-p", prompt], env=env,
                   stdin=subprocess.DEVNULL, capture_output=True, text=True)
events = []
for line in p.stdout.splitlines():
    line = line.strip()
    if not line.startswith("{"):
        continue
    try:
        events.append(json.loads(line))
    except Exception:
        pass
result = next((e for e in events if e.get("type") == "result"), None)
usages = [e.get("usage") or {} for e in events if e.get("kind") == "turn_usage"]
calls = [e for e in events if e.get("kind") == "tool_call"]
usage_path = os.environ.get("TERAT_WORKER_USAGE_FILE", "")
if usage_path and result:
    values = {
        "model_calls": int(result.get("turns") or len(usages)),
        "tool_calls": len(calls),
        "prompt_tokens": sum(int(u.get("input") or 0) for u in usages),
        "cached_tokens": sum(int(u.get("cached") or 0) for u in usages),
        "completion_tokens": sum(int(u.get("output") or 0) for u in usages),
        "request_ms": round(sum(float(u.get("elapsed_ms") or 0) for u in usages)),
        "tool_ms": 0,
        "retries": 0,
    }
    with open(usage_path, "w") as handle:
        for key, value in values.items():
            handle.write(f"{key}={value}\n")
events_path = os.environ.get("TERAT_EVENTS_FILE", "")
if events_path and calls:
    with open(events_path, "w") as handle:
        for index, call in enumerate(calls, 1):
            handle.write(json.dumps({
                "type": "tool_call", "turn": index, "tool": call.get("name", "tool"),
                "status": "ok" if call.get("status", "ok") == "ok" else "failed",
                "duration_ms": 0, "result_bytes": 0,
            }) + "\n")
if p.stderr:
    sys.stderr.write(p.stderr)
if result:
    sys.stdout.write(str(result.get("text") or ""))
    if result.get("text") and not str(result.get("text")).endswith("\n"):
        sys.stdout.write("\n")
    sys.exit(0 if result.get("outcome") == "complete" else 1)
sys.exit(p.returncode or 1)
