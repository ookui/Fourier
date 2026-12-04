"""Export exact Python reference results. Each gzip member contains ordinary JSON."""
import argparse
import gzip
import hashlib
import json
from pathlib import Path
import subprocess
import sys

import pandas as pd

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from engine.analysis import adjust, weekly, mansfield
from engine.config import defaults
from engine.studies import run
from engine.data.calendar import incomplete_week

FIXTURES = ROOT / "tests/fixtures"


def cutoffs(raw, announcements):
    dates = raw.index
    recent = dates[dates >= dates[-1] - pd.DateOffset(years=2)]
    picked = set(recent[::20]) | {dates[-1]}
    # The CSV stores Yahoo single-precision price ratios. Ignore rounding jitter.
    changes = raw.factor.pct_change().abs() > defaults()["sync"]["factor_tolerance"]
    for dt in [*dates[changes], *(pd.Timestamp(e["announce_date"]) for e in announcements)]:
        if recent[0] <= dt <= recent[-1]:
            j = dates.searchsorted(dt)
            picked.update(dates[max(0, j - 1): j + 2])
    return sorted(picked)


def records(frame):
    # to_json rounds to 15 digits. Preserve the original float values here.
    frame = frame.copy()
    frame.insert(0, "date", frame.index.strftime("%Y-%m-%d"))
    return frame.astype(object).where(frame.notna(), None).to_dict("records")


def export(destination):
    destination.mkdir(parents=True, exist_ok=True)
    cfg = defaults()
    frames = {p.stem: pd.read_csv(p, index_col="date", parse_dates=["date"])
              for p in sorted(FIXTURES.glob("*.csv"))}
    earnings = json.loads((FIXTURES / "earnings.json").read_text())
    manifest = {"commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
                "fixtures": {}}
    for name, raw in frames.items():
        inst = name.replace("_", ":", 1)
        market = inst.split(":")[0]
        bench = frames[cfg["benchmarks"]["default"].get(market, inst).replace(":", "_")]
        announcements = earnings.get(inst, [])
        entries = []
        for dt in cutoffs(raw, announcements):
            day = str(dt.date())
            data, reference = raw.loc[:dt], bench.loc[:dt]
            d = adjust(data)
            w = weekly(d)
            aligned = adjust(reference).close.reindex(d.index, method="ffill").reindex(w.index)
            rs, mrs = mansfield(w, aligned.to_frame("close"), cfg["stage"]["rs_ma_weeks"])
            methods = run(data, reference, cfg, earnings=announcements, as_of=day,
                          partial=incomplete_week(inst, cfg, day))
            result = {"studies": methods, "adjust": records(d), "weekly": records(w),
                      "mansfield": records(pd.DataFrame({"rs": rs, "mrs": mrs}))}
            filename = f"{name}-{day}.json.gz"
            payload = json.dumps(result, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode()
            (destination / filename).write_bytes(gzip.compress(payload, compresslevel=4, mtime=0))
            entries.append({"as_of": day, "file": filename, "sha256": hashlib.sha256(payload).hexdigest()})
        manifest["fixtures"][inst] = entries
        print(name, len(entries), flush=True)
    (destination / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", type=Path, default=ROOT / "tests/goldens")
    export(parser.parse_args().out)
