#!/usr/bin/env python3
"""TERAT_CMD wrapper around llx for the comparison harness.

Prints only the final answer to stdout and writes exact usage/tool events into
the task record paths terat exports. Requires the temp llx config via
XDG_CONFIG_HOME and TERAT_MODEL from terat's fast-acp config translation.
"""
import json
import os
import subprocess
import sys

LLX = os.environ.get("COMPARE_LLX_BIN", "/tmp/comp/llx/llx")
prompt = sys.argv[1] if len(sys.argv) > 1 else sys.stdin.read()
model = os.environ.get("TERAT_MODEL", "")
cmd = [LLX, "exec", "-y", "--json", "--provider", "zevo", "--reasoning", "low",
       "-m", model, "-C", os.getcwd(), prompt]
p = subprocess.run(cmd, env=os.environ.copy(), stdin=subprocess.DEVNULL,
                   capture_output=True, text=True)
events = []
for line in p.stdout.splitlines():
    line = line.strip()
    if not line.startswith("{"):
        continue
    try:
        events.append(json.loads(line))
    except Exception:
        pass
completed = next((e for e in events if e.get("type") == "run.completed"), None)
turns = [e for e in events if e.get("type") == "turn"]
calls = [e for e in events if e.get("type") == "tool.call"]
results = {e.get("id"): e for e in events if e.get("type") == "tool.result"}
model_ms = sum(float(t.get("model_ms") or 0) for t in turns)
tool_ms = 0.0
tool_rows = []
for call in calls:
    res = results.get(call.get("id"))
    duration = 0.0
    if res and isinstance(call.get("ms"), (int, float)) and isinstance(res.get("ms"), (int, float)):
        duration = max(0.0, float(res["ms"]) - float(call["ms"]))
        tool_ms += duration
    tool_rows.append({
        "type": "tool_call",
        "turn": call.get("turn", 0),
        "tool": call.get("name", ""),
        "status": "failed" if (res or {}).get("failed") or (res or {}).get("fatal") else "ok",
        "duration_ms": round(duration, 1),
        "result_bytes": len(str((res or {}).get("output", ""))),
    })
usage = ((completed or {}).get("usage") or {}).get("agent") or {}
usage_path = os.environ.get("TERAT_WORKER_USAGE_FILE", "")
if usage_path:
    values = {
        "model_calls": len(turns),
        "tool_calls": len(calls),
        "prompt_tokens": int(usage.get("input_tokens") or 0),
        "cached_tokens": int(usage.get("cached_tokens") or 0),
        "completion_tokens": int(usage.get("output_tokens") or 0),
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
if completed:
    sys.stdout.write(str(completed.get("answer") or ""))
    if completed.get("answer") and not str(completed.get("answer")).endswith("\n"):
        sys.stdout.write("\n")
    sys.exit(0 if completed.get("status") == "done" else 1)
sys.exit(p.returncode or 1)
