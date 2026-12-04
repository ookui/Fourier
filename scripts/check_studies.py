"""Compare every replay with strict JSON rules and independent chan.py K-line indices.

Use the pinned development Python. A single Release-mode Swift process evaluates each
case in memory. Golden files, test inputs and diagnostics stay outside the app.
"""
import argparse
import base64
import collections
import gzip
import hashlib
import json
from pathlib import Path
import subprocess

import pandas as pd
from export_goldens import FIXTURES, ROOT
from compare_engines import diffs
from engine.config import defaults, digest
from engine.data.calendar import incomplete_week
from engine.studies import run


def packed(frame):
    values = frame[["open", "high", "low", "close", "volume", "factor"]].to_numpy(dtype="<f8")
    data = {"days": frame.index.strftime("%Y-%m-%d").tolist(),
            "values": base64.b64encode(values.tobytes(order="C")).decode("ascii")}
    if "amount" in frame and frame.amount.notna().any():
        data["amount"] = frame.amount.astype(object).where(frame.amount.notna(), None).tolist()
    return data


def evaluate(proc, request):
    proc.stdin.write(json.dumps(request, allow_nan=False, separators=(",", ":")).encode() + b"\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    if not line:
        raise RuntimeError(f"Swift exited before returning {request.get('as_of')}")
    result = json.loads(line)
    if "error" in result:
        raise RuntimeError(result["error"])
    return result


def positions(result, method, daily_window):
    bars = result["weekly"] if method == "chan_w" else result["adjust"][-daily_window:]
    position = {bar["date"]: i for i, bar in enumerate(b for b in bars if b["date"] > "1980-01-01")}
    layers = {layer["id"]: layer["data"] for layer in result["studies"][method]["layers"]}
    output = dict(bi=[], seg=[], zs=[], bsp=[])
    for i, item in enumerate(layers.get("bi", [])):
        output["bi"].append([i, position.get(item["t1"]), position.get(item["t2"])])
    begins = {a: i for i, a, b in output["bi"]}
    ends = {b: i for i, a, b in output["bi"]}
    for kind in ("seg", "zs"):
        for i, item in enumerate(layers.get(kind, [])):
            a, b = position.get(item["t1"]), position.get(item["t2"])
            output[kind].append([i, a, b, begins.get(a), ends.get(b)])
    for item in layers.get("bsp", []):
        i = position.get(item["time"])
        kinds = [v.removesuffix("买").removesuffix("卖") for v in item["text"].removesuffix("?").split("/")]
        output["bsp"].append([i, ends.get(i), kinds])
    return output


def verify_snapshots(proc, frames, cfg, assets, report, errors):
    """Validate the reference fingerprints, then compare Swift at the specified numerical tolerance."""
    snapshots = json.loads((ROOT / "tests/snapshots.json").read_text())
    count = 0
    fields = ("status", "metrics", "checks", "events", "levels", "layers")
    for inst in assets:
        key = inst.replace(":", "_")
        benchmark = cfg["benchmarks"]["default"].get(inst.split(":")[0], inst)
        raw, bench = frames[inst], frames[benchmark]
        expected = run(raw, bench, cfg)
        actual = evaluate(proc, dict(raw=packed(raw), benchmark=packed(bench), cfg=cfg))["studies"]
        for method, fingerprint in snapshots[key].items():
            projected = {k: expected[method][k] for k in fields}
            if digest(projected) != fingerprint:
                raise ValueError(f"Python regression fingerprint changed: {inst}, {method}")
            result = {k: actual[method][k] for k in fields}
            for path, old, new in diffs(projected, result):
                errors[method] += 1
                report.write(json.dumps(dict(asset=inst, date="snapshot", method=method, path=path,
                                             python=old, swift=new), ensure_ascii=False) + "\n")
            count += 1
    return count


def check(args):
    directory = ROOT / "tests/goldens"
    manifest = json.loads((directory / "manifest.json").read_text())
    indices = json.loads(gzip.decompress((directory / "chan_positions.json.gz").read_bytes()))
    if indices["commit"] != manifest["commit"]:
        raise ValueError("Study references and chan indices come from different revisions")
    cfg = defaults()
    earnings = json.loads((FIXTURES / "earnings.json").read_text())
    frames = {p.stem.replace("_", ":", 1): pd.read_csv(p, index_col="date", parse_dates=["date"])
              for p in FIXTURES.glob("*.csv")}
    count = snapshot_count = 0
    errors = collections.Counter()
    args.report.parent.mkdir(parents=True, exist_ok=True)
    with args.report.open("w") as report, subprocess.Popen([args.binary, "--studies-golden"],
                                                            stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        try:
            for inst, entries in manifest["fixtures"].items():
                if args.asset and args.asset != inst:
                    continue
                bench = cfg["benchmarks"]["default"].get(inst.split(":")[0], inst)
                for entry in entries:
                    day, name = entry["as_of"], entry["file"]
                    if args.day and args.day != day:
                        continue
                    payload = gzip.decompress((directory / name).read_bytes())
                    if hashlib.sha256(payload).hexdigest() != entry["sha256"]:
                        raise ValueError("Golden bytes differ from manifest " + name)
                    expected = json.loads(payload)
                    req = dict(raw=packed(frames[inst]), benchmark=packed(frames[bench]), cfg=cfg,
                               earnings=earnings.get(inst, []), as_of=day, partial=incomplete_week(inst, cfg, day))
                    actual = evaluate(proc, req)
                    expected["chan_positions"] = indices["positions"][name]
                    actual["chan_positions"] = {m: positions(actual, m, cfg["chan"]["daily_window"])
                                                for m in ["chan_d", "chan_w"]}
                    for path, old, new in diffs(expected, actual):
                        parts = path.split(".")
                        method = parts[2] if len(parts) > 2 and parts[1] in ("studies", "chan_positions") else parts[1]
                        errors[method] += 1
                        report.write(json.dumps(dict(asset=inst, date=day, method=method, path=path,
                                                     python=old, swift=new), ensure_ascii=False) + "\n")
                    count += 1
                    if args.limit and count >= args.limit:
                        break
                if args.limit and count >= args.limit:
                    break
            if not args.limit and not args.day:
                assets = [args.asset] if args.asset else frames.keys()
                snapshot_count = verify_snapshots(proc, frames, cfg, assets, report, errors)
        finally:
            proc.stdin.close()
    if count == 0:
        raise ValueError("No matching golden")
    print(json.dumps(dict(replays=count, reference_fingerprints=snapshot_count, differences=sum(errors.values()), by_method=errors, report=str(args.report)),
                     ensure_ascii=False))
    return bool(errors)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", type=Path, default=ROOT / "dist/Fourier.app/Contents/MacOS/Fourier")
    parser.add_argument("--report", type=Path, default=ROOT / ".build/studies-differences.jsonl")
    parser.add_argument("--asset")
    parser.add_argument("--day")
    parser.add_argument("--limit", type=int)
    raise SystemExit(check(parser.parse_args()))
