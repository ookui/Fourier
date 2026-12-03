from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from engine.data.symbols import symbols
from engine.data.adapters.providers import yahoo_chart, normalized, ak_history
import pandas as pd

ids = ["US:NVDA", "HK:0700", "CN:600519.SH", "IDX:SPX", "IDX:HSI", "IDX:CSI300"]


def run(i):
    start, end = "2022-01-01", "2025-12-31"
    d, _ = (
        ak_history(symbols(i), start, end, {})
        if i == "IDX:CSI300"
        else yahoo_chart(symbols(i), start, end, 25)
    )
    f = pd.DataFrame(normalized(d, start, end))
    f.to_csv(ROOT / "tests" / "fixtures" / (i.replace(":", "_") + ".csv"), index=False)
    print(i, len(f), flush=True)


if __name__ == "__main__":
    with ThreadPoolExecutor(3) as pool:
        list(pool.map(run, ids))
