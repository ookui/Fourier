import unittest
import pandas as pd
from engine.config import ROOT, defaults
from engine.playbook import playbook
from engine.studies import run


def result(method, **kw):
    r = dict(method=method, status=dict(code="", label="", tone="neutral"), headline="",
             metrics=[], checks=[], events=[], levels=[])
    r.update(kw)
    return r


def metric(key, value):
    return dict(key=key, label=key, value=value, unit="")


def lvl(label, price, close, source):
    return dict(label=label, price=price, distance=(price / close - 1) * 100,
                kind="support" if price < close else "resistance", source=source)


def strong(close=100.0):
    """A confirmed stage-2 leader sitting just above support."""
    return dict(
        stage=result("stage", stage_now=dict(active=2, candidate=2),
                     status=dict(code="stage2", label="第 2 阶段 · 上涨", tone="positive"),
                     metrics=[metric("mrs", 3.0)], levels=[dict(label="MA30 周", price=88.0)],
                     events=[dict(date="2026-12-01", type="breakout", label="放量突破", tone="positive")]),
        trend_template=result("trend_template", metrics=[metric("score", 8), metric("ma_fast", 95.0)],
                              checks=[dict(key=str(i), passed=True) for i in range(1, 9)]),
        avwap=result("avwap", metrics=[metric("earn", 94.0), metric("earn_pct", 6.38)]),
        chan_d=result("chan_d", latest_point=dict(time="2026-11-28", text="2买", buy=True, dashed=False)),
        chan_w=result("chan_w", latest_point=None),
        levels=result("levels", levels=[
            lvl("SMA50", 95.0, close, "trend_template"),
            lvl("中枢下沿", 90.0, close, "chan_d"),
            lvl("52 周高点", 108.0, close, "trend_template / avwap"),
        ]),
    )


def env(active=2, candidate=2):
    return dict(stage_now=dict(active=active, candidate=candidate),
                status=dict(label=f"第 {active} 阶段", tone="neutral"))


