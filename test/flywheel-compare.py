#!/usr/bin/env python3
"""Compare the flywheel tasks across harnesses on one host.

Runs the same fixture tasks through terat's delegate adapter and through
external agent harnesses (llx, hax, OpenHands CLI), retaining per-section
timings and exact usage where the harness exposes it. External harnesses run
locally on this Mac against the same configured Zevo endpoint/model; nothing
prints or stores the key in the report.

Usage:
  test/flywheel-compare.py --tasks read-only,multi-file,debug,review,long-context
  test/flywheel-compare.py --harnesses terat,llx,hax,openhands --repeats 1
"""
import argparse
import concurrent.futures
import datetime as dt
import importlib.util
import json
import os
import pathlib
import select
import shutil
import statistics as st
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
BASE_REPO = pathlib.Path("/tmp/flywheel-compare-fixture")
RUNS = pathlib.Path("/tmp/flywheel-compare-runs")
HOMES = pathlib.Path("/tmp/flywheel-compare-home")
OUT_DEFAULT = ROOT / "research.local" / "bench" / "flywheel-compare"
SETTINGS = pathlib.Path(os.path.expanduser("~/.config/terat/settings"))

spec = importlib.util.spec_from_file_location("flywheel_bench", ROOT / "test" / "flywheel-bench.py")
fw = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fw)

PROMPTS = {
    "read-only": "Read README.md and reply with the project codename only.",
    "multi-file": "Fix the failing test in lib/math.sh so ./test.sh passes, add one sentence to README.md describing the fix, and run ./test.sh to verify. Keep the change minimal.",
    "debug": "The test ./test.sh is failing. Find the bug using the shell and fix it; keep changes minimal. Reply with the root cause.",
    "review": "Review lib/math.sh without editing any file. Reply with the bug and the one-line fix.",
    "long-context": "Read NOTES.txt and report only the 1-based line number of the line containing THE-MAGIC-LINE-7F3A.",
}
TASK_ORDER = ["read-only", "multi-file", "debug", "review", "long-context"]


def settings():
    d = {}
    for line in SETTINGS.read_text().splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            d[k] = v
    return d


def run(cmd, *, cwd=None, env=None, input_text=None, timeout=None):
    started = time.perf_counter()
    try:
        p = subprocess.run(cmd, cwd=cwd, env=env, input=input_text, stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, timeout=timeout)
        return {"rc": p.returncode, "out": p.stdout, "err": p.stderr, "wall_ms": (time.perf_counter() - started) * 1000}
    except subprocess.TimeoutExpired as exc:
        return {"rc": "timeout", "out": exc.stdout or b"", "err": exc.stderr or b"", "wall_ms": (time.perf_counter() - started) * 1000}


def setup_base():
    shutil.rmtree(BASE_REPO, ignore_errors=True)
    fw.setup_fixture(fw.Target("local"), str(BASE_REPO))


def fresh_workdir(harness, task, repeat):
    dst = RUNS / harness / f"{task}-{repeat}"
    shutil.rmtree(dst, ignore_errors=True)
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(BASE_REPO, dst, symlinks=True)
    return dst


def changed_files(path):
    r = run(["git", "-C", str(path), "status", "--porcelain"], timeout=20)
    return len([line for line in r["out"].decode(errors="replace").splitlines() if line.strip()])


def test_passes(path):
    r = run(["sh", "test.sh"], cwd=str(path), timeout=30)
    return r["rc"] == 0 and "tests-pass" in r["out"].decode(errors="replace")


def check_quality(task, answer, changed, tools, test_ok):
    answer = (answer or "").lower()
    if task == "read-only":
        return "osprey-42" in answer
    if task == "multi-file":
        return bool(test_ok and changed >= 2)
    if task == "debug":
        return bool(test_ok and changed >= 1 and (tools is None or tools >= 1))
    if task == "review":
        return changed == 0 and any(w in answer for w in ("subtract", "minus", "should add", "plus", "sum", "+"))
    if task == "long-context":
        return "1234" in answer
    return False


def make_llx_config(endpoint):
    home = HOMES / "llx"
    cfg = home / "llx"
    cfg.mkdir(parents=True, exist_ok=True)
    path = cfg / "settings.json"
    path.write_text(json.dumps({"hosts": [{
        "name": "zevo", "url": endpoint["url"], "key": endpoint["key"],
        "models": [endpoint["model"]], "context": 200000, "output": 16000, "reasoning": True,
    }]}))
    os.chmod(path, 0o600)
    return home


