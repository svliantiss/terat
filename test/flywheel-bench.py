#!/usr/bin/env python3
"""Repeatable subagent-flywheel benchmark with exact task attribution.

Every task is a real terat ACP task through the generic delegate adapter:
a fresh worktree on the configured node, a fast-acp/pi worker, and measured
tokens/model calls/tool calls/timing from the task's own usage.json.

Default tasks use a small git fixture repository; each of the representative
categories has an executable quality check, so a cheap wrong answer cannot pass:

  read-only      read a codename from README
  multi-file     fix a bug, update README, run the test
  debug          find and fix the failing shell test using tool calls
  review         review without editing and name the bug
  long-context   find a sentinel line in a 2000-line file
  concurrent     two independent tasks in parallel worktrees

Usage:
  test/flywheel-bench.py --node svlbox --agent fast-acp
  test/flywheel-bench.py --tasks read-only,review --repeats 2
  test/flywheel-bench.py --out research.local/bench/flywheel

The runner needs the `delegate` adapter (default ~/.local/bin/delegate) and a
configured terat node. Results are retained as timestamped JSON + Markdown under
the output directory (default research.local/bench/flywheel, gitignored).
"""
import argparse
import base64
import concurrent.futures
import json
import os
import pathlib
import shlex
import shutil
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
FIXTURE_FILES = {
    "README.md": "# Flywheel fixture\n\nProject codename: OSPREY-42.\n\nRun `./test.sh` to check the shell library.\n",
    "lib/math.sh": "add() { echo $(( $1 - $2 )); }\nmul() { echo $(( $1 * $2 )); }\n",
    "test.sh": "#!/bin/sh\nset -eu\n. ./lib/math.sh\n[ \"$(add 2 3)\" = \"5\" ] || { echo 'add failed'; exit 1; }\n[ \"$(mul 2 3)\" = \"6\" ] || { echo 'mul failed'; exit 1; }\necho tests-pass\n",
}
NOTES = "".join(
    ("THE-MAGIC-LINE-7F3A\n" if i == 1234 else f"filler line {i}\n")
    for i in range(1, 2001)
)
FIXTURE_FILES["NOTES.txt"] = NOTES

TASKS = {
    "read-only": {
        "prompt": "Read README.md and reply with the project codename only.",
        "check": lambda r: r["usage"] and "osprey-42" in (r.get("answer") or "").lower(),
    },
    "multi-file": {
        "prompt": "Fix the failing test in lib/math.sh so ./test.sh passes, add one sentence to README.md describing the fix, and run ./test.sh to verify. Keep the change minimal.",
        "check": lambda r, test_ok: bool(r["usage"]) and test_ok and r["usage"].get("diff", {}).get("files", 0) >= 2,
    },
    "debug": {
        "prompt": "The test ./test.sh is failing. Find the bug using the shell and fix it; keep changes minimal. Reply with the root cause.",
        "check": lambda r, test_ok: bool(r["usage"]) and test_ok and r["usage"].get("tool_calls", 0) >= 1,
    },
    "review": {
        "prompt": "Review lib/math.sh without editing any file. Reply with the bug and the one-line fix.",
        "check": lambda r: bool(r["usage"]) and r["usage"].get("diff", {}).get("files", 0) == 0 and any(
            word in (r.get("answer") or "").lower() for word in ("subtract", "minus", "should add", "plus")
        ),
    },
    "long-context": {
        "prompt": "Read NOTES.txt and report only the 1-based line number of the line containing THE-MAGIC-LINE-7F3A.",
        "check": lambda r: bool(r["usage"]) and "1234" in (r.get("answer") or ""),
    },
}
TASK_ORDER = ["read-only", "multi-file", "debug", "review", "long-context", "concurrent"]


def run(cmd, *, input_text=None, timeout=None, cwd=None, check=False):
    try:
        proc = subprocess.run(
            cmd,
            input=input_text.encode() if isinstance(input_text, str) else input_text,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
            cwd=cwd,
        )
    except subprocess.TimeoutExpired as exc:
        return {"rc": "timeout", "out": (exc.stdout or b"").decode(errors="replace"), "err": (exc.stderr or b"").decode(errors="replace")}
    result = {"rc": proc.returncode, "out": proc.stdout.decode(errors="replace"), "err": proc.stderr.decode(errors="replace")}
    if check and proc.returncode != 0:
        raise RuntimeError(f"{cmd!r} failed ({proc.returncode}): {result['err'][-500:]}")
    return result


