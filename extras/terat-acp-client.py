#!/usr/bin/env python3
"""Reference terat ACP client (optional example; terat itself is sh + awk).

Usage:
  terat-acp-client.py --cwd /repo --agent fast-acp -- "task"
  terat-acp-client.py --cwd /repo --cancel-after 5 -- "task"

It initializes one ACP connection, creates a worktree/cwd session, streams the
answer chunks (matched by sessionId), optionally sends session/cancel after N
seconds, and prints one JSON object with the task metadata/usage. For status
and waiting by task id use extras/terat-wait.sh; cancellation is only possible
on the connection that owns the turn.
"""
import argparse
import json
import os
import select
import subprocess
import sys
import time

def send(proc, message):
    proc.stdin.write(json.dumps(message) + "\n")
    proc.stdin.flush()

def read_until_id(proc, want_id, cancel_after=0, session_id=""):
    deadline = time.monotonic() + cancel_after if cancel_after else None
    cancelled = False
    answer = []
    while True:
        timeout = None
        if deadline is not None and not cancelled:
            timeout = max(0.0, deadline - time.monotonic())
        ready, _, _ = select.select([proc.stdout], [], [], timeout) if timeout is not None else ([proc.stdout], [], [])
        if not ready:
            if deadline is not None and not cancelled and session_id:
                send(proc, {"jsonrpc": "2.0", "method": "session/cancel", "params": {"sessionId": session_id}})
                cancelled = True
            continue
        line = proc.stdout.readline()
        if not line:
            raise RuntimeError("terat acp exited before responding")
        try:
            message = json.loads(line)
        except Exception:
            continue
        if message.get("method") == "session/update":
            update = (message.get("params") or {}).get("update") or {}
            if update.get("sessionUpdate") == "agent_message_chunk":
                content = update.get("content") or {}
                if content.get("type") == "text":
                    answer.append(str(content.get("text") or ""))
            continue
        if message.get("id") == want_id:
            if "error" in message:
                raise RuntimeError("acp error: " + json.dumps(message["error"]))
            result = message.get("result") or {}
            return result, "".join(answer)

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--cwd", default=os.getcwd())
    parser.add_argument("--agent", default=os.environ.get("TERAT_ACP_AGENT", "fast-acp"))
    parser.add_argument("--model", default=os.environ.get("TERAT_ACP_MODEL", ""))
    parser.add_argument("--idempotency-key", default="")
    parser.add_argument("--parent-session", default="")
    parser.add_argument("--parent-tool", default="")
    parser.add_argument("--harness", default="reference-client")
    parser.add_argument("--cancel-after", type=float, default=0)
    parser.add_argument("--terat-bin", default=os.environ.get("TERAT_BIN", "terat"))
    parser.add_argument("task")
    args = parser.parse_args()
    if not os.path.isdir(args.cwd):
        parser.error("--cwd must be an existing directory")
    proc = subprocess.Popen(
        [args.terat_bin, "acp"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=sys.stderr,
        text=True,
        bufsize=1,
    )
    try:
        send(proc, {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": 1}})
        read_until_id(proc, 1)
        meta = {"harness": args.harness}
        if args.parent_session:
            meta["parentSessionId"] = args.parent_session
        if args.parent_tool:
            meta["parentToolId"] = args.parent_tool
        send(proc, {
            "jsonrpc": "2.0", "id": 2, "method": "session/new",
            "params": {"cwd": args.cwd, "mcpServers": [], "_meta": {"terat": meta}},
        })
        created, _ = read_until_id(proc, 2)
        session_id = str(created.get("sessionId") or "")
        if args.agent:
            options = created.get("configOptions") or []
            current = next((o.get("currentValue") for o in options if o.get("id") == "_agent"), None)
            if current != args.agent:
                send(proc, {"jsonrpc": "2.0", "id": 3, "method": "session/set_config_option",
                            "params": {"sessionId": session_id, "configId": "_agent", "value": args.agent}})
                read_until_id(proc, 3)
            if args.model:
                current = next((o.get("currentValue") for o in options if o.get("id") == "model"), None)
                if current != args.model:
                    send(proc, {"jsonrpc": "2.0", "id": 4, "method": "session/set_config_option",
                                "params": {"sessionId": session_id, "configId": "model", "value": args.model}})
                    read_until_id(proc, 4)
        prompt_meta = {}
        if args.idempotency_key:
            prompt_meta["idempotencyKey"] = args.idempotency_key
        if args.parent_tool:
            prompt_meta["parentToolId"] = args.parent_tool
        request = {
            "jsonrpc": "2.0", "id": 5, "method": "session/prompt",
            "params": {"sessionId": session_id, "prompt": [{"type": "text", "text": args.task}]},
        }
        if prompt_meta:
            request["params"]["_meta"] = {"terat": prompt_meta}
        send(proc, request)
        prompted, answer = read_until_id(proc, 5, args.cancel_after, session_id)
        task = (prompted.get("_meta") or {}).get("terat") or {}
        print(json.dumps({
            "ok": prompted.get("stopReason") != "cancelled",
            "answer": answer,
            "stopReason": prompted.get("stopReason", ""),
            "taskId": task.get("task_id", ""),
            "usage": task.get("usage"),
            "task": task,
        }, indent=2))
    finally:
        try:
            proc.stdin.close()
        except Exception:
            pass
        try:
            proc.wait(timeout=5)
        except Exception:
            proc.terminate()

if __name__ == "__main__":
    main()