def make_harness_env(harness, endpoint):
    env = os.environ.copy()
    if harness == "llx":
        env.update({
            "XDG_CONFIG_HOME": str(make_llx_config(endpoint)),
            "LLX_LOCAL": "0", "LLX_UPDATE_CHECK": "0", "LLX_MODELS_REFRESH": "0",
            "LLX_SESSIONS": str(HOMES / "llx" / "sessions"),
        })
    elif harness == "hax":
        home = HOMES / "hax"
        for k in ("config", "state", "data"):
            (home / k).mkdir(parents=True, exist_ok=True)
        env.update({
            "HAX_PROVIDER": "openai-compatible",
            "HAX_OPENAI_BASE_URL": endpoint["url"],
            "HAX_OPENAI_API_KEY": endpoint["key"],
            "HAX_MODEL": endpoint["model"],
            "HAX_EFFORT": "low",
            "HAX_CATALOG_URL": "",
            "XDG_CONFIG_HOME": str(home),
            "XDG_STATE_HOME": str(home / "state"),
            "XDG_DATA_HOME": str(home / "data"),
        })
    elif harness == "openhands":
        home = HOMES / "openhands"
        home.mkdir(parents=True, exist_ok=True)
        env.update({
            "HOME": str(home),
            "LLM_API_KEY": endpoint["key"],
            "LLM_BASE_URL": endpoint["url"],
            "LLM_MODEL": "openai/" + endpoint["model"],
            "OPENHANDS_SUPPRESS_BANNER": "1",
        })
    return env


def llx_command(endpoint, workdir, prompt):
    return ["/tmp/comp/llx/llx", "exec", "-y", "--json", "--provider", "zevo",
            "--reasoning", "low", "-m", endpoint["model"], "-C", str(workdir), prompt]


def parse_llx(r, workdir, task, task_id):
    events = []
    for line in r["out"].decode(errors="replace").splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            events.append(json.loads(line))
        except Exception:
            pass
    completed = next((e for e in events if e.get("type") == "run.completed"), None)
    if not completed:
        return {"harness": "llx", "task": task, "ok": False, "error": r["err"][-800:].decode(errors="replace") or r["out"][-800:].decode(errors="replace"), "runner_ms": round(r["wall_ms"], 1)}
    turns = [e for e in events if e.get("type") == "turn"]
    calls = [e for e in events if e.get("type") == "tool.call"]
    results = {e.get("id"): e for e in events if e.get("type") == "tool.result"}
    tool_ms = 0.0
    for c in calls:
        res = results.get(c.get("id"))
        if res and isinstance(c.get("ms"), (int, float)) and isinstance(res.get("ms"), (int, float)):
            tool_ms += max(0.0, float(res["ms"]) - float(c["ms"]))
    model_ms = sum(float(t.get("model_ms") or 0) for t in turns)
    duration = float(completed.get("duration_ms") or 0)
    usage = (completed.get("usage") or {}).get("agent") or {}
    answer = completed.get("answer") or ""
    changed = changed_files(workdir)
    test_ok = test_passes(workdir) if task in ("multi-file", "debug") else None
    ok = completed.get("status") == "done" and check_quality(task, answer, changed, len(calls), test_ok)
    return {
        "harness": "llx", "task": task, "task_id": task_id, "ok": bool(ok), "answer": answer,
        "runner_ms": round(r["wall_ms"], 1), "startup_ms": round(r["wall_ms"] - duration, 1),
        "task_wall_ms": round(duration, 1), "queue_ms": None, "setup_ms": None,
        "model_ms": round(model_ms, 1), "tool_ms": round(tool_ms, 1),
        "residual_ms": round(duration - model_ms - tool_ms, 1),
        "model_calls": len(turns), "tool_calls": len(calls),
        "prompt_tokens": int(usage.get("input_tokens") or 0),
        "cached_tokens": int(usage.get("cached_tokens") or 0),
        "completion_tokens": int(usage.get("output_tokens") or 0),
        "changed_files": changed, "test_passed": test_ok,
    }