class Target:
    def __init__(self, node):
        node = node or os.environ.get("FLYWHEEL_NODE", "")
        if not node:
            node = detect_node()
        self.node = node
        self.remote = self.node not in ("", "local", "localhost", "127.0.0.1")

    def cmd(self, shell):
        if self.remote:
            return ["ssh", "-o", "BatchMode=yes", self.node, shell]
        return ["sh", "-c", shell]

    def shell(self, shell, **kw):
        return run(self.cmd(shell), **kw)


def detect_node():
    host = os.uname().nodename.lower()
    nodes = []
    try:
        for line in (pathlib.Path.home() / ".config" / "terat" / "nodes").read_text().splitlines():
            row = line.strip()
            if not row or row.startswith("#"):
                continue
            parts = row.split()
            if len(parts) >= 2:
                nodes.append((parts[0], parts[1]))
    except OSError:
        return "local"
    for name, target in nodes:
        low = name.lower()
        if target == "local" and low in host:
            return "local"
        if target != "local" and (host == low or host == target.lower()):
            return "local"
    for name, target in nodes:
        if target != "local":
            return target
    return "local"


def setup_fixture(target, path):
    entries = []
    for name, content in FIXTURE_FILES.items():
        entries.append(
            f"mkdir -p \"$repo/{os.path.dirname(name)}\" 2>/dev/null || :\n"
            f"printf '%s' {shlex.quote(base64.b64encode(content.encode()).decode())} | base64 -d > \"$repo/{name}\"\n"
        )
    script = (
        "set -eu\n"
        f"repo={shlex.quote(path)}\n"
        "command -v git >/dev/null 2>&1 || { echo 'git missing' >&2; exit 1; }\n"
        "command -v base64 >/dev/null 2>&1 || { echo 'base64 missing' >&2; exit 1; }\n"
        "rm -rf \"$repo\"\n"
        "mkdir -p \"$repo\"\n"
        + "".join(entries)
        + "cd \"$repo\"\n"
        "git init -q\n"
        "git config user.email benchmark@example.invalid\n"
        "git config user.name flywheel-bench\n"
        "git add .\n"
        "git commit -qm 'fixture baseline'\n"
    )
    res = run(target.cmd("sh -s"), input_text=script, timeout=120)
    if res["rc"] != 0:
        raise RuntimeError(f"could not create fixture on {target.node or 'local'}: {res['err'][-800:]}")


def delegate_bin():
    candidates = [
        os.environ.get("FLYWHEEL_DELEGATE", ""),
        shutil.which("delegate") or "",
        str(pathlib.Path.home() / ".local" / "bin" / "delegate"),
        str(ROOT.parent / "zevo" / "integrations" / "subagent-flywheel" / "delegate.mjs"),
    ]
    for candidate in candidates:
        if candidate and os.path.exists(candidate):
            return candidate
    raise RuntimeError("delegate adapter not found; install ~/.local/bin/delegate")



def run_task(args, target, repo, name, prompt, parent_session, parent_tool):
    cmd = [
        delegate_bin(),
        "--harness", "flywheel-bench",
        "--agent", args.agent,
        "--repo", repo,
        "--parent-session", parent_session,
        "--parent-tool", parent_tool,
        "--idempotency-key", f"{parent_session}-{parent_tool}-{time.time_ns()}",
        "--timeout-ms", str(args.timeout * 1000),
    ]
    if args.node:
        cmd += ["--node", args.node]
    if args.model:
        cmd += ["--model", args.model]
    if args.workspace_mode:
        cmd += ["--workspace-mode", args.workspace_mode]
    cmd += ["--", prompt]
    started = time.perf_counter_ns()
    res = run(cmd, timeout=args.timeout + 30)
    wall_ms = (time.perf_counter_ns() - started) / 1e6
    parsed = None
    try:
        parsed = json.loads(res["out"])
    except Exception:
        pass
    if not isinstance(parsed, dict):
        return {
            "task": name,
            "ok": False,
            "exit": res["rc"],
            "wall_ms": round(wall_ms, 1),
            "answer": "",
            "error": res["err"][-800:] or res["out"][-800:],
            "usage": None,
        }
    parsed["task"] = name
    parsed["runner_wall_ms"] = round(wall_ms, 1)
    parsed["exit"] = res["rc"]
    return parsed


