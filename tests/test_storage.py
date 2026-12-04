import unittest, tempfile
from engine.store import Store
from engine.sync import sync
from engine.data.symbols import parse
from engine.data.calendar import latest, incomplete_week
from engine.config import defaults


def bar(d, p=10, q=100, f=1):
    return dict(
        date=d, open=p, high=p + 1, low=p - 1, close=p, volume=q, factor=f, amount=None
    )


class StorageTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.s = Store(self.tmp.name)
        self.i = self.s.add("NVDA")
        self.s.cfg["sources"]["US"] = ["yfinance"]
        self.history = [bar("2024-01-02"), bar("2024-01-03")]
        self.live = []
        self.calls = []

    def tearDown(self):
        self.s.db.close()
        self.s.lock.close()
        self.tmp.cleanup()

    def fetch(self, s, src, i, act, start, end):
        self.calls.append((src, act, start, end))
        if act == "live":
            return [dict(b, time=b["date"] + " 15:00") for b in self.live if start <= b["date"] <= end]
        if act == "history":
            return dict(
                rows=[b for b in self.history if start <= b["date"] <= end],
                profile=dict(name="NVIDIA", list_date="1999-01-22"),
            )
        if act == "factors":
            return self.history
        return [] if act == "earnings" else {}

    def update(self, end="2024-01-03", **kw):
        return sync(self.s, self.i, cutoff=end, fetcher=self.fetch, **kw)

    def test_backfill_when_start_moves_earlier(self):
        self.s.cfg["sync"]["history_start"] = "2024-01-03"
        self.update()
        self.assertEqual(len(self.s.frame(self.i)), 1)
        self.s.cfg["sync"]["history_start"] = ""
        self.s.db.execute("UPDATE instruments SET list_date=NULL WHERE id=?", (self.i,))
        self.s.db.commit()
        from engine.sync import wanted
        self.assertTrue(wanted(self.s, self.i)[1])
        self.calls.clear()
        msg = self.update()
        self.assertFalse(wanted(self.s, self.i)[1])
        self.assertEqual(len(self.s.frame(self.i)), 2)
        self.assertEqual(self.calls[0][2], "1900-01-01")
        self.assertIn("已更新", msg)
        self.calls.clear()
        self.assertEqual(self.update(), "已是最新")
        self.assertFalse(self.calls)

    def test_increment_and_zero_calls(self):
        self.update()
        self.calls.clear()
        self.assertEqual(self.update(), "已是最新")
        self.assertFalse(self.calls)
        self.history.append(bar("2024-01-04"))
        self.update("2024-01-04")
        self.assertEqual(self.calls[0][2], "2024-01-02")
        self.assertEqual(len(self.s.frame(self.i)), 3)

    def test_revision_archive(self):
        self.update()
        self.history[0] = bar("2024-01-02", 20)
        self.history.append(bar("2024-01-04"))
        self.update("2024-01-04")
        self.assertEqual(self.s.frame(self.i).iloc[0].close, 20)
        self.assertEqual(
            self.s.one("SELECT count(*) n FROM bars_daily_archive")["n"], 2
        )
        self.assertEqual(
            self.s.one("SELECT close FROM bars_daily_archive ORDER BY date")["close"],
            10,
        )

    def test_factor_only(self):
        self.update()
        self.calls.clear()
        self.history[1]["factor"] = 2
        self.history.append(bar("2024-01-04", f=2))
        self.update("2024-01-04")
        self.assertEqual([c[1] for c in self.calls], ["history", "factors"])
        self.assertEqual(list(self.s.frame(self.i).factor), [1.0, 2.0, 2.0])

    def test_offline_and_transaction(self):
        self.update()
        before = self.s.frame(self.i)

        def fail(*args):
            raise ValueError("不可用")

        msg = sync(self.s, self.i, fetcher=fail, cutoff="2024-01-04")
        self.assertIn("离线数据", msg)
        self.assertTrue(before.equals(self.s.frame(self.i)))
        with self.assertRaises(KeyError):
            self.s.commit_bars(self.i, [dict(date="2024-02-01")], "windpy", True)
        self.assertTrue(before.equals(self.s.frame(self.i)))

    def test_fill_when_primary_lags(self):
        self.s.cfg["sources"]["wind"]["mode"] = "off"
        self.update()
        self.live = [bar("2024-01-04", 12)]
        msg = self.update("2024-01-04")
        self.assertIn("补齐", msg)
        self.assertEqual(self.s.patched(self.i), ["2024-01-04"])
        self.assertEqual(self.s.settled(self.i), "2024-01-03")
        state = self.s.state(self.i)
        self.assertEqual((state["status"], state["last_bar_date"]), ("最新", "2024-01-04"))
        self.assertEqual(list(self.s.frame(self.i).close), [10, 10, 12])
        self.assertEqual(self.s.inst(self.i)["primary_source"], "yfinance")
        # The primary source catches up with a different volume: rows are replaced, no revision.
        gen = self.s.inst(self.i)["gen"]
        self.history.append(bar("2024-01-04", 12.3, 150))
        self.update("2024-01-04")
        self.assertEqual(self.s.patched(self.i), [])
        self.assertEqual(self.s.inst(self.i)["gen"], gen)
        self.assertEqual(self.s.frame(self.i).close.iloc[-1], 12.3)
        self.assertFalse(self.s.rows("SELECT * FROM source_changes"))

    def test_disabled_wind_with_existing_wind_history(self):
        self.update(source="wind")
        generation = self.s.inst(self.i)["gen"]
        self.s.cfg["sources"]["wind"]["mode"] = "off"
        self.calls.clear()
        self.live = [bar("2024-01-04", 12)]
        self.update("2024-01-04")
        self.assertEqual([(src, act) for src, act, *_ in self.calls], [("yfinance", "live")])
        self.assertEqual(self.s.inst(self.i)["primary_source"], "windpy")
        self.assertEqual(self.s.inst(self.i)["gen"], generation)
        self.assertEqual(self.s.patched(self.i), ["2024-01-04"])
        self.history.append(bar("2024-01-04", 12.3))
        self.update("2024-01-04", source="yfinance")
        self.assertEqual(self.s.inst(self.i)["gen"], generation + 1)
        self.assertEqual(self.s.one("SELECT count(*) n FROM bars_daily_archive")["n"], 3)

    def test_lag_without_fill(self):
        self.s.cfg["sources"]["wind"]["mode"] = "off"
        self.update()
        msg = self.update("2024-01-04")
        self.assertIn("补齐失败", msg)
        state = self.s.state(self.i)
        self.assertEqual((state["status"], state["last_bar_date"]), ("滞后", "2024-01-03"))

    def test_live_bar_kept_apart(self):
        import engine.sync as sync_module
        from engine.service import Service

        self.s.cfg["sources"]["wind"]["mode"] = "off"
        self.update()
        self.live = [bar("2024-01-04", 13)]
        original = sync_module.trading
        sync_module.trading = lambda *a, **k: "2024-01-04"
        try:
            msg = sync(self.s, self.i, cutoff="2024-01-03", fetcher=self.fetch, live=True)
        finally:
            sync_module.trading = original
        self.assertIn("盘中", msg)
        self.assertEqual(len(self.s.frame(self.i)), 2)
        self.s.db.close()
        del self.s.local.conn
        self.s.lock.close()
        svc = Service(self.tmp.name)
        try:
            frame = svc.frame(self.i)
            self.assertEqual(list(frame.close), [10, 10, 13])
            self.assertEqual(len(svc.frame(self.i, "2024-01-04")), 2)
            self.assertEqual(svc.provisional(self.i)["close"], 13)
            v = svc.version(self.i)
            svc.s.commit_bars(self.i, [bar("2024-01-04", 13.5)], "yfinance")
            self.assertIsNone(svc.provisional(self.i))
            self.assertNotEqual(svc.version(self.i), v)
        finally:
            svc.s.db.close()
            svc.s.lock.close()
            self.s = Store(self.tmp.name)

    def test_lock(self):
        other = Store(self.tmp.name)
        try:
            self.assertTrue(other.readonly)
            with self.assertRaises(ValueError):
                other.add("AMD")
        finally:
            other.db.close()
            other.lock.close()

    def test_symbols(self):
        for inp, out in [
            ("700", "HK:0700"),
            ("09988", "HK:9988"),
            ("sh600519", "CN:600519.SH"),
            ("920001", "CN:920001.BJ"),
            ("BRK.B", "US:BRK.B"),
            ("SPX", "IDX:SPX"),
            ("BTC.CME", "FUT:BTC.CME"),
            ("btc.cme", "FUT:BTC.CME"),
            ("BTC=F", "FUT:BTC.CME"),
            ("GC.CMX", "FUT:GC.CMX"),
        ]:
            self.assertEqual(parse(inp), out)

    def test_futures_symbols_and_settlement_bars(self):
        from engine.data.symbols import symbols
        from engine.data.adapters.providers import normalized
        import pandas as pd

        s = symbols("FUT:BTC.CME")
        self.assertEqual((s["region"], s["yfinance"], s["wind"], s["currency"]), ("FUT", "BTC=F", "BTC.CME", "USD"))
        self.assertEqual(defaults()["markets"]["FUT"], "CMES")
        i = self.s.add("BTC.CME")
        self.assertEqual(self.s.inst(i)["bench_id"], "IDX:SPX")
        self.assertEqual(latest(i, defaults(), "2026-12-03T21:59:00Z"), "2026-12-02")
        self.assertEqual(latest(i, defaults(), "2026-12-03T22:00:00Z"), "2026-12-03")
        # CME settlement can sit outside the day's traded high and low.
        d = pd.DataFrame(
            dict(open=[59230.0], high=[59425.0], low=[59230.0], close=[59735.0], volume=[11494.0], factor=[1.0]),
            index=pd.to_datetime(["2026-12-02"]),
        )
        with self.assertRaises(ValueError):
            normalized(d, "2026-12-01", "2026-12-03")
        row = normalized(d, "2026-12-01", "2026-12-03", settlement=True)[0]
        self.assertEqual((row["high"], row["low"], row["close"]), (59735.0, 59230.0, 59735.0))

    def test_market_clock(self):
        c = defaults()
        self.assertEqual(latest("US:NVDA", c, "2024-11-29T17:59:00Z"), "2024-11-27")
        self.assertEqual(latest("US:NVDA", c, "2024-11-29T18:00:00Z"), "2024-11-29")
        self.assertFalse(incomplete_week("US:NVDA", c, "2024-03-28"))