def parse_hax(r, workdir, task, task_id):
    events = []
    for line in r["out"].decode(errors="replace").splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            events.append(json.loads(line))
        except Exception:
            pass
    result = next((e for e in events if e.get("type") == "result"), None)
    if not result:
        return {"harness": "hax", "task": task, "ok": False, "error": r["err"][-800:].decode(errors="replace") or r["out"][-800:].decode(errors="replace"), "runner_ms": round(r["wall_ms"], 1)}
    usages = [e.get("usage") or {} for e in events if e.get("kind") == "turn_usage"]
    calls = [e for e in events if e.get("kind") == "tool_call"]
    model_ms = sum(float(u.get("elapsed_ms") or 0) for u in usages)
    duration = float(result.get("elapsed_ms") or 0)
    answer = result.get("text") or ""
    changed = changed_files(workdir)
    test_ok = test_passes(workdir) if task in ("multi-file", "debug") else None
    ok = result.get("outcome") == "complete" and check_quality(task, answer, changed, len(calls), test_ok)
    return {
        "harness": "hax", "task": task, "task_id": task_id, "ok": bool(ok), "answer": answer,
        "runner_ms": round(r["wall_ms"], 1), "startup_ms": round(r["wall_ms"] - duration, 1),
        "task_wall_ms": round(duration, 1), "queue_ms": None, "setup_ms": None,
        "model_ms": round(model_ms, 1), "tool_ms": None,
        "residual_ms": round(duration - model_ms, 1),
        "model_calls": int(result.get("turns") or len(usages)), "tool_calls": len(calls),
        "prompt_tokens": sum(int(u.get("input") or 0) for u in usages),
        "cached_tokens": sum(int(u.get("cached") or 0) for u in usages),
        "completion_tokens": sum(int(u.get("output") or 0) for u in usages),
        "changed_files": changed, "test_passed": test_ok,
    }


def parse_fast_acp(r, workdir, task, task_id, usage_path):
    answer = r["out"].decode(errors="replace").strip()
    usage = {}
    try:
        for line in pathlib.Path(usage_path).read_text().splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                usage[k] = v
    except Exception:
        pass
    if not usage:
        return {"harness": "fast-acp", "task": task, "ok": False,
                "error": r["err"][-800:].decode(errors="replace") or r["out"][-800:].decode(errors="replace"),
                "runner_ms": round(r["wall_ms"], 1)}

    def num(key):
        try:
            return int(float(usage.get(key) or 0))
        except Exception:
            return 0

    duration = r["wall_ms"]
    model_ms = num("request_ms")
    tool_ms = num("tool_ms")
    changed = changed_files(workdir)
    test_ok = test_passes(workdir) if task in ("multi-file", "debug") else None
    ok = r["rc"] == 0 and check_quality(task, answer, changed, num("tool_calls"), test_ok)
    return {
        "harness": "fast-acp", "task": task, "task_id": task_id, "ok": bool(ok), "answer": answer,
        "runner_ms": round(duration, 1), "startup_ms": 0.0,
        "task_wall_ms": round(duration, 1), "queue_ms": None, "setup_ms": None,
        "model_ms": round(model_ms, 1), "tool_ms": round(tool_ms, 1),
        "residual_ms": round(max(0.0, duration - model_ms - tool_ms), 1),
        "model_calls": num("model_calls"), "tool_calls": num("tool_calls"),
        "prompt_tokens": num("prompt_tokens"), "cached_tokens": num("cached_tokens"),
        "completion_tokens": num("completion_tokens"),
        "changed_files": changed, "test_passed": test_ok,
    }


