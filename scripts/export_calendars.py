"""Export exchange_calendars sessions, capped at the upstream published horizon."""
import argparse
from datetime import date
import json
from pathlib import Path
import exchange_calendars as xc
import pandas as pd


def export(out, year):
    out.mkdir(exist_ok=True, parents=True)
    for name in ("XNYS", "XHKG", "XSHG", "CMES"):
        base = xc.get_calendar(name)
        start = max(pd.Timestamp("1900-01-01"), base.bound_min() or pd.Timestamp("1900-01-01"))
        target = pd.Timestamp(year + 3, 12, 31)
        end = min(target, base.bound_max() or target)
        cal = xc.get_calendar(name, start=start, end=end)
        columns = ["open", "break_start", "break_end", "close"]
        rows = [[day.date().isoformat(), *(None if pd.isna(t) else int(t.timestamp()) for t in times)]
                for day, times in zip(cal.sessions, cal.schedule[columns].itertuples(index=False, name=None))]
        data = dict(exchange=name, timezone=str(cal.tz), version=xc.__version__,
                    columns=["session", *columns], sessions=rows)
        path = out / (name + ".json")
        path.write_text(json.dumps(data, separators=(",", ":")) + "\n")
        print(name, len(rows), rows[0][0], rows[-1][0])


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--year", type=int, default=date.today().year)
    parser.add_argument("--out", type=Path, default=Path(__file__).resolve().parents[1] / "Resources/calendars")
    args = parser.parse_args()
    export(args.out, args.year)
