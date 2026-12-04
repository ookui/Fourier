"""Compare two engines on independent restores of the same SQLite snapshot."""
import argparse
import contextlib
import gzip
import hashlib
import json
import math
import os
import re
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
from time import perf_counter

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from engine.config import ROOT, defaults, merge
from engine.config_form import section_text
import tomllib


def diffs(a, b, path="$"):
    # Cache keys deliberately change namespace and serialization of the parameter digest.
    # Compare every observable input in the key and require both digest encodings to be present.
    if path.endswith(".data_version") and isinstance(a, str) and isinstance(b, str):
        left, right = a.split("|"), b.split("|")
        if (len(left) == len(right) == 13 and left[8] == "studies-v5" and right[8] == "studies-swift-1"
                and left[:8] == right[:8] and left[9:12] == right[9:12]
                and all(re.fullmatch("[0-9a-f]{20}", s[-1]) for s in (left, right))):
            return
    if type(a) in (int, float) and type(b) in (int, float):
        if not math.isclose(a, b, rel_tol=1e-9, abs_tol=1e-9):
            yield path, a, b
    elif type(a) is not type(b):
        yield path, a, b
    elif isinstance(a, dict):
        for key in sorted(a.keys() | b.keys()):
            if key not in a or key not in b:
                yield path + "." + key, a.get(key, "<missing>"), b.get(key, "<missing>")
            else:
                yield from diffs(a[key], b[key], path + "." + key)
    elif isinstance(a, list):
        if len(a) != len(b):
            yield path + ".length", len(a), len(b)
        for i, (left, right) in enumerate(zip(a, b)):
            yield from diffs(left, right, f"{path}[{i}]")
    elif a != b:
        yield path, a, b


def snapshot(source, temp):
    raw = (source / "tamon.toml").read_text()
    cfg = merge(defaults(), tomllib.loads(raw))
    paths = cfg["paths"]
    original = source / Path(paths["data_dir"]).expanduser() / paths["database"]
    db = temp / "snapshot.sqlite3"
    with contextlib.closing(sqlite3.connect(original.resolve().as_uri() + "?mode=ro", uri=True)) as src:
        with contextlib.closing(sqlite3.connect(db)) as dst:
            src.backup(dst)
    # Even an absolute data_dir or database in a personal configuration must point at the copy.
    text = section_text(raw, "paths", {"data_dir": '"data"', "database": '"fourier.sqlite3"'})
    return db, text


def protected_tables(path):
    """Fingerprint financial and user-authored data. Cache rebuilds may touch only derived data."""
    tables = ("instruments", "bars_daily", "adj_factors", "bars_daily_archive", "factors_archive",
              "live_bars", "notes", "custom_anchors", "earnings_events", "sync_state", "source_changes")
    hashes = {}
    with contextlib.closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        for table in tables:
            if not db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", (table,)).fetchone():
                continue
            h = hashlib.sha256()
            for row in db.execute(f"SELECT * FROM {table} ORDER BY rowid"):
                h.update(json.dumps(row, separators=(",", ":"), ensure_ascii=False).encode() + b"\n")
            hashes[table] = h.hexdigest()
    return hashes


def requests(rows):
    yield "config_form", {}
    yield "settings", {}
    for row in rows:
        i = row["id"]
        yield "overview", {"id": i}
        for timeframe in ("D", "W"):
            for adj in ("raw", "qfq"):
                yield "chart", {"id": i, "tf": timeframe, "adj": adj}
        for method in ("summary", "stage", "trend_template", "avwap", "volume_profile", "chan_d", "chan_w", "levels", "environment"):
            yield "detail", {"id": i, "method": method}
        if end := row.get("last_bar_date"):
            yield "detail", {"id": i, "method": "summary", "tf": "W", "as_of": end,
                             "overlays": ["avwap", "chan_w", "avwap"]}
            yield "detail", {"id": i, "method": "trend_template", "as_of": end,
                             "params": {"trend": {"fast": 30}}, "adj": "raw"}


def run(app, source, temp, reference, output, python):
    work = temp / "workspace"
    folder = work / "data"
    folder.mkdir(exist_ok=True, parents=True)
    db, config = source
    (work / "tamon.toml").write_text(config)
    target = folder / "fourier.sqlite3"
    with contextlib.closing(sqlite3.connect(db)) as src, contextlib.closing(sqlite3.connect(target)) as dst:
        src.backup(dst)
    mode = "python" if reference else "swift"
    command = ([python, "-B", ROOT / "engine/server.py", work, "live"] if reference else
               [app / "Contents/MacOS/Fourier", "--engine-server", work])
    before = protected_tables(target)
    count = failures = 0
    timings = {}
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
                          env=dict(os.environ, FOURIER_ENGINE=mode)) as proc:
        def call(op, args):
            nonlocal count, failures
            count += 1
            proc.stdin.write(json.dumps(dict(op=op, args=args, token=str(count))) + "\n")
            proc.stdin.flush()
            start = perf_counter()
            line = proc.stdout.readline()
            if not line:
                raise RuntimeError(f"{mode} exited during {op} {args}")
            result = json.loads(line)
            timings.setdefault(op, []).append(perf_counter() - start)
            if result["token"] != str(count) or "error" in result:
                raise RuntimeError(f"{mode} {op} {args}: {result.get('error', 'invalid token')}")
            value = result["data"]
            file = temp / f"{count}.json.gz"
            if reference:
                with gzip.open(file, "wt", compresslevel=1) as f:
                    json.dump(value, f, ensure_ascii=False, separators=(",", ":"))
            else:
                with gzip.open(file, "rt") as f:
                    expected = json.load(f)
                for path, old, new in diffs(expected, value):
                    failures += 1
                    output.write(json.dumps(dict(op=op, args=args, path=path, python=old, swift=new), ensure_ascii=False) + "\n")
            return value
        try:
            rows = call("home", {})["rows"]
            for op, args in requests(rows):
                call(op, args)
        finally:
            proc.stdin.close()
    # A brand-new user workspace can legitimately seed its first three benchmarks and case instruments.
    # Run this audit on initialized snapshots, where a read operation may only rewrite derived state.
    with contextlib.closing(sqlite3.connect(db.as_uri() + "?mode=ro", uri=True)) as initial:
        initialized = initial.execute("SELECT value FROM meta WHERE key='cases_adopted'").fetchone()
    if initialized:
        after = protected_tables(target)
        changed = [table for table in before if before[table] != after.get(table)]
        if changed:
            raise RuntimeError(f"{mode} read sequence changed {changed}")
    print(mode, "operations", count, "differences", failures,
          "seconds", {k: round(sum(v), 3) for k,v in timings.items()}, flush=True)
    return failures


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("workspace", type=Path)
    parser.add_argument("--python", type=Path, default=sys.executable, help="Interpreter with requirements.lock installed")
    parser.add_argument("--app", type=Path, default=ROOT / "dist/Fourier.app")
    parser.add_argument("--report", type=Path, required=True)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="fourier-compare-") as directory, args.report.open("w") as report:
        tmp = Path(directory)
        snap = snapshot(args.workspace, tmp)
        run(args.app.resolve(), snap, tmp, True, report, args.python)
        sys.exit(bool(run(args.app.resolve(), snap, tmp, False, report, args.python)))