def parse_openhands(r, workdir, task, task_id, before_dirs, home):
    events = []
    for line in r["out"].decode(errors="replace").splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            events.append(json.loads(line))
        except Exception:
            pass
    if not events:
        return {"harness": "openhands", "task": task, "ok": False, "error": r["err"][-800:].decode(errors="replace") or r["out"][-800:].decode(errors="replace"), "runner_ms": round(r["wall_ms"], 1)}

    def ts(value):
        return dt.datetime.fromisoformat(value)

    def content_text(message):
        c = (message or {}).get("content")
        if isinstance(c, str):
            return c
        if isinstance(c, list):
            return "".join(str(part.get("text") or "") for part in c if isinstance(part, dict))
        return ""

    timed = []
    for e in events:
        if e.get("timestamp"):
            timed.append((ts(e["timestamp"]), e))
    timed.sort(key=lambda x: x[0])
    user_events = [(t, e) for t, e in timed if e.get("kind") == "MessageEvent" and (e.get("source") == "user" or (e.get("llm_message") or {}).get("role") == "user")]
    if not user_events:
        return {"harness": "openhands", "task": task, "ok": False, "error": "no user event", "runner_ms": round(r["wall_ms"], 1)}
    start = user_events[0][0]
    last = start
    model_ms = 0.0
    tool_ms = 0.0
    tool_calls = 0
    model_calls = 0
    answer = ""
    for t, e in timed:
        if t <= start:
            continue
        kind = e.get("kind")
        if kind == "ActionEvent":
            model_ms += max(0.0, (t - last).total_seconds() * 1000)
            model_calls += 1
            tool_calls += 1
            last = t
        elif kind == "ObservationEvent":
            tool_ms += max(0.0, (t - last).total_seconds() * 1000)
            last = t
        elif kind == "MessageEvent" and e.get("source") == "agent":
            model_ms += max(0.0, (t - last).total_seconds() * 1000)
            model_calls += 1
            last = t
            answer = content_text(e.get("llm_message"))
    active = max(0.0, (last - start).total_seconds() * 1000)
    after = set((home / ".openhands" / "conversations").glob("*")) if (home / ".openhands" / "conversations").exists() else set()
    new = sorted(after - before_dirs, key=lambda p: p.stat().st_mtime, reverse=True)
    prompt_tokens = cached_tokens = completion_tokens = 0
    if new:
        try:
            state = json.loads((new[0] / "base_state.json").read_text())
            usage = ((state.get("stats") or {}).get("usage_to_metrics") or {})
            for metric in usage.values():
                tok = metric.get("accumulated_token_usage") or {}
                prompt_tokens += int(tok.get("prompt_tokens") or 0)
                cached_tokens += int(tok.get("cache_read_tokens") or 0)
                completion_tokens += int(tok.get("completion_tokens") or 0)
        except Exception:
            pass
    changed = changed_files(workdir)
    test_ok = test_passes(workdir) if task in ("multi-file", "debug") else None
    ok = check_quality(task, answer, changed, tool_calls, test_ok) and r["rc"] == 0
    return {
        "harness": "openhands", "task": task, "task_id": task_id, "ok": bool(ok), "answer": answer,
        "runner_ms": round(r["wall_ms"], 1), "startup_ms": round(r["wall_ms"] - active, 1),
        "task_wall_ms": round(active, 1), "queue_ms": None, "setup_ms": None,
        "model_ms": round(model_ms, 1), "tool_ms": round(tool_ms, 1),
        "residual_ms": round(active - model_ms - tool_ms, 1),
        "model_calls": model_calls, "tool_calls": tool_calls,
        "prompt_tokens": prompt_tokens, "cached_tokens": cached_tokens,
        "completion_tokens": completion_tokens,
        "changed_files": changed, "test_passed": test_ok,
    }


class TeratServer:
    def __init__(self, harness, agent, env):
        self.harness = harness
        self.agent = agent
        self.env = env
        self.proc = None
        self.startup_ms = None

    def start(self):
        delegate = os.environ.get("DELEGATE_BIN", str(pathlib.Path.home() / ".local/bin/delegate"))
        cmd = [delegate, "--serve", "--node", "local", "--agent", self.agent]
        started = time.perf_counter()
        self.proc = subprocess.Popen(cmd, env=self.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.DEVNULL, text=True, bufsize=1)
        ready, _, _ = select.select([self.proc.stdout], [], [], 15)
        if not ready:
            raise RuntimeError("persistent delegate server did not become ready")
        line = self.proc.stdout.readline().strip()
        try:
            message = json.loads(line)
        except Exception as exc:
            raise RuntimeError(f"persistent delegate server bad ready line: {line[:200]}") from exc
        if message.get("type") != "ready":
            raise RuntimeError(f"persistent delegate server failed: {line[:300]}")
        self.startup_ms = (time.perf_counter() - started) * 1000

    def job(self, job):
        started = time.perf_counter()
        self.proc.stdin.write(json.dumps(job) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            raise RuntimeError("persistent delegate server exited")
        return json.loads(line), (time.perf_counter() - started) * 1000

    def close(self):
        if not self.proc:
            return
        try:
            self.proc.stdin.close()
        except Exception:
            pass
        try:
            self.proc.wait(timeout=3)
        except Exception:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=2)
            except Exception:
                self.proc.kill()


