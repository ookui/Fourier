"""Exercise mutating engine operations on disposable copies of a synthetic workspace.

The Python reference runs serially. Swift also receives overlapping independent configuration
edits. Every request goes through the app's normal JSON interface; SQLite is inspected afterward
to distinguish a successful reply from a successful persistence operation.
"""
import argparse
import contextlib
import json
import os
from pathlib import Path
from queue import Queue
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import tomllib

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from engine.service import Service
from compare_engines import diffs

ASSET = "US:AMD"
DAY = "2024-01-03"
CLOCK = re.compile(r"\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}")


@contextlib.contextmanager
def server(command, root, mode):
    log = root / ("test-" + mode + ".log")
    with log.open("w") as errors, subprocess.Popen(
        command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors, text=True,
        env=dict(os.environ, FOURIER_ENGINE=mode)
    ) as process:
        lines = Queue()

        def receive():
            for line in process.stdout:
                lines.put(line)
            lines.put(None)

        threading.Thread(target=receive, daemon=True).start()
        count = 0

        def batch(requests):
            nonlocal count
            ids = []
            for op, args in requests:
                count += 1
                ids.append(str(count))
                process.stdin.write(json.dumps(dict(token=ids[-1], op=op, args=args)) + "\n")
            process.stdin.flush()
            responses = {}
            for _ in requests:
                line = lines.get(timeout=45)
                if line is None:
                    raise RuntimeError(f"{mode} exited: {log.read_text()[-1800:]}")
                response = json.loads(line)
                token = response.pop("token")
                assert token in ids and token not in responses, response
                responses[token] = response
            return [responses[token] for token in ids]
        try:
            yield batch
        finally:
            process.stdin.close()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


def fixture(root):
    service = Service(root)
    try:
        store = service.s
        store.add(ASSET)
        row = dict(date=DAY, open=10.0, high=11.0, low=9.0, close=10.5, volume=100.0, amount=None, factor=1.0)
        store.commit_bars(ASSET, [row], "test", True, "测试数据")
        store.commit_bars(ASSET, [dict(row, close=10.25)], "test2", True, "测试历史归档")
        with store.transaction() as db:
            db.execute("INSERT INTO live_bars(instrument_id,date,close) VALUES(?,?,?)", (ASSET, "2024-01-04", 11.0))
            db.execute("INSERT INTO meta VALUES(?,?)", ("history_from:" + ASSET, DAY))
        store.usage("test", ASSET, "fixture", 1, True)
    finally:
        service.s.db.close()
        service.s.lock.close()


def sql(root, statement, params=()):
    path = root / "data/fourier.sqlite3"
    with contextlib.closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        db.row_factory = sqlite3.Row
        return [dict(row) for row in db.execute(statement, params)]


def asset_state(root, asset):
    tables = ("instruments", "bars_daily", "bars_daily_archive", "adj_factors", "factors_archive",
              "source_changes", "notes", "custom_anchors", "earnings_events", "sync_state")
    return {table: sql(root, f"SELECT * FROM {table} WHERE {'id' if table == 'instruments' else 'instrument_id'}=? ORDER BY rowid", (asset,))
            for table in tables}


