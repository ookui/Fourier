import tempfile
import unittest
from pathlib import Path
from engine.service import Service
from engine.config import defaults


class WorkspaceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.workspace = Service(self.temp.name, training=True)
        self.asset = "US:NVDA"

    def tearDown(self):
        self.workspace.s.db.close()
        self.workspace.s.lock.close()
        self.temp.cleanup()

    def call(self, op, **args):
        return self.workspace.handle(op, {"id": self.asset, **args})

    def test_notes_export_archive_restore(self):
        self.call("save_note", method="stage", body="**周线**观察")
        result = self.call("detail", method="stage")
        note = result["entries"][0]
        self.call("save_note", method="stage", key=note["id"], body="修改后的观察")
        path = self.call("export", method="stage", directory=self.temp.name)["path"]
        self.assertIn("修改后的观察", Path(path).read_text())
        self.call("archive")
        self.assertEqual(self.workspace.s.inst(self.asset)["archived"], 1)
        self.call("restore")
        self.assertEqual(self.workspace.s.inst(self.asset)["archived"], 0)
        self.assertTrue(len(self.workspace.s.frame(self.asset)) > 1000)
        self.assertEqual(
            self.call("detail", method="stage")["entries"][0]["body_md"], "修改后的观察"
        )

    def test_replay_anchors_and_parameters(self):
        self.call("anchor", date="2025-12-01", label="研究锚")
        self.call("earning", date="2025-11-19", period="FY2026Q3", timing="amc")
        current = self.call("detail", method="avwap")
        self.assertTrue(any(l["label"] == "研究锚 AVWAP" for l in current["levels"]))
        self.assertEqual(
            next(e for e in current["earnings"] if e["period"] == "FY2026Q3")[
                "is_manual"
            ],
            1,
        )
        earlier = self.call("detail", method="avwap", as_of="2025-11-18")
        self.assertFalse(earlier["anchors"])
        self.assertTrue(
            all(e["announce_date"] <= "2025-11-18" for e in earlier["earnings"])
        )
        base = self.call("detail", method="volume_profile")
        alt = self.call(
            "detail", method="volume_profile", params={"profile": {"window": 63}}
        )
        self.assertNotEqual(alt["levels"], base["levels"])
        self.assertEqual(
            base["levels"], self.call("detail", method="volume_profile")["levels"]
        )
        self.assertEqual(self.workspace.s.cfg["profile"]["window"], 252)

    def test_method_overlay_selection_and_replay(self):
        args = dict(
            method="avwap",
            overlays=["stage", "trend_template", "avwap", "stage"],
            as_of="2025-11-18",
        )
        result = self.call("detail", **args)
        self.assertEqual(result["method"], "avwap")
        layers = result["layers"]
        ids = [layer["id"] for layer in layers]
        self.assertEqual(len(ids), len(set(ids)))
        for name in ("stage", "trend_template"):
            self.assertTrue(any(key.startswith(f"overlay_{name}_") for key in ids))
        self.assertTrue(
            all(p.get("time", "") <= args["as_of"] for l in layers for p in l["data"])
        )
        self.assertEqual(
            self.call("detail", method="avwap", overlays=[], as_of=args["as_of"])[
                "headline"
            ],
            result["headline"],
        )

    def test_invalid_config_preserves_file(self):
        path = Path(self.temp.name) / "tamon.toml"
        before = path.read_text()
        with self.assertRaises(ValueError):
            self.call(
                "config", text=before.replace("value_area = 0.70", "value_area = 1.8")
            )
        self.assertEqual(before, path.read_text())


class DamagedDatabaseTests(unittest.TestCase):
    def test_failed_integrity_check_is_readonly(self):
        with tempfile.TemporaryDirectory() as folder:
            data = Path(folder) / "data"
            data.mkdir()
            db = data / defaults()["paths"]["database"]
            db.write_bytes(b"damaged database" * 80)
            original = db.read_bytes()
            service = Service(folder)
            try:
                home = service.home()
                self.assertTrue(home["readonly"])
                self.assertIn("完整性", home["warning"])
                self.assertEqual(db.read_bytes(), original)
            finally:
                service.s.db.close()
                service.s.lock.close()