SERVERS = {}


def terat_env(harness, endpoint):
    agent = "fast-acp" if harness == "terat" else harness.split("-", 1)[1]
    env = os.environ.copy()
    if harness in ("terat", "terat-llx", "terat-hax", "terat-openhands"):
        env["FAST_ACP_REASONING_EFFORT"] = "low"
    elif harness in ("terat-pi", "terat-codex"):
        env["TERAT_THINKING"] = "low"
    wrapper_dir = ROOT / "test" / "harness-wrappers"
    if harness == "terat-llx":
        home = make_llx_config(endpoint)
        env.update({
            "TERAT_CONFIG": str(SETTINGS),
            "XDG_CONFIG_HOME": str(home),
            "LLX_LOCAL": "0", "LLX_UPDATE_CHECK": "0", "LLX_MODELS_REFRESH": "0",
            "LLX_SESSIONS": str(home / "termsessions"),
            "TERAT_CMD": f"{sys.executable} {wrapper_dir / 'llx.py'} {{}}",
        })
    elif harness == "terat-hax":
        home = HOMES / "hax"
        for key in ("config", "state", "data"):
            (home / key).mkdir(parents=True, exist_ok=True)
        env["TERAT_COMPARE_HAX_HOME"] = str(home)
        env["TERAT_CMD"] = f"{sys.executable} {wrapper_dir / 'hax.py'} {{}}"
    elif harness == "terat-openhands":
        home = HOMES / "openhands"
        home.mkdir(parents=True, exist_ok=True)
        env["TERAT_COMPARE_OH_HOME"] = str(home)
        env["TERAT_CMD"] = f"{sys.executable} {wrapper_dir / 'openhands.py'} {{}}"
    return env


