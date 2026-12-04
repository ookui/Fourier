"""Capture raw K-line and pen indices from the pinned chan.py objects at every replay date.

Prices, dates, directions, markers and confirmation states are already in studies goldens.
This companion records indices independently of the plotted dates.
"""
import argparse
import gzip
import json
from pathlib import Path

import pandas as pd
from export_goldens import FIXTURES, ROOT
from engine.analysis import adjust, weekly
from engine.config import defaults
from engine.structure import CChan, CChanConfig, CHAN_FLOOR, CHAN_KEYS, KL_TYPE, frame


def positions(bars, tf, params):
    if tf == "D":
        bars = bars.tail(params["daily_window"])
    bars = bars.loc[bars.index > CHAN_FLOOR]
    result = dict(bi=[], seg=[], zs=[], bsp=[])
    if bars.empty:
        return result
    token = frame.set(bars)
    try:
        cfg = CChanConfig({k: params[k] for k in CHAN_KEYS})
        kl = CChan(code="MEMORY", data_src="custom:MemoryAPI.MemoryAPI",
                   lv_list=[KL_TYPE.K_DAY if tf == "D" else KL_TYPE.K_WEEK], config=cfg)[0]
    finally:
        frame.reset(token)
    for bi in kl.bi_list:
        result["bi"].append([bi.idx, bi.get_begin_klu().idx, bi.get_end_klu().idx])
    for seg in kl.seg_list:
        result["seg"].append([seg.idx, seg.get_begin_klu().idx, seg.get_end_klu().idx,
                              seg.start_bi.idx, seg.end_bi.idx])
    for index, z in enumerate(kl.zs_list):
        result["zs"].append([index, z.begin.idx, z.end.idx, z.begin_bi.idx, z.end_bi.idx])
    for signal in sorted(kl.bs_point_lst.bsp_iter(), key=lambda p: p.klu.idx):
        result["bsp"].append([signal.klu.idx, signal.bi.idx, [v.value for v in signal.type]])
    return result


def export(directory):
    manifest = json.loads((directory / "manifest.json").read_text())
    output = dict(commit=manifest["commit"], positions={})
    params = defaults()["chan"]
    for instrument, entries in manifest["fixtures"].items():
        path = FIXTURES / (instrument.replace(":", "_") + ".csv")
        raw = pd.read_csv(path, index_col="date", parse_dates=["date"])
        for entry in entries:
            day = entry["as_of"]
            d = adjust(raw.loc[:day])
            w = weekly(d)
            output["positions"][entry["file"]] = {"chan_d": positions(d, "D", params),
                                                   "chan_w": positions(w, "W", params)}
        print(instrument, len(entries), flush=True)
    payload = json.dumps(output, ensure_ascii=False, separators=(",", ":")).encode()
    (directory / "chan_positions.json.gz").write_bytes(gzip.compress(payload, mtime=0))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default=ROOT / "tests/goldens", type=Path)
    export(parser.parse_args().out)