def check_test_passes(target, workspace):
    if not workspace:
        return False
    res = target.shell(f"cd {shlex.quote(workspace)} && sh test.sh", timeout=30)
    return res["rc"] == 0 and "tests-pass" in res["out"]


def summarize(results):
    fields = ["model_calls", "tool_calls", "prompt_tokens", "cached_tokens", "completion_tokens", "retries"]
    summary = {
        "tasks": len(results),
        "passed": sum(1 for r in results if r["ok"]),
        "failed": sum(1 for r in results if not r["ok"]),
        "runner_wall_ms": round(sum(r.get("runner_wall_ms", 0) or 0 for r in results), 1),
        "usage": {field: sum((r.get("usage") or {}).get(field, 0) or 0 for r in results) for field in fields},
    }
    summary["usage"]["total_tokens"] = sum(
        ((r.get("usage") or {}).get("prompt_tokens", 0) or 0)
        + ((r.get("usage") or {}).get("completion_tokens", 0) or 0)
        for r in results
    )
    return summary


def markdown(report):
    lines = [
        f"# Flywheel benchmark {report['started']}",
        "",
        f"- node: `{report['node']}`",
        f"- agent: `{report['agent']}`",
        f"- model: `{report['model'] or 'default'}`",
        f"- path: `{report['path']}`",
        f"- tasks: {report['summary']['passed']}/{report['summary']['tasks']} passed",
        "",
        "| task | ok | runner ms | task wall ms | model calls | tool calls | prompt | cached | completion | files |",
        "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for r in report["results"]:
        u = r.get("usage") or {}
        lines.append(
            f"| {r['task']} | {'yes' if r['ok'] else 'NO'} | {r.get('runner_wall_ms', 0):.1f} | {u.get('wall_ms', 0)} | "
            f"{u.get('model_calls', 0)} | {u.get('tool_calls', 0)} | {u.get('prompt_tokens', 0)} | "
            f"{u.get('cached_tokens', 0)} | {u.get('completion_tokens', 0)} | {u.get('diff', {}).get('files', 0)} |"
        )
    lines += ["", f"Result: {'PASS' if report['summary']['failed'] == 0 else 'FAIL'}", ""]
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description="Run the terat subagent flywheel benchmark.")
    parser.add_argument("--node", default=os.environ.get("FLYWHEEL_NODE", ""), help="terat node (empty = delegate default)")
    parser.add_argument("--agent", default=os.environ.get("FLYWHEEL_AGENT", "fast-acp"))
    parser.add_argument("--model", default=os.environ.get("FLYWHEEL_MODEL", ""))
    parser.add_argument("--tasks", default=",".join(TASK_ORDER))
    parser.add_argument("--repeats", type=int, default=int(os.environ.get("FLYWHEEL_REPEATS", "1")))
    parser.add_argument("--repo", default=os.environ.get("FLYWHEEL_REPO", ""), help="existing repo; omitted uses the fixture")
    parser.add_argument("--fixture-repo", default=os.environ.get("FLYWHEEL_FIXTURE", "/tmp/terat-flywheel-fixture"))
    parser.add_argument("--workspace-mode", default="", help="delegate override; default worktree")
    parser.add_argument("--timeout", type=int, default=int(os.environ.get("FLYWHEEL_TIMEOUT", "900")), help="per-task seconds")
    parser.add_argument("--out", default=os.environ.get("FLYWHEEL_OUT", str(ROOT / "research.local" / "bench" / "flywheel")))
    parser.add_argument("--no-setup", action="store_true", help="do not recreate the fixture repo")
    args = parser.parse_args()

    wanted = [t.strip() for t in args.tasks.split(",") if t.strip()]
    if wanted == ["all"] or not wanted:
        wanted = TASK_ORDER
    unknown = [t for t in wanted if t not in TASK_ORDER]
    if unknown:
        raise SystemExit(f"unknown tasks: {', '.join(unknown)}; use {', '.join(TASK_ORDER)}")

    target = Target(args.node)
    repo = args.repo or args.fixture_repo
    if not args.repo and not args.no_setup:
        setup_fixture(target, repo)

    out_dir = pathlib.Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    stamp = time.strftime("%Y%m%dT%H%M%S", time.gmtime())
    parent_base = f"bench-{stamp}"
    results = []

    for repeat in range(1, args.repeats + 1):
        for name in wanted:
            if name == "concurrent":
                # Two independent tasks in parallel worktrees; the wall clock
                # is measured once for the pair.
                started = time.perf_counter_ns()
                prompts = [
                    ("read-only", "Read README.md and reply with the project codename only."),
                    ("read-only", "Write only 17"),
                ]
                with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
                    fs = [
                        pool.submit(
                            run_task,
                            args,
                            target,
                            repo,
                            "concurrent-a" if i == 0 else "concurrent-b",
                            prompt,
                            f"{parent_base}-{repeat}",
                            f"{name}-{i}",
                        )
                        for i, (_, prompt) in enumerate(prompts)
                    ]
                    sub = [f.result() for f in fs]
                wall_ms = round((time.perf_counter_ns() - started) / 1e6, 1)
                ok = all(s.get("ok") and s.get("usage") for s in sub)
                ok = ok and "osprey-42" in (sub[0].get("answer") or "").lower()
                ok = ok and "17" in (sub[1].get("answer") or "")
                usage = dict((sub[0].get("usage") or {}))
                for field in ("model_calls", "tool_calls", "prompt_tokens", "cached_tokens", "completion_tokens", "retries", "wall_ms"):
                    usage[field] = sum((s.get("usage") or {}).get(field, 0) or 0 for s in sub)
                results.append({
                    "task": f"concurrent-{repeat}",
                    "ok": bool(ok),
                    "runner_wall_ms": wall_ms,
                    "usage": usage,
                    "children": [{"task_id": s.get("taskId"), "ok": s.get("ok"), "usage": s.get("usage"), "answer": s.get("answer")} for s in sub],
                })
                print(f"concurrent-{repeat}: {'OK' if ok else 'FAIL'} wall={wall_ms:.1f}ms", flush=True)
                continue

            spec = TASKS[name]
            r = run_task(args, target, repo, name, spec["prompt"], f"{parent_base}-{repeat}", f"{name}-{repeat}")
            usage = r.get("usage") or {}
            if name in ("multi-file", "debug"):
                test_ok = check_test_passes(target, r.get("workspace"))
                ok = bool(r.get("ok") and r.get("usage") and spec["check"](r, test_ok))
                r["test_passed"] = test_ok
            else:
                ok = bool(r.get("ok") and spec["check"](r))
            r["ok"] = ok
            results.append(r)
            print(
                f"{name}-{repeat}: {'OK' if ok else 'FAIL'} wall={r.get('runner_wall_ms', 0):.1f}ms "
                f"model_calls={usage.get('model_calls', 0)} tool_calls={usage.get('tool_calls', 0)} "
                f"tokens={usage.get('prompt_tokens', 0)}/{usage.get('cached_tokens', 0)}/{usage.get('completion_tokens', 0)}",
                flush=True,
            )

    report = {
        "schema": "terat-flywheel-bench/v1",
        "started": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "finished": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "node": args.node or "default",
        "agent": args.agent,
        "model": args.model,
        "path": "delegate",
        "workspace_mode": args.workspace_mode or "worktree",
        "repo": repo,
        "tasks": wanted,
        "results": results,
        "summary": summarize(results),
    }
    json_path = out_dir / f"{stamp}.json"
    md_path = out_dir / f"{stamp}.md"
    json_path.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    md_text = markdown(report)
    md_path.write_text(md_text)
    (out_dir / "latest.json").write_text(json_path.read_text())
    (out_dir / "latest.md").write_text(md_text)
    print(md_text)
    print(f"retained: {json_path} {md_path}")
    print("RESULT=" + ("PASS" if report["summary"]["failed"] == 0 else "FAIL"))
    return 0 if report["summary"]["failed"] == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