def run_harness(harness, task, repeat, endpoint):
    task_id = f"{harness}-{task}-{repeat}"
    if harness == "terat" or harness.startswith("terat-"):
        if harness in ("terat", "terat-llx", "terat-hax", "terat-openhands"):
            agent = "fast-acp"
        else:
            agent = harness.split("-", 1)[1]
        env = terat_env(harness, endpoint)
        server_startup = None
        if os.environ.get("COMPARE_TERAT_PERSISTENT", "1") != "0":
            try:
                server = SERVERS.get(harness)
                if server is None:
                    server = TeratServer(harness, agent, env)
                    server.start()
                    SERVERS[harness] = server
                server_startup = server.startup_ms
                d, wall = server.job({
                    "repo": str(BASE_REPO), "prompt": PROMPTS[task], "harness": "flywheel-compare",
                    "parentSession": "flywheel-compare", "parentTool": task_id, "timeoutMs": 600000,
                })
                r = {"wall_ms": wall}
            except Exception as exc:
                return {"harness": harness, "task": task, "ok": False, "error": str(exc), "runner_ms": 0}
        else:
            cmd = [os.environ.get("DELEGATE_BIN", str(pathlib.Path.home() / ".local/bin/delegate")),
                   "--node", "local", "--agent", agent,
                   "--repo", str(BASE_REPO), "--harness", "flywheel-compare",
                   "--parent-session", "flywheel-compare", "--parent-tool", task_id,
                   "--", PROMPTS[task]]
            r = run(cmd, env=env, timeout=600)
            try:
                d = json.loads(r["out"].decode(errors="replace"))
            except Exception:
                return {"harness": harness, "task": task, "ok": False, "error": r["err"][-800:].decode(errors="replace") or r["out"][-800:].decode(errors="replace"), "runner_ms": round(r["wall_ms"], 1)}
        u = d.get("usage") or {}
        ok = bool(d.get("ok") and u)
        measured = agent in ("fast-acp", "pi")
        if ok:
            ws = d.get("workspace") or ""
            test_ok = test_passes(ws) if task in ("multi-file", "debug") else None
            changed = int((u.get("diff") or {}).get("files") or 0)
            tools = int(u.get("tool_calls") or 0) if measured else None
            ok = check_quality(task, d.get("answer") or "", changed, tools, test_ok)
        else:
            test_ok = None
            changed = 0
        def usage_num(key):
            return u.get(key) if measured else None
        return {
            "harness": harness, "task": task, "task_id": d.get("taskId") or task_id, "ok": ok,
            "agent": agent, "usage_measured": measured, "server_startup_ms": server_startup,
            "answer": d.get("answer") or "", "runner_ms": round(r["wall_ms"], 1),
            "startup_ms": round(r["wall_ms"] - float(u.get("wall_ms") or 0), 1),
            "task_wall_ms": u.get("wall_ms") or 0, "queue_ms": u.get("queue_ms") or 0,
            "setup_ms": u.get("setup_ms") or 0, "model_ms": u.get("request_ms") or 0,
            "tool_ms": u.get("tool_ms") or 0,
            "residual_ms": max(0, float(u.get("wall_ms") or 0) - float(u.get("queue_ms") or 0) - float(u.get("setup_ms") or 0) - float(u.get("request_ms") or 0) - float(u.get("tool_ms") or 0)),
            "model_calls": usage_num("model_calls"), "tool_calls": usage_num("tool_calls"),
            "prompt_tokens": usage_num("prompt_tokens"), "cached_tokens": usage_num("cached_tokens"),
            "completion_tokens": usage_num("completion_tokens"),
            "changed_files": changed, "test_passed": test_ok,
        }
    if harness == "fast-acp":
        workdir = fresh_workdir(harness, task, repeat)
        home = HOMES / "fast-acp"
        home.mkdir(parents=True, exist_ok=True)
        events_path = home / f"{task}-{repeat}.events"
        usage_path = home / f"{task}-{repeat}.usage"
        for path in (events_path, usage_path):
            try:
                path.unlink()
            except FileNotFoundError:
                pass
        env = os.environ.copy()
        env.update({
            "FAST_ACP_ALLOW": "1",
            "FAST_ACP_YOLO": "1",
            "FAST_ACP_BASE_URL": endpoint["url"],
            "FAST_ACP_API_KEY": endpoint["key"],
            "FAST_ACP_MODEL": endpoint["model"],
            "FAST_ACP_REASONING_EFFORT": "low",
            "FAST_ACP_EVENTS_FILE": str(events_path),
            "FAST_ACP_USAGE_FILE": str(usage_path),
        })
        fast_acp = os.environ.get("COMPARE_FAST_ACP", str(pathlib.Path.home() / ".local/bin/fast-acp"))
        r = run([fast_acp, "-p", PROMPTS[task]], cwd=str(workdir), env=env, input_text=b"", timeout=600)
        result = parse_fast_acp(r, workdir, task, task_id, usage_path)
        shutil.rmtree(workdir, ignore_errors=True)
        return result
    workdir = fresh_workdir(harness, task, repeat)
    env = make_harness_env(harness, endpoint)
    if harness == "llx":
        r = run(llx_command(endpoint, workdir, PROMPTS[task]), cwd=str(workdir), env=env, timeout=600)
        result = parse_llx(r, workdir, task, task_id)
    elif harness == "hax":
        cmd = ["/tmp/comp/hax/hax", "--no-session", "--json", "-p", PROMPTS[task]]
        r = run(cmd, cwd=str(workdir), env=env, timeout=600)
        result = parse_hax(r, workdir, task, task_id)
    elif harness == "openhands":
        home = HOMES / "openhands"
        conv = home / ".openhands" / "conversations"
        before = set(conv.glob("*")) if conv.exists() else set()
        cmd = ["/tmp/comp/openhands/openhands", "--headless", "--json", "--override-with-envs", "--always-approve", "-t", PROMPTS[task]]
        r = run(cmd, cwd=str(workdir), env=env, timeout=600)
        result = parse_openhands(r, workdir, task, task_id, before, home)
    else:
        result = {"harness": harness, "task": task, "ok": False, "error": "unknown harness"}
    shutil.rmtree(workdir, ignore_errors=True)
    return result


