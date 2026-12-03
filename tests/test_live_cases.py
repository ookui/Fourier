import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from engine.config import ROOT, validate_config
from engine.data.adapters.client import fetch, wind
from engine.service import Service
from engine.store import Store
from engine.sync import sources
from test_storage import bar


class LiveCaseTests(unittest.TestCase):
    def test_migrate_only_fixed_history_and_keep_notes(self):
        with tempfile.TemporaryDirectory() as folder:
            workspace = Service(folder)
            store = workspace.s
            try:
                i = store.add("NVDA")
                store.commit_bars(i, [bar("2025-12-31")], "历史样本", True)
                workspace.handle(
                    "save_note", {"id": i, "method": "stage", "body": "原笔记"}
                )
                workspace.training = True
                workspace.seed()
                end = json.loads(
                    (ROOT / "engine/data/cases/manifest.json").read_text()
                )[i]["end"]
                self.assertEqual(store.state(i)["last_bar_date"], end)
                self.assertEqual(store.inst(i)["primary_source"], "yfinance")
                self.assertEqual(
                    store.one("SELECT body_md FROM notes")["body_md"], "原笔记"
                )
                self.assertEqual(
                    store.one("SELECT count(*) AS n FROM bars_daily_archive")["n"], 1
                )
                gen = store.inst(i)["gen"]
                workspace.seed()
                self.assertEqual(store.inst(i)["gen"], gen)
                with patch("engine.service.sync", return_value="已是最新") as update:
                    self.assertEqual(
                        workspace.handle("sync", {"id": i})["message"], "已是最新"
                    )
                    update.assert_called_once()
            finally:
                store.db.close()
                store.lock.close()

    def test_bridge_settings_use_only_local_sdk(self):
        cfg = validate_config(
            {"sources": {"wind": {"mode": "bridge", "bridge_url": "old"}}}
        )
        self.assertEqual(sources(cfg, {"market": "US"}, None), ["windpy", "yfinance"])
        self.assertNotIn("bridge_url", cfg["sources"]["wind"])

    def test_empty_wsd_keeps_quote_separate_from_history(self):
        from types import SimpleNamespace
        from unittest.mock import Mock
        from engine.data.adapters.providers import perform

        api = Mock()
        api.isconnected.return_value = True
        api.wsd.return_value = SimpleNamespace(
            Data=[[None]], Times=["2026-12-02"], ErrorCode=0
        )
        api.wsq.return_value = SimpleNamespace(
            Fields=["RT_DATE", "RT_TIME", "RT_LAST", "RT_PRE_CLOSE"],
            Data=[[20261203.0], [113003.0], [4069.20], [4076.09]],
            ErrorCode=0,
        )
        with patch.dict("sys.modules", {"WindPy": SimpleNamespace(w=api)}):
            result = perform(
                "windpy",
                "IDX:CSI300",
                "probe",
                "2026-12-02",
                "2026-12-02",
                validate_config({}),
            )
        self.assertIsNone(result["close"])
        self.assertEqual(result["quote"]["time"], "2026-12-03 11:30:03")
        self.assertEqual(result["quote"]["price"], 4069.20)
        self.assertIn("错误码 0", result["message"])

    def test_authenticated_session_reuse_and_wsd_audit(self):
        with tempfile.TemporaryDirectory() as folder:
            sdk = Path(folder, "WindPy.py")
            sdk.write_text("""
class Reply:
    ErrorCode = 0
    Data = [[100.5]]
    Times = ["2026-12-02"]
class API:
    def start(self, **kw):
        return Reply()
    def isconnected(self):
        return True
    def wsd(self, *args):
        return Reply()
w = API()
""")
            store = Store(folder)
            store.cfg["paths"]["wind_python"] = folder
            wind.close()
            try:
                for _ in range(2):
                    result = fetch(
                        store,
                        "windpy",
                        "IDX:CSI300",
                        "probe",
                        "2026-12-02",
                        "2026-12-02",
                    )
                    self.assertEqual(result["close"], 100.5)
                self.assertEqual(
                    store.rows("SELECT endpoint FROM source_usage ORDER BY rowid"),
                    [{"endpoint": "start"}, {"endpoint": "wsd"}, {"endpoint": "wsd"}],
                )
            finally:
                wind.close()
                store.db.close()
                store.lock.close()
