"""Time both pure engines on the same last 2,514 real NVDA and benchmark sessions.

Read the live database using SQLite's backup API. Measurements exclude launch, transport,
deserialization and disk operations. Repeat both engines after one unmeasured warm-up.
"""
import argparse
from contextlib import closing
import json
from pathlib import Path
import sqlite3
from statistics import median
import subprocess
from time import perf_counter

import pandas as pd
from check_studies import ROOT, defaults, evaluate, packed
from engine.data.calendar import incomplete_week
from engine.studies import run


def measure(args):
    uri = args.database.expanduser().resolve().as_uri() + "?mode=ro"
    with closing(sqlite3.connect(uri, uri=True)) as db, closing(sqlite3.connect(":memory:")) as snapshot:
        db.backup(snapshot)
        bench, listed = snapshot.execute("SELECT bench_id,list_date FROM instruments WHERE id=?",
                                        (args.asset,)).fetchone()

        def history(instrument, end=None):
            q = """SELECT b.date,b.open,b.high,b.low,b.close,b.volume,a.factor
                   FROM bars_daily b JOIN instruments i ON i.id=b.instrument_id AND i.gen=b.gen
                   JOIN adj_factors a ON a.instrument_id=b.instrument_id AND a.gen=b.gen AND a.date=b.date
                   WHERE i.id=? AND b.date<=? ORDER BY b.date DESC LIMIT ?"""
            d = pd.read_sql_query(q, snapshot, params=(instrument, end or "9999-12-31", args.bars),
                                  index_col="date", parse_dates=["date"]).sort_index()
            if len(d) != args.bars:
                raise ValueError(f"{instrument} contains {len(d)} bars; benchmark requires {args.bars}")
            return d

        raw = history(args.asset)
        day = raw.index[-1].strftime("%Y-%m-%d")
        reference = history(bench, day)
        events = pd.read_sql_query(
            "SELECT * FROM earnings_events WHERE hidden=0 AND instrument_id=? AND announce_date<=?",
            snapshot, params=(args.asset, day)).to_dict("records")
    cfg = defaults()
    partial = incomplete_week(args.asset, cfg, day)
    req = dict(raw=packed(raw), benchmark=packed(reference), cfg=cfg, earnings=events,
               list_date=listed, partial=partial, timing_only=True)
    with subprocess.Popen([args.binary, "--studies-golden"], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        timings = {"python": [], "swift": []}
        try:
            for i in range(args.repeat + 1):
                start = perf_counter()
                result = run(raw, reference, cfg, earnings=events, list_date=listed, partial=partial)
                py = perf_counter() - start
                swift = evaluate(proc, req)
                if len(result) != 8 or swift["methods"] != 8:
                    raise ValueError("Expected eight methods")
                if i > 0:
                    timings["python"].append(py)
                    timings["swift"].append(swift["seconds"])
        finally:
            proc.stdin.close()
    return dict(asset=args.asset, benchmark=bench, sessions=len(raw), first=str(raw.index[0].date()), last=day,
                median_seconds={k: median(v) for k, v in timings.items()}, timings_seconds=timings)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("database", type=Path)
    parser.add_argument("--asset", default="US:NVDA")
    parser.add_argument("--bars", type=int, default=2514)
    parser.add_argument("--repeat", type=int, default=7)
    parser.add_argument("--binary", type=Path, default=ROOT / "dist/Fourier.app/Contents/MacOS/Fourier")
    print(json.dumps(measure(parser.parse_args()), indent=2))
