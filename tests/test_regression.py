import json, unittest
import pandas as pd
from engine.config import ROOT, defaults, digest
from engine.studies import run, adjust, weekly
from engine.structure import frame, CChan, CChanConfig, KL_TYPE
from Plot.PlotMeta import CChanPlotMeta


def sample(path):
    return pd.read_csv(path, index_col="date", parse_dates=["date"])


def fingerprint(results):
    return {
        m: digest(
            {
                k: r[k]
                for k in ("status", "metrics", "checks", "events", "levels", "layers")
            }
        )
        for m, r in results.items()
    }


class Regression(unittest.TestCase):
    def test_six_assets(self):
        reference = json.loads((ROOT / "tests/snapshots.json").read_text())
        for p in sorted((ROOT / "tests/fixtures").glob("*.csv")):
            with self.subTest(p.stem):
                d = sample(p)
                bench = sample(
                    ROOT
                    / "tests/fixtures"
                    / (
                        {"US": "IDX_SPX", "HK": "IDX_HSI", "CN": "IDX_CSI300"}.get(
                            p.stem.split("_")[0], p.stem
                        )
                        + ".csv"
                    )
                )
                r = run(d, bench, defaults())
                self.assertEqual(fingerprint(r), reference[p.stem])
                cutoff = str(d.index[-100].date())
                actual = run(d, bench, defaults(), as_of=cutoff)
                expected = run(d.loc[:cutoff], bench.loc[:cutoff], defaults())
                self.assertEqual(fingerprint(actual), fingerprint(expected))
                for k, lv, bars in [
                    ("chan_d", KL_TYPE.K_DAY, adjust(d).tail(1000)),
                    ("chan_w", KL_TYPE.K_WEEK, weekly(adjust(d))),
                ]:
                    token = frame.set(bars)
                    try:
                        kl = CChan(
                            code="CHECK",
                            data_src="custom:MemoryAPI.MemoryAPI",
                            lv_list=[lv],
                            config=CChanConfig(
                                {
                                    x: defaults()["chan"][x]
                                    for x in (
                                        "bi_strict",
                                        "trigger_step",
                                        "bs_type",
                                        "print_warning",
                                    )
                                }
                            ),
                        )[0]
                    finally:
                        frame.reset(token)
                    meta = CChanPlotMeta(kl)
                    self.assertEqual(
                        [len(meta.bi_list), len(meta.seg_list), len(meta.zs_lst)],
                        [v["value"] for v in r[k]["metrics"]],
                    )
