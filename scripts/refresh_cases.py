"""Build the shipped offline case history through each exchange's completed session."""

from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import pandas as pd
from engine.data.adapters.client import fetch
from engine.data.calendar import latest
from engine.store import Store

SOURCES = {
    "US:NVDA": "yfinance",
    "CN:600519.SH": "yfinance",
    "HK:0700": "yfinance",
    "IDX:SPX": "yfinance",
    "IDX:HSI": "yfinance",
    "IDX:CSI300": "akshare",
}


def main():
    destination = ROOT / "engine/data/cases"
    audit = Store(ROOT / ".build/case-downloads")
    for i in SOURCES:
        if not audit.one("SELECT id FROM instruments WHERE id=?", (i,)):
            audit.add(i)
    with tempfile.TemporaryDirectory(dir=destination) as staging:
        stage = Path(staging)

        def download(i):
            end = latest(i, audit.cfg)
            src = SOURCES[i]
            data = fetch(audit, src, i, "history", audit.cfg["cases"]["start"], end)
            rows = data["rows"]
            if rows[-1]["date"] != end:
                raise ValueError(
                    f"{i}: provider ended on {rows[-1]['date']}, expected {end}"
                )
            pd.DataFrame(rows).to_csv(
                stage / (i.replace(":", "_") + ".csv"), index=False
            )
            print(i, len(rows), end, flush=True)
            return i, dict(source=src, end=end, profile=data["profile"])

        with ThreadPoolExecutor(3) as pool:
            manifest = dict(pool.map(download, SOURCES))
        (stage / "manifest.json").write_text(
            json.dumps(manifest, ensure_ascii=False, indent=2)
        )
        for file in stage.iterdir():
            file.replace(destination / file.name)


if __name__ == "__main__":
    main()