class ChartPreferenceTests(unittest.TestCase):
    def test_blue_workspace_upgrades_to_gray_and_preserves_preferences(self):
        from engine.config import load

        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "tamon.toml"
            for sidebar, expected in [("#DAE4F3", "#EBEBED"), ("#BCA58D", "#BCA58D")]:
                path.write_text(
                    '[ui]\npalette_version = 2\nbackground = "#E0EDF4"\n'
                    f'sidebar = "{sidebar}"\nred_up = true\nup_color = "#129449"\n'
                )
                ui = load(Path(folder))["ui"]
                self.assertEqual(ui["palette_version"], 4)
                self.assertEqual(ui["background"], "#F4F4F5")
                self.assertEqual(ui["sidebar"], expected)
                self.assertTrue(ui["red_up"])
                self.assertEqual(ui["up_color"], "#129449")

    def test_ribbon_icon_upgrades_to_paper_unless_customised(self):
        from engine.config import load

        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "tamon.toml"
            ribbon = '["#FFFFFF","#E39A0B","#10A08E","#E2506B"]'
            for colors, style, expected_style in [
                (ribbon, "ribbon", "paper"),
                ('["#121A2E","#FF6B47","#2DD4BF","#8B8CFF"]', "prism", "prism"),
            ]:
                path.write_text(
                    f'[ui]\npalette_version = 3\nicon_colors = {colors}  # 图标\nicon_style = "{style}"\n'
                )
                ui = load(Path(folder))["ui"]
                self.assertEqual(ui["palette_version"], 4)
                self.assertEqual(ui["icon_style"], expected_style)
                if style == "ribbon":
                    self.assertEqual(ui["icon_colors"], ["#FFFFFF", "#F0704F", "#B95FD9", "#4F8DF0"])
                else:
                    self.assertEqual(ui["icon_colors"][0], "#121A2E")

    def test_upgrade_and_persist_workspace_colors(self):
        from engine.config import current_config_text, load
        import tomllib

        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "tamon.toml"
            path.write_text(
                '[sync]\noverlap_days = 7\n[ui]\naccent = "#176B73" # preserve comment\nbackground = "#F5F6F3"\nup_color = "#d23f31"\ndown_color = "#1a9a5b"\nink = "#333333"\n'
            )
            service = Service(folder)
            try:
                self.assertEqual(
                    service.home()["ui"]["accent"], defaults()["ui"]["accent"]
                )
                service.handle("quote_colors", {"red_up": True})
                cfg = load(Path(folder))
                self.assertEqual(cfg["ui"]["up_color"], defaults()["ui"]["up_color"])
                self.assertEqual(cfg["ui"]["ink"], "#333333")
                self.assertEqual(cfg["sync"]["overlap_days"], 7)
                self.assertTrue(cfg["ui"]["red_up"])
                self.assertIn("# preserve comment", path.read_text())
                self.assertEqual(
                    tomllib.loads(current_config_text(path))["ui"]["accent"], "#495AA6"
                )
            finally:
                service.s.db.close()
                service.s.lock.close()


class DeleteTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.workspace = Service(self.temp.name)

    def tearDown(self):
        self.workspace.s.db.close()
        self.workspace.s.lock.close()
        self.temp.cleanup()

    def test_delete_removes_asset_and_exports_notes(self):
        s = self.workspace.s
        i = self.workspace.handle("add", {"query": "AAPL"})["id"]
        self.workspace.handle("save_note", {"id": i, "method": "stage", "body": "误加的资产"})
        result = self.workspace.handle("delete", {"id": i})
        self.assertFalse(s.one("SELECT id FROM instruments WHERE id=?", (i,)))
        for table in ("notes", "custom_anchors", "earnings_events", "sync_state", "overview_cache"):
            self.assertFalse(s.one(f"SELECT 1 AS x FROM {table} WHERE instrument_id=?", (i,)), table)
        self.assertIn("误加的资产", Path(result["export"]).read_text())
        # Benchmarks stay; the market environment cards depend on them.
        self.assertTrue(s.one("SELECT id FROM instruments WHERE id='IDX:SPX'"))

    def test_delete_without_notes_writes_nothing(self):
        i = self.workspace.handle("add", {"query": "MSFT"})["id"]
        self.assertEqual(self.workspace.handle("delete", {"id": i})["export"], "")

    def test_benchmarks_are_protected(self):
        self.workspace.handle("add", {"query": "AAPL"})
        with self.assertRaisesRegex(ValueError, "默认基准"):
            self.workspace.handle("delete", {"id": "IDX:SPX"})
        self.workspace.handle("add", {"query": "NDX"})
        self.workspace.handle("edit", {"id": "US:AAPL", "name": "Apple", "group": "观察", "bench": "NDX"})
        with self.assertRaisesRegex(ValueError, "US:AAPL"):
            self.workspace.handle("delete", {"id": "IDX:NDX"})

    def test_practice_cases_cannot_be_deleted(self):
        practice = tempfile.TemporaryDirectory()
        try:
            service = Service(practice.name, training=True)
            with self.assertRaisesRegex(ValueError, "历史案例"):
                service.handle("delete", {"id": "US:NVDA"})
            service.s.db.close()
            service.s.lock.close()
        finally:
            practice.cleanup()


