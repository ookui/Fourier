"""Generate independent expectations from exchange_calendars and check the native implementation.

Four calendars, all exported sessions, every open/close/lunch boundary and every civil date.
Temporary TSVs are deleted after the native test returns.
"""
import argparse
from datetime import date, timedelta
import json
import os
from pathlib import Path
import subprocess
import tempfile

import exchange_calendars as xc
import numpy as np
import pandas as pd

ROOT = Path(__file__).resolve().parents[1]
IDENTIFIERS = {"XNYS": "IDX:SPX", "XHKG": "IDX:HSI", "XSHG": "IDX:CSI300", "CMES": "FUT:BTC.CME"}


def export(out):
    totals = {}
    resources = ROOT / "Resources/calendars"
    tables = {name: json.loads((resources / (name + ".json")).read_bytes()) for name in IDENTIFIERS}
    horizon = pd.Timestamp(max(int(t["sessions"][-1][0][:4]) for t in tables.values()), 12, 31)
    for name, ident in IDENTIFIERS.items():
        table = tables[name]
        if table["version"] != xc.__version__:
            raise ValueError(f"{name} was exported by {table['version']}, verify with the same release")
        rows = table["sessions"]
        floor = pd.Timestamp("1900-01-01")
        bounds = xc.get_calendar(name)
        cal = xc.get_calendar(name, start=max(floor, bounds.bound_min() or floor),
                              end=min(horizon, bounds.bound_max() or horizon))
        start, end = cal.first_session.date().isoformat(), cal.last_session.date().isoformat()
        labels = np.array(cal.sessions.strftime("%Y-%m-%d"))
        days = cal.sessions.to_numpy("datetime64[D]").astype(np.int64)
        cols = ["open", "break_start", "break_end", "close"]
        raw = cal.schedule[cols].to_numpy(dtype="datetime64[s]").astype(np.int64)
        nat = np.iinfo(np.int64).min
        if [r[0] for r in rows] != list(labels) or any(
                tuple(None if n == nat else int(n) for n in times) != tuple(row[1:])
                for times, row in zip(raw, rows)):
            raise ValueError(name + " bundled sessions differ from exchange_calendars")
        opens, closes = raw[:, 0], raw[:, 3]
        centers = raw[raw != nat]
        # Include after-close +3/+4 calendar days in the exchange zone (expiry grace boundary).
        extra = [int(pd.Timestamp(v).tz_localize(cal.tz).timestamp()) for v in
                 [pd.Timestamp(start) - pd.Timedelta(days=1), pd.Timestamp(end) + pd.Timedelta(days=3),
                  pd.Timestamp(end) + pd.Timedelta(days=4)]]
        moments = np.unique(np.concatenate([centers-1, centers, centers+1, extra]))
        idx = closes.searchsorted(moments, side="right") - 1
        local = pd.to_datetime(moments, utc=True, unit="s").tz_convert(cal.tz).tz_localize(None)
        local_days = local.to_numpy("datetime64[D]").astype(np.int64)
        sessions = days.searchsorted(local_days, side="right") - 1
        first = str(cal.first_session.date())
        last = str(cal.last_session.date())
        path = out / (name + ".tsv")
        count = 0
        with path.open("w") as f:
            for t, i, d, j in zip(moments, idx, local_days, sessions):
                latest = ("!交易日历超出覆盖范围，请更新交易日历" if d > days[-1]+3 else
                          "!交易日历不覆盖该日期" if i < 0 else labels[i])
                if d < days[0] or d > days[-1]:
                    bound, edge = ("earlier than the first", first) if d < days[0] else ("later than the last", last)
                    day = (date(1970, 1, 1) + timedelta(days=int(d))).isoformat()
                    trading = f"!Parameter `date` received as '{day} 00:00:00' although cannot be {bound} session of calendar '{name}' ('{edge} 00:00:00')."
                else:
                    trading = labels[j] if days[j] == d and opens[j] <= t < closes[j] else "-"
                f.write(f"T\t{ident}\t{t}\t{latest}\t{trading}\n")
                count += 1
            origin = pd.Period("1970-01-01", freq="W-FRI").ordinal
            civil = pd.date_range(pd.Timestamp(start) - pd.Timedelta(days=4), pd.Timestamp(end) + pd.Timedelta(days=5))
            next_sessions = cal.sessions.searchsorted(civil, side="right")
            dates = set(labels)
            for stamp, i, period in zip(civil, next_sessions, civil.to_period("W-FRI")):
                dt = stamp.date()
                day = dt.isoformat()
                unfinished = period == cal.sessions[i].to_period("W-FRI") if i < len(days) else dt.weekday() < 4
                yesterday = (dt - timedelta(days=1)).isoformat()
                f.write(f"D\t{ident}\t{day}\t{yesterday}\t{int(unfinished)}\t{int(day in dates)}\t{period.ordinal-origin}\n")
                count += 1
        totals[name] = dict(sessions=len(labels), probes=count)
    print(json.dumps(totals), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--export-only", type=Path, help="write temporary probe files for a separate Swift test run")
    options = parser.parse_args()
    if options.export_only:
        options.export_only.mkdir(parents=True, exist_ok=True)
        export(options.export_only)
    else:
        with tempfile.TemporaryDirectory(prefix="fourier-calendars-") as tmp:
            export(Path(tmp))
            env = dict(os.environ, FOURIER_CALENDAR_PROBES=tmp, CLANG_MODULE_CACHE_PATH=str(ROOT / ".build/clang-cache"))
            subprocess.run(["bash", "scripts/test-swift.sh", "--disable-sandbox", "--cache-path", ".build/spm-cache",
                            "-c", "release", "--filter", "CalendarTests"], cwd=ROOT, env=env, check=True)