def markdown(report):
    lines = [
        f"# Flywheel harness comparison {report['started']}",
        "",
        f"- host: `{report['host']}`",
        f"- model: `{report['model']}`",
        f"- tasks: {report['summary']['passed']}/{report['summary']['runs']} passed",
        "",
        "| task | harness | thinking | pass | runner | startup/client | task wall | model | tool | other | model calls | tool calls | prompt/cache/out |",
        "| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |",
    ]
    def ms(value):
        return "—" if value is None else f"{value:.0f}"
    def num(value):
        return "—" if value is None else f"{value}"
    for r in report["results"]:
        tokens = "—" if any(r.get(k) is None for k in ("prompt_tokens", "cached_tokens", "completion_tokens")) else (
            f"{r['prompt_tokens']}/{r['cached_tokens']}/{r['completion_tokens']}")
        lines.append(
            f"| {r['task']} | {r['harness']} | {r.get('thinking', 'default')} | {'yes' if r['ok'] else 'NO'} | {r.get('runner_ms', 0):.0f} | "
            f"{r.get('startup_ms', 0):.0f} | {r.get('task_wall_ms', 0):.0f} | {r.get('model_ms', 0):.0f} | "
            f"{ms(r.get('tool_ms'))} | "
            f"{r.get('residual_ms', 0):.0f} | {num(r.get('model_calls'))} | {num(r.get('tool_calls'))} | "
            f"{tokens} |"
        )
    lines += ["", "`startup/client` is process/session overhead before the task's own active interval. `other` is task wall minus model and tool; for hax it also contains tool time because hax's JSON stream has no tool timestamps. Terat queue/setup are included in its task wall and are available in the JSON report; external harnesses have no queue/setup columns.", ""]
    return "\n".join(lines)


def thinking_label(harness):
    if harness in ("terat", "terat-fast-acp", "terat-llx", "terat-hax", "fast-acp", "llx", "hax"):
        return "low"
    if harness in ("terat-pi", "terat-codex"):
        return "low"
    return "default"


def main():
    ap = argparse.ArgumentParser(description="Compare flywheel tasks across harnesses.")
    ap.add_argument("--harnesses", default="terat,llx,hax,openhands")
    ap.add_argument("--tasks", default=",".join(TASK_ORDER))
    ap.add_argument("--repeats", type=int, default=1)
    ap.add_argument("--out", default=str(OUT_DEFAULT))
    args = ap.parse_args()
    harnesses = [h.strip() for h in args.harnesses.split(",") if h.strip()]
    tasks = [t.strip() for t in args.tasks.split(",") if t.strip()]
    if tasks == ["all"] or not tasks:
        tasks = TASK_ORDER
    endpoint = settings()
    setup_base()
    (HOMES / "llx").mkdir(parents=True, exist_ok=True)
    results = []
    for repeat in range(1, args.repeats + 1):
        for task in tasks:
            for harness in harnesses:
                r = run_harness(harness, task, repeat, endpoint)
                r["repeat"] = repeat
                r["thinking"] = thinking_label(harness)
                results.append(r)
                print(f"{r['task']} {r['harness']}: {'OK' if r.get('ok') else 'FAIL'} runner={r.get('runner_ms', 0):.0f}ms startup={r.get('startup_ms', 0):.0f}ms task={r.get('task_wall_ms', 0):.0f}ms model={r.get('model_ms', 0):.0f}ms", flush=True)
    report = {
        "schema": "terat-flywheel-compare/v1",
        "started": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "host": os.uname().nodename,
        "model": endpoint.get("model", ""),
        "harnesses": harnesses,
        "tasks": tasks,
        "results": results,
        "summary": {"runs": len(results), "passed": sum(1 for r in results if r.get("ok"))},
    }
    out = pathlib.Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    stamp = time.strftime("%Y%m%dT%H%M%S", time.gmtime())
    (out / f"{stamp}.json").write_text(json.dumps(report, indent=2))
    (out / "latest.json").write_text(json.dumps(report, indent=2))
    md = markdown(report)
    (out / f"{stamp}.md").write_text(md + "\n")
    (out / "latest.md").write_text(md + "\n")
    print(md)
    print(f"retained: {out / f'{stamp}.json'}")
    print("RESULT=" + ("PASS" if report["summary"]["passed"] == report["summary"]["runs"] else "FAIL"))
    for server in SERVERS.values():
        server.close()
    # Clean harness homes (they contain temporary key/config state); retainer is the report.
    shutil.rmtree(HOMES, ignore_errors=True)
    shutil.rmtree(RUNS, ignore_errors=True)
    return 0 if report["summary"]["passed"] == report["summary"]["runs"] else 1


if __name__ == "__main__":
    sys.exit(main())