class Playbook(unittest.TestCase):
    def setUp(self):
        self.p = defaults()["playbook"]

    def scenarios(self, by, close=100.0, e=None):
        out = playbook(by, close, env() if e is None else e, self.p)
        return {s["key"]: s for s in out["scenarios"]}

    def test_three_scenarios_in_order(self):
        out = playbook(strong(), 100.0, env(), self.p)
        self.assertEqual([s["key"] for s in out["scenarios"]], ["entry", "add", "reduce"])
        self.assertEqual([s["title"] for s in out["scenarios"]], ["建仓", "加仓", "减仓 / 风控"])

    def test_strong_setup(self):
        s = self.scenarios(strong())
        self.assertEqual(s["entry"]["verdict"]["tone"], "positive")
        self.assertTrue(all(c["passed"] for c in s["entry"]["checks"]))
        self.assertEqual(s["add"]["verdict"]["tone"], "positive")
        self.assertEqual(s["reduce"]["verdict"]["label"], "无警示")
        entry = {l["role"]: l for l in s["entry"]["levels"]}
        self.assertEqual(entry["breakout"]["price"], 108.0)
        self.assertEqual(entry["support"]["price"], 95.0)
        self.assertEqual(entry["support2"]["price"], 90.0)
        add = {l["role"]: l for l in s["add"]["levels"]}
        # The nearer of earnings AVWAP (94) and SMA50 (95) below the close.
        self.assertEqual(add["pullback"]["price"], 95.0)
        reduce = {l["role"]: l for l in s["reduce"]["levels"]}
        self.assertEqual(reduce["line1"]["price"], 95.0)
        self.assertEqual(reduce["line2"]["price"], 88.0)
        self.assertAlmostEqual(reduce["line2"]["distance"], -12.0)

    def test_every_item_points_to_a_method(self):
        s = self.scenarios(strong())
        for sc in s.values():
            for c in sc["checks"]:
                self.assertIn(c["method"], ("stage", "trend_template", "avwap", "chan_d", "chan_w", "levels", "environment"))
            for l in sc["levels"]:
                self.assertTrue(l["method"])

    def test_support_too_far_fails_risk(self):
        by = strong(120.0)
        by["levels"]["levels"] = [lvl("SMA50", 95.0, 120.0, "trend_template")]
        s = self.scenarios(by, 120.0)
        risk = next(c for c in s["entry"]["checks"] if c["key"] == "risk")
        self.assertFalse(risk["passed"])
        self.assertNotEqual(s["entry"]["verdict"]["tone"], "positive")

    def test_extended_from_sma50(self):
        by = strong(130.0)
        by["levels"]["levels"] = [lvl("SMA50", 125.0, 130.0, "trend_template")]
        by["trend_template"]["metrics"] = [metric("score", 8), metric("ma_fast", 100.0)]
        s = self.scenarios(by, 130.0)
        ext = next(c for c in s["add"]["checks"] if c["key"] == "extended")
        self.assertFalse(ext["passed"])

    def test_breakdown_warnings(self):
        by = strong()
        by["stage"]["stage_now"] = dict(active=2, candidate=3)
        by["stage"]["metrics"] = [metric("mrs", -1.0)]
        by["trend_template"]["checks"][4]["passed"] = False
        by["trend_template"]["metrics"] = [metric("score", 5), metric("ma_fast", 102.0)]
        by["avwap"]["metrics"] = [metric("earn", 103.0), metric("earn_pct", -2.9)]
        by["chan_d"]["latest_point"] = dict(time="2026-11-28", text="1卖", buy=False, dashed=False)
        s = self.scenarios(by, e=env(4, 4))
        hits = {c["key"] for c in s["reduce"]["checks"] if c["hit"]}
        self.assertEqual(hits, {"stage", "sma50", "avwap", "template", "rs", "chan", "env"})
        self.assertEqual(s["reduce"]["verdict"]["tone"], "negative")
        self.assertEqual(s["entry"]["verdict"]["tone"], "caution")

    def test_template_six_is_not_a_warning(self):
        by = strong()
        by["trend_template"]["metrics"] = [metric("score", 6), metric("ma_fast", 95.0)]
        s = self.scenarios(by)
        weak = next(c for c in s["reduce"]["checks"] if c["key"] == "template")
        self.assertFalse(weak["hit"])
        self.assertFalse(next(c for c in s["entry"]["checks"] if c["key"] == "template")["passed"])

    def test_second_line_above_close(self):
        by = strong(80.0)
        by["levels"]["levels"] = [lvl("52 周低点", 75.0, 80.0, "trend_template")]
        s = self.scenarios(by, 80.0)
        line2 = next(l for l in s["reduce"]["levels"] if l["role"] == "line2")
        self.assertEqual(line2["note"], "周收盘已在此线下方")

    def test_missing_data_is_unknown(self):
        by = strong()
        by["avwap"]["metrics"] = []
        s = self.scenarios(by, e={})
        avwap = next(c for c in s["add"]["checks"] if c["key"] == "avwap")
        self.assertIsNone(avwap["passed"])
        env_check = next(c for c in s["entry"]["checks"] if c["key"] == "env")
        self.assertIsNone(env_check["passed"])

    def test_empty_history(self):
        empty = {k: result(k) for k in ("stage", "trend_template", "avwap", "chan_d", "chan_w", "levels")}
        out = playbook(empty, None, None, self.p)
        for s in out["scenarios"]:
            self.assertEqual(s["verdict"]["label"], "资料不足")

    def test_run_attaches_playbook_to_summary(self):
        d = pd.read_csv(ROOT / "tests/fixtures/US_NVDA.csv", index_col="date", parse_dates=["date"])
        b = pd.read_csv(ROOT / "tests/fixtures/IDX_SPX.csv", index_col="date", parse_dates=["date"])
        r = run(d, b, defaults())
        pb = r["summary"]["playbook"]
        self.assertEqual(len(pb["scenarios"]), 3)
        self.assertEqual(pb["as_of"], r["summary"]["as_of"])
        cutoff = str(d.index[-60].date())
        replay = run(d, b, defaults(), as_of=cutoff)["summary"]["playbook"]
        direct = run(d.loc[:cutoff], b.loc[:cutoff], defaults())["summary"]["playbook"]
        self.assertEqual(replay, direct)


if __name__ == "__main__":
    unittest.main()