class AdoptCasesTests(unittest.TestCase):
    def test_former_cases_join_personal_assets_once(self):
        with tempfile.TemporaryDirectory() as folder:
            service = Service(folder)
            s = service.s
            try:
                ids = {r["id"] for r in s.rows("SELECT id FROM instruments")}
                for i in ("US:NVDA", "HK:0700", "CN:600519.SH", "IDX:SPX", "IDX:HSI", "IDX:CSI300"):
                    self.assertIn(i, ids)
                self.assertEqual(s.inst("HK:0700")["name"], "腾讯控股")
                self.assertEqual(s.inst("HK:0700")["group_name"], "观察")
                self.assertTrue(
                    s.one("SELECT 1 AS x FROM earnings_events WHERE instrument_id='HK:0700'")
                )
                service.handle("delete", {"id": "US:NVDA"})
            finally:
                s.db.close()
                s.lock.close()
            again = Service(folder)
            try:
                self.assertFalse(
                    again.s.one("SELECT id FROM instruments WHERE id='US:NVDA'")
                )
            finally:
                again.s.db.close()
                again.s.lock.close()


class ConfigFormTests(unittest.TestCase):
    def test_form_edits_keep_comments_and_validate(self):
        import tomllib

        with tempfile.TemporaryDirectory() as folder:
            service = Service(folder)
            try:
                blocks = service.handle("config_form", {})["blocks"]
                fields = {(f["section"], f["key"]): f for g in blocks for b in g["blocks"] for f in b["fields"]}
                self.assertEqual(fields[("stage", "ma_weeks")]["value"], 30)
                self.assertEqual(fields[("chan", "bs_type")]["value"], ["1", "1p", "2", "2s", "3a", "3b"])
                self.assertIn(["wind", "yfinance"], [o["value"] for o in fields[("sources", "US")]["options"]])
                service.handle("config_update", {"changes": [
                    {"section": "stage", "key": "ma_weeks", "value": 26},
                    {"section": "sources", "key": "FUT", "value": ["yfinance"]},
                    {"section": "sources.wind", "key": "mode", "value": "off"},
                    {"section": "chan", "key": "bs_type", "value": ["1", "2", "3a"]},
                    {"section": "chan", "key": "bi_strict", "value": False},
                    {"section": "benchmarks.default", "key": "HK", "value": "IDX:HSTECH"},
                    {"section": "ui.method_colors", "key": "stage", "value": "#112233"},
                    {"section": "sync", "key": "history_start", "value": "2012-01-01"},
                ]})
                text = (Path(folder) / "tamon.toml").read_text()
                cfg = tomllib.loads(text)
                self.assertEqual(cfg["stage"]["ma_weeks"], 26)
                self.assertEqual(cfg["sources"]["FUT"], ["yfinance"])
                self.assertEqual(cfg["sources"]["wind"]["mode"], "off")
                self.assertEqual(cfg["chan"]["bs_type"], "1,2,3a")
                self.assertFalse(cfg["chan"]["bi_strict"])
                self.assertEqual(cfg["benchmarks"]["default"]["HK"], "IDX:HSTECH")
                self.assertEqual(cfg["ui"]["method_colors"]["stage"], "#112233")
                self.assertEqual(cfg["sync"]["history_start"], "2012-01-01")
                self.assertIn("# 期货连续合约", text)
                with self.assertRaises(ValueError):
                    service.handle("config_update", {"changes": [{"section": "stage", "key": "ma_weeks", "value": 0}]})
                with self.assertRaises(ValueError):
                    service.handle("config_update", {"changes": [{"section": "profile", "key": "value_area", "value": 1.5}]})
                self.assertEqual(tomllib.loads((Path(folder) / "tamon.toml").read_text())["stage"]["ma_weeks"], 26)
            finally:
                service.s.db.close()
                service.s.lock.close()