def audit(command, root, mode):
    output = {}
    with server(command, root, mode) as batch:
        def call(op, *, fails=False, **args):
            row = batch([(op, args)])[0]
            if fails:
                assert row.get("error"), (op, row)
                return row["error"]
            assert "data" in row, (op, row)
            return row["data"]

        output["form"] = call("config_form")
        output["add"] = call("add", query="AAPL", group="观察组", currency="USD", name="苹果")
        output["open-adopted"] = sorted(x["id"] for x in call("home")["rows"])
        call("archive", id=ASSET)
        output["archived"] = sql(root, "SELECT archived FROM instruments WHERE id=?", (ASSET,))
        call("restore", id=ASSET)
        output["restored"] = sql(root, "SELECT archived FROM instruments WHERE id=?", (ASSET,))
        call("edit", id=ASSET, name="超威", group="芯片", bench="NDX", currency="USD", list_date="1972-09-27")
        output["default-benchmark-protection"] = call("delete", id="IDX:SPX", fails=True)
        output["referenced-benchmark-protection"] = call("delete", id="IDX:NDX", fails=True)
        output["bad-anchor"] = call("anchor", id=ASSET, date="2024-01-06", label="周末", fails=True)
        call("anchor", id=ASSET, date=DAY, label="锚一", note="备注")
        anchor_key = sql(root, "SELECT id FROM custom_anchors WHERE instrument_id=?", (ASSET,))[0]["id"]
        call("anchor", id=ASSET, date=DAY, key=anchor_key, label="修改后的锚", note="更新")
        output["bad-earning"] = call("earning", id=ASSET, date=DAY, period="Q", timing="bad", fails=True)
        call("earning", id=ASSET, date=DAY, period="Q", timing="bmo")
        call("earning", id=ASSET, date=DAY, period="Q", timing="amc", hide=True)
        call("save_note", id=ASSET, method="stage", body="初稿")
        key = sql(root, "SELECT id FROM notes WHERE instrument_id=?", (ASSET,))[0]["id"]
        call("save_note", id=ASSET, method="stage", key=key, body="**修订后的笔记**")
        output["export-no-directory"] = call("export", id=ASSET, method="stage", fails=True)
        exported = Path(call("export", id=ASSET, method="stage", directory="导出")["path"])
        assert exported.parent.resolve() == root / "导出" and exported.name.startswith("US-AMD-stage-") and exported.suffix == ".md", (exported, root)
        output["exported-note"] = CLOCK.sub("<time>", exported.read_text())
        config_file = root / "tamon.toml"
        for tag, changes in [
            ("unknown", [dict(section="stage", key="does_not_exist", value=4)]),
            ("bad-area", [dict(section="profile", key="value_area", value=1.5)]),
            ("bad-order", [dict(section="sources", key="US", value=["other"])]),
        ]:
            original = config_file.read_bytes()
            output[tag] = call("config_update", changes=changes, fails=True)
            assert config_file.read_bytes() == original
        original = config_file.read_bytes()
        output["bad-color"] = call("quote_colors", red_up=1, fails=True)
        assert config_file.read_bytes() == original
        output["bad-raw-config"] = call("config", text="[stage]\nma_weeks=0", fails=True)
        assert config_file.read_bytes() == original
        # Check independent updates requested together. Final text has stable section order.
        config_ops = [
            ("config_update", {"changes": [dict(section="stage", key="ma_weeks", value=27)]}),
            ("config_update", {"changes": [dict(section="trend", key="fast", value=38)]}),
            ("quote_colors", {"red_up": True}),
        ]
        if mode == "swift":
            assert all(r == {"data": {}} for r in batch(config_ops))
        else:
            for op, args in config_ops:
                call(op, **args)
        output["persisted-config"] = config_file.read_text()
        cfg = tomllib.loads(output["persisted-config"])
        assert cfg["ui"]["red_up"] and cfg["stage"]["ma_weeks"] == 27 and cfg["trend"]["fast"] == 38
        # A file at the export directory makes writing impossible regardless of OS user permissions.
        export_dir = root / "已删除资产"
        export_dir.write_text("block export")
        original = asset_state(root, ASSET)
        call("delete", id=ASSET, fails=True)
        assert asset_state(root, ASSET) == original, "delete committed despite export failure"
        export_dir.unlink()
        output["before-delete"] = original
        for rows in output["before-delete"].values():
            for row in rows:
                for k in ("created_at", "updated_at"):
                    if isinstance(row.get(k), str) and CLOCK.fullmatch(row[k]):
                        row[k] = "<time>"
        result = Path(call("delete", id=ASSET)["export"])
        assert result.parent.resolve() == export_dir and re.fullmatch(r"US-AMD-\d{8}-\d{6}\.md", result.name), result
        output["export-before-delete"] = CLOCK.sub("<time>", result.read_text())
        assert "**修订后的笔记**" in output["export-before-delete"]
        output["after-delete"] = asset_state(root, ASSET)
        assert all(not rows for rows in output["after-delete"].values())
        if mode == "swift":
            # The migration closes a legacy deletion gap for these three asset-owned records.
            for table in ("live_bars", "source_usage"):
                assert not sql(root, f"SELECT 1 FROM {table} WHERE instrument_id=?", (ASSET,))
            assert not sql(root, "SELECT 1 FROM meta WHERE key=?", ("history_from:" + ASSET,))
        assert call("delete", id="US:AAPL")["export"] == ""
        output["invalid-second-delete"] = call("delete", id=ASSET, fails=True)
    return output


