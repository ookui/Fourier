"""Measure cold process-to-home latency using two independent restores of a personal workspace.

The timed interval starts before spawning the executable and ends when its complete home reply
arrives. It includes engine startup, SQLite integrity checks, calendar load and JSON transport;
it excludes copying the input workspace, launching the UI, drawing the window and synchronizing.
"""
import argparse
from contextlib import closing
import json
import os
from pathlib import Path
import select
import sqlite3
from statistics import median
import subprocess
import tempfile
from time import perf_counter

from compare_engines import ROOT, snapshot


def restore(source, folder):
    db, config = source
    data = folder / "data"
    data.mkdir(exist_ok=True, parents=True)
    (folder / "tamon.toml").write_text(config)
    with closing(sqlite3.connect(db)) as src, closing(sqlite3.connect(data / "fourier.sqlite3")) as dst:
        src.backup(dst)


def startup(command, env):
    def home(token, started):
        msg = json.dumps(dict(token=token, op="home", args={})).encode() + b"\n"
        proc.stdin.write(msg)
        proc.stdin.flush()
        if not select.select([proc.stdout], [], [], 60)[0]:
            raise TimeoutError("home did not return within 60 seconds")
        data = proc.stdout.readline()
        latency = perf_counter() - started
        row = json.loads(data)
        if row.get("token") != token or "data" not in row:
            raise RuntimeError("home failed: " + str(row.get("error")))
        return latency, row["data"], len(data)

    started = perf_counter()
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env) as proc:
        try:
            cold, first, reply_bytes = home("cold", started)
            warm, second, _ = home("warm", perf_counter())
            ids = [r["id"] for r in first["rows"]]
            if first != second:
                raise RuntimeError("Consecutive home responses differed")
            return cold, warm, ids, reply_bytes
        finally:
            proc.stdin.close()


def benchmark(args):
    old = args.legacy.resolve() / "Contents/Resources"
    swift = args.app.resolve() / "Contents/MacOS/Fourier"
    times = {mode: {"cold": [], "warm": [], "reply_bytes": []} for mode in ["python", "swift"]}
    ids = None
    with tempfile.TemporaryDirectory(prefix="fourier-home-time-") as directory:
        tmp = Path(directory)
        source = snapshot(args.workspace.expanduser(), tmp)
        for i in range(args.repeat):
            for mode in (["python", "swift"] if i % 2 == 0 else ["swift", "python"]):
                work = tmp / mode
                restore(source, work)
                command = ([old / "python/bin/python3.12", "-B", old / "engine/server.py", work, "live"]
                           if mode == "python" else [swift, "--engine-server", work])
                cold, warm, returned, size = startup(command, dict(os.environ, FOURIER_ENGINE=mode,
                    PYTHONDONTWRITEBYTECODE="1", PYTHONNOUSERSITE="1", PYTHONUNBUFFERED="1"))
                if ids is not None and ids != returned:
                    raise RuntimeError("The two engines did not return the same asset list")
                ids = returned
                times[mode]["cold"].append(cold)
                times[mode]["warm"].append(warm)
                times[mode]["reply_bytes"].append(size)
    return dict(assets=len(ids), repeat=args.repeat, measurements=times,
                median_seconds={k: {label: median(v[label]) for label in ("cold", "warm")} for k, v in times.items()})


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("workspace", type=Path)
    parser.add_argument("--app", type=Path, default=ROOT / "dist/Fourier.app")
    parser.add_argument("--legacy", type=Path, required=True)
    parser.add_argument("--repeat", type=int, default=5)
    print(json.dumps(benchmark(parser.parse_args()), indent=2))
