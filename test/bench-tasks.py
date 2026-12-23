#!/usr/bin/env python3
"""Real-endpoint time-to-completion for the common terat task sequence.

The sibling bench-agents.sh measures one prompt and can isolate wrapper cost
with a fake endpoint. This one runs the tasks a person actually repeats, in the
same directory and thread where the task says to follow up, and checks the
result instead of only timing it:

  Write only X; make fruit.txt with 10 sentences; edit one; remove one; delete
  it; write a random sentence of at most 100 words; the same at most 200.

It uses the endpoint configured for terat (~/.config/terat/settings or
TERAT_URL/TERAT_KEY/TERAT_MODEL) and prints no key. Unix `time` is not used:
model time dominates and the script reports it along with fast-acp's own turn
and token counts when FAST_ACP_STATS_FILE is available.

Usage:
    test/bench-tasks.py                  # one complete sequence
    RUNS=3 test/bench-tasks.py           # repeat the sequence
    TERAT_BENCH_LONG=500,1000,10000 test/bench-tasks.py
    PATH=/path/to/fast-acp/target/release:$PATH test/bench-tasks.py

Exit status is nonzero if any task fails its check.
"""
import os
import pathlib
import re
import shutil
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
TERAT = ROOT / "terat"
RUNS = int(os.environ.get("RUNS", "1"))
LONG = [int(x) for x in os.environ.get("TERAT_BENCH_LONG", "").split(",") if x.strip()]
BASE = pathlib.Path(os.environ.get("TERAT_BENCH_DIR", "/tmp/terat-bench-tasks"))
ENV = os.environ.copy()
ENV.update({
    "TERAT_TRACE": "off",
    "TERAT_ENV_FILE": "0",
    "NO_COLOR": "1",
})
if ENV.get("TERAT_BENCH_PATH"):
    ENV["PATH"] = ENV["TERAT_BENCH_PATH"] + ":" + ENV.get("PATH", "")

ok = True


def run_task(directory, thread, prompt, timeout=420):
    env = ENV.copy()
    env["TERAT_THREAD"] = str(thread)
    env["FAST_ACP_STATS_FILE"] = str(directory / "stats")
    started = time.perf_counter_ns()
    try:
        proc = subprocess.run(
            ["/bin/sh", str(TERAT), "fast-acp", prompt],
            cwd=str(directory),
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
        )
        rc = proc.returncode
        out = proc.stdout.decode(errors="replace")
        err = proc.stderr.decode(errors="replace")
    except subprocess.TimeoutExpired as exc:
        rc = "timeout"
        out = (exc.stdout or b"").decode(errors="replace")
        err = (exc.stderr or b"").decode(errors="replace")
    ms = (time.perf_counter_ns() - started) / 1e6
    stats_file = directory / "stats"
    stats = ""
    if stats_file.exists() and stats_file.read_text().strip():
        stats = stats_file.read_text().strip().splitlines()[-1]
    return rc, out, err, ms, stats


def sentences(path):
    path = pathlib.Path(path)
    if not path.exists():
        return 0
    return len(re.findall(r"[.!?](?:\s|$)", path.read_text(errors="replace").strip()))


def report(name, directory, rc, out, err, ms, stats, checks):
    global ok
    passed = rc == 0 and all(checks.values())
    if not passed:
        ok = False
    result = "OK" if passed else "FAIL"
    print(
        f"{name}: {result} rc={rc} ms={ms:.1f} checks={checks} stats=[{stats}] "
        f"out={out.strip()[:100]!r} err={err.strip()[:120]!r}",
        flush=True,
    )


def run_sequence(run):
    # 1: a plain answer in a fresh directory and thread.
    directory = BASE / f"t1-{run}"
    directory.mkdir(parents=True)
    thread = directory / "thread"
    rc, out, err, ms, stats = run_task(directory, thread, "Write only X")
    report("1. Write only X", directory, rc, out, err, ms, stats, {"answer_X": out.strip().lower() == "x"})

    # 2-5: one directory and thread, with follow-ups.
    directory = BASE / f"t25-{run}"
    directory.mkdir(parents=True)
    thread = directory / "thread"
    fruit = directory / "fruit.txt"
    rc, out, err, ms, stats = run_task(directory, thread, "Make fruit.txt with 10 sentences.")
    count = sentences(fruit)
    report("2. Make fruit.txt", directory, rc, out, err, ms, stats, {"exists": fruit.exists(), "about10": 9 <= count <= 11})
    first = fruit.read_text(errors="replace") if fruit.exists() else ""

    rc, out, err, ms, stats = run_task(directory, thread, "Edit 1 sentence in fruit.txt.")
    second = fruit.read_text(errors="replace") if fruit.exists() else ""
    count2 = sentences(fruit)
    report("3. Edit 1 sentence", directory, rc, out, err, ms, stats, {"changed": first != second, "about10": 9 <= count2 <= 11})

    rc, out, err, ms, stats = run_task(directory, thread, "Remove 1 sentence from fruit.txt.")
    count3 = sentences(fruit)
    report("4. Remove 1 sentence", directory, rc, out, err, ms, stats, {"removed_one": bool(count2) and count3 == count2 - 1})

    rc, out, err, ms, stats = run_task(directory, thread, "Delete fruit.txt.")
    report("5. Delete fruit.txt", directory, rc, out, err, ms, stats, {"gone": not fruit.exists()})

    # 6-7: bounded random sentences.
    directory = BASE / f"t67-{run}"
    directory.mkdir(parents=True)
    thread = directory / "thread"
    for limit in (100, 200):
        target = directory / f"short{limit}.txt"
        rc, out, err, ms, stats = run_task(
            directory, thread, f"Write one random sentence of at most {limit} words to short{limit}.txt."
        )
        text = target.read_text(errors="replace") if target.exists() else ""
        words = len(text.split())
        report(
            f"6/7. Random max{limit}",
            directory, rc, out, err, ms, stats,
            {"exists": bool(text.strip()), f"le{limit}": 0 < words <= limit},
        )

    # Optional extrapolation; the same at-most wording as tasks 6 and 7.
    for limit in LONG:
        target = directory / f"long{limit}.txt"
        rc, out, err, ms, stats = run_task(
            directory, thread, f"Write one random sentence of at most {limit} words to long{limit}.txt."
        )
        text = target.read_text(errors="replace") if target.exists() else ""
        words = len(text.split())
        report(
            f"long max{limit}",
            directory, rc, out, err, ms, stats,
            {"exists": bool(text.strip()), f"le{limit}": 0 < words <= limit},
        )


def main():
    shutil.rmtree(BASE, ignore_errors=True)
    BASE.mkdir(parents=True)
    for run in range(1, RUNS + 1):
        run_sequence(run)
    print("RESULT=" + ("PASS" if ok else "FAIL"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