def lock_and_integrity_checks(seed, root, python, executable):
    workspace = root / "locked"
    shutil.copytree(seed, workspace)
    commands = {
        "python": [python, "-B", ROOT / "engine/server.py", workspace, "live"],
        "swift": [executable, "--engine-server", workspace],
    }
    for first, second in (("python", "swift"), ("swift", "python")):
        with server(commands[first], workspace, first) as owner:
            assert owner([("home", {})])[0]["data"]["readonly"] is False
            with server(commands[second], workspace, second) as follower:
                view = follower([("home", {})])[0]["data"]
                assert view["readonly"] is True and "另一个 Fourier 实例" in view["warning"]
                original = asset_state(workspace, ASSET)
                config = (workspace / "tamon.toml").read_bytes()
                requests = [("save_note", dict(id=ASSET, method="stage", body="只读")),
                            ("delete", dict(id=ASSET)), ("quote_colors", dict(red_up=True))]
                for response in follower(requests):
                    assert response.get("error") == view["warning"], response
                assert original == asset_state(workspace, ASSET)
                assert config == (workspace / "tamon.toml").read_bytes()

    for mode in ("python", "swift"):
        damaged = root / ("damaged-" + mode)
        shutil.copytree(seed, damaged)
        db = damaged / "data/fourier.sqlite3"
        damaged_bytes = b"intentional invalid SQLite header" * 64
        db.write_bytes(damaged_bytes)
        command = [python, "-B", ROOT / "engine/server.py", damaged, "live"] if mode == "python" else [executable,"--engine-server",damaged]
        with server(command, damaged, mode) as client:
            home = client([("home", {})])[0]["data"]
            assert home["readonly"] is True and "完整性" in home["warning"], home["warning"]
            assert client([("add", dict(query="QQQ"))])[0].get("error")
            assert client([("settings", {})])[0]["data"]["usage"] == []
        assert db.read_bytes() == damaged_bytes


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, default=ROOT / "dist/Fourier.app")
    parser.add_argument("--python", type=Path, default=Path(sys.executable))
    parser.add_argument("--report", type=Path, required=True)
    parser.add_argument("--reference-only", action="store_true", help="Validate fixture and reference operation sequence")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="fourier-mutations-") as directory:
        tmp = Path(directory).resolve()
        seed = tmp / "seed"
        fixture(seed)
        old, new = tmp / "python", tmp / "swift"
        shutil.copytree(seed, old)
        results = audit([args.python, "-B", ROOT / "engine/server.py", old, "live"], old, "python")
        if args.reference_only:
            print("Python reference passed")
            return 0
        shutil.copytree(seed, new)
        executable = args.app.resolve() / "Contents/MacOS/Fourier"
        actual = audit([executable, "--engine-server", new], new, "swift")
        lock_and_integrity_checks(seed, tmp, args.python, executable)
        count = 0
        with args.report.open("w") as report:
            for path, expected, got in diffs(results, actual):
                count += 1
                report.write(json.dumps(dict(path=path, python=expected, swift=got), ensure_ascii=False) + "\n")
        print(f"Compared {len(results)} operation results and persisted states. Differences: {count}.")
        return bool(count)


if __name__ == "__main__":
    sys.exit(main())
