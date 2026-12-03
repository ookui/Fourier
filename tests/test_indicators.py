import unittest
import pandas as pd
from engine.analysis import (
    adjust,
    reaction,
    stage,
    mansfield,
    avwap_curve,
    profile,
    trend,
)
from engine.config import defaults


def frame(closes, frequency="B"):
    idx = pd.date_range("2010-01-01", periods=len(closes), freq=frequency)
    return pd.DataFrame(
        dict(
            open=closes, high=closes, low=closes, close=closes, volume=100.0, factor=1.0
        ),
        index=idx,
    )


class Indicators(unittest.TestCase):
    def setUp(self):
        self.cfg = defaults()

    def test_adjust_and_vwap(self):
        d = frame([100.0, 50.0, 52.0])
        d["factor"] = [1.0, 2.0, 2.0]
        q = adjust(d)
        self.assertEqual(list(q.close), [50.0, 50.0, 52.0])
        self.assertEqual(list(q.volume), [200.0, 100.0, 100.0])
        self.assertAlmostEqual(avwap_curve(q)[0].iloc[-1], 50.5)
        self.assertEqual(adjust(d.iloc[:1]).close.iloc[0], 100.0)

    def test_reaction(self):
        d = frame([100.0, 101.0, 120.0])
        a = d.index[1]
        self.assertEqual(reaction(d, a, "bmo")[0], a)
        self.assertEqual(reaction(d, a, "amc")[0], d.index[2])
        self.assertEqual(reaction(d, a, "unknown")[0], d.index[2])
        self.assertIsNone(reaction(d.iloc[:2], a, "amc")[0])

    def test_stage_confirmation(self):
        values = (
            list(range(240, 150, -1))
            + [151] * 50
            + list(range(152, 260))
            + [260] * 50
            + list(range(259, 151, -1))
        )
        d = frame(values, "W-FRI")
        r = stage(d, d, self.cfg["stage"], False)
        codes = [e["label"][-1] for e in r["_history"] if e["type"] == "stage_change"]
        self.assertEqual(codes, ["4", "1", "2", "3", "4"])
        self.assertEqual(r["status"]["code"], "stage4")

    def test_rs_forward_fill(self):
        d = frame([10.0, 12.0, 15.0], "W-FRI")
        b = frame([5.0, 6.0, 10.0], "W-FRI").drop(d.index[1])
        rs, m = mansfield(d, b, 2)
        self.assertAlmostEqual(rs.iloc[1], 2.4)
        self.assertAlmostEqual(m.iloc[-1], (1.5 / 1.95 - 1) * 100)

    def test_profile(self):
        d = frame([1.0, 2.0, 3.0])
        d["volume"] = [10.0, 80.0, 10.0]
        r = profile(d, dict(self.cfg["profile"], bins=3))
        v = {x["label"]: x["price"] for x in r["levels"]}
        self.assertAlmostEqual(v["POC"], 2.0)
        self.assertAlmostEqual(v["VAL"], 1 + 2 / 3)
        self.assertAlmostEqual(v["VAH"], 1 + 4 / 3)

    def test_trend(self):
        d = frame(range(100, 500))
        m = pd.Series(2.0, index=d.index)
        r = trend(d, m, self.cfg["trend"])
        self.assertTrue(all(x["passed"] for x in r["checks"]))
        d.iloc[-1, d.columns.get_loc("close")] = 10
        r = trend(d, -m, self.cfg["trend"])
        self.assertFalse(r["checks"][0]["passed"])
        self.assertFalse(r["checks"][-1]["passed"])
        self.assertEqual(r["status"]["tone"], "negative")

    def test_chan_accepts_history_before_1980(self):
        import numpy as np
        from engine.structure import chan

        idx = pd.date_range("1970-01-02", periods=900, freq="W-FRI")
        c = 100 + 20 * np.sin(np.arange(900) / 9) + np.arange(900) * 0.05
        d = pd.DataFrame(dict(open=c, high=c + 1, low=c - 1, close=c, volume=100.0), index=idx)
        r = chan(d, "W", self.cfg["chan"])
        self.assertGreater(r["metrics"][0]["value"], 0)
        self.assertTrue(all(b["t1"] > "1980-01-01" for b in r["layers"][0]["data"]))
