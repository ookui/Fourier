import json, zlib, os, tempfile
from pathlib import Path
import pandas as pd
from engine.config import (
    ROOT,
    digest,
    merge,
    validate_config,
    current_config_text,
    ui_text,
)
from engine.store import Store
from engine.studies import ORDER, TITLES, run, adjust, weekly
from engine.structure import point_changes
from engine.data.calendar import calendar_warnings, incomplete_week, latest
from engine.data.symbols import parse
from engine.sync import sync, wanted


def packed(obj):
    return zlib.compress(
        json.dumps(
            obj, ensure_ascii=False, allow_nan=False, separators=(",", ":")
        ).encode(),
        1,
    )


def unpack(blob):
    return json.loads(zlib.decompress(blob))


def events_of(results, d):
    rank = {"negative": 0, "caution": 1, "positive": 2, "neutral": 3}
    events = [
        e
        for r in results.values()
        if r["method"] != "summary"
        for e in r["events"]
        if e["date"] >= d
    ]
    return sorted(
        events, key=lambda e: (rank[e["tone"]], -int(e["date"].replace("-", "")))
    )


def compact(r):
    return {
        k: r[k]
        for k in (
            "method",
            "title",
            "timeframe",
            "status",
            "headline",
            "as_of",
            "events",
        )
    } | {"metrics": r["metrics"][:3]}


def bars(d):
    if d.empty:
        return []
    frame = d[["open", "high", "low", "close", "volume"]].copy()
    frame.insert(0, "date", d.index.strftime("%Y-%m-%d"))
    return json.loads(
        frame.to_json(orient="records", double_precision=9, date_format="iso")
    )


def row_notes(store, i, method):
    return store.rows(
        "SELECT * FROM notes WHERE hidden=0 AND instrument_id=? AND method=? ORDER BY updated_at DESC,id DESC",
        (i, method),
    )


CASE_NAMES = {"US:NVDA": "英伟达", "HK:0700": "腾讯控股", "CN:600519.SH": "贵州茅台"}


class Service:
    def __init__(self, root, training=False):
        self.s = s = Store(root)
        self.training = training
        if not s.readonly:
            logs = s.root / "logs"
            logs.mkdir(exist_ok=True)
            with (logs / "fourier.log").open("a") as f:
                f.write(
                    str(pd.Timestamp.now())
                    + " chan.py "
                    + json.dumps(s.cfg["chan"])
                    + "\n"
                )
        if training and not s.readonly:
            self.seed()
        elif not s.readonly:
            self.adopt_cases()

    def adopt_cases(self):
        """Moves the former practice stocks into the personal workspace, once.

        They are added like any asset the user types in: the normal sync downloads the
        history from the configured sources. Only the bundled announcement dates are
        copied, since public sources miss several of them. A later deletion is final.
        """
        s = self.s
        if s.one("SELECT value FROM meta WHERE key='cases_adopted'"):
            return
        added = []
        for i, name in CASE_NAMES.items():
            if not s.one("SELECT id FROM instruments WHERE id=?", (i,)):
                s.add(i, name=name)
                added.append(i)
        self.case_earnings(added)
        with s.transaction() as db:
            db.execute(
                "INSERT OR REPLACE INTO meta VALUES('cases_adopted',?)",
                (str(pd.Timestamp.now()),),
            )

    def case_earnings(self, ids=None):
        cases = json.loads((ROOT / "engine/data/cases/earnings.json").read_text())
        with self.s.transaction() as db:
            for i, items in cases.items():
                if ids is not None and i not in ids:
                    continue
                for e in items:
                    cursor = db.execute(
                        "INSERT OR IGNORE INTO earnings_events VALUES(?,?,?,?,?,0,0)",
                        (i, e["period"], e["announce_date"], e["timing"], e["source"]),
                    )
                    if cursor.rowcount:
                        db.execute(
                            "UPDATE instruments SET revision=revision+1 WHERE id=?",
                            (i,),
                        )

    def seed(self):
        from engine.data.adapters.providers import normalized

        names = CASE_NAMES
        directory = ROOT / "engine/data/cases"
        manifest = json.loads((directory / "manifest.json").read_text())
        for i, case in manifest.items():
            path = directory / (i.replace(":", "_") + ".csv")
            if not self.s.one("SELECT id FROM instruments WHERE id=?", (i,)):
                self.s.add(
                    i,
                    name=names.get(i, ""),
                    group_name="历史案例" if i in names else "指数",
                )
            last = self.s.state(i).get("last_bar_date")
            if last and (
                self.s.inst(i)["primary_source"] != "历史样本" or last > case["end"]
            ):
                continue
            d = pd.read_csv(path, parse_dates=["date"])
            data = normalized(d, "1900-01-01", "2099-01-01")
            self.s.commit_bars(
                i, data, case["source"], True, "教学案例升级", case["profile"]
            )
        self.case_earnings()
        for row in self.s.rows("SELECT id FROM instruments"):
            self.compute(row["id"])

    def live_bar(self, i):
        """Today's unclosed bar fetched on a manual update, while history has not reached it."""
        last = self.s.state(i).get("last_bar_date") or ""
        try:
            r = self.s.one("SELECT * FROM live_bars WHERE instrument_id=?", (i,))
        except Exception:
            return None
        return r if r and r["date"] > last else None

    def frame(self, i, asof=None):
        """Daily history; without a cutoff date the unclosed bar is appended with the last factor."""
        raw = self.s.frame(i, asof)
        r = None if asof else self.live_bar(i)
        if r and len(raw):
            row = {k: float(r[k]) for k in ("open", "high", "low", "close", "volume")}
            row["factor"] = float(raw.factor.iloc[-1])
            raw = pd.concat([raw, pd.DataFrame([row], index=pd.DatetimeIndex([r["date"]]))])
            raw.index.name = "date"
        return raw

    def provisional(self, i):
        r = self.live_bar(i)
        if not r:
            return None
        return dict(
            date=r["date"],
            close=r["close"],
            source=r["source"],
            time=r["quote_time"] or r["fetched_at"],
        )

    def version(self, i):
        s = self.s
        inst = s.inst(i)
        b = s.inst(inst["bench_id"])
        state = s.state(i)
        live = [
            (x or {}).get(k, "")
            for x in (self.live_bar(i), self.live_bar(b["id"]))
            for k in ("date", "close", "quote_time")
        ]
        return "|".join(
            map(
                str,
                live
                + [
                    state.get("last_bar_date", ""),
                    state.get("last_factor_value", ""),
                    "studies-v5",
                    inst["revision"],
                    b["id"],
                    b["revision"],
                    digest(
                        {
                            k: s.cfg[k]
                            for k in (
                                "stage",
                                "trend",
                                "avwap",
                                "profile",
                                "chan",
                                "levels",
                                "playbook",
                                "sync",
                            )
                        }
                    ),
                ],
            )
        )

    def compute(self, i, asof=None, params=None, method=None, *, all_methods=False):
        s = self.s
        inst = s.inst(i)
        v = self.version(i)
        live = not asof and not params
        if live and not all_methods:
            if method:
                saved = s.one(
                    "SELECT result_json FROM analysis_cache WHERE instrument_id=? AND method=? AND data_version=?",
                    (i, method, v),
                )
                if saved:
                    return unpack(saved["result_json"])
            else:
                saved = s.one(
                    "SELECT body FROM overview_cache WHERE instrument_id=? AND version=?",
                    (i, v),
                )
                if saved:
                    return json.loads(saved["body"])
        cfg = merge(json.loads(json.dumps(s.cfg)), params or {})
        raw = self.frame(i, asof)
        bench = self.frame(inst["bench_id"], asof)
        provisional = None if asof else self.provisional(i)
        date = str(raw.index[-1].date()) if len(raw) else ""
        partial = incomplete_week(i, cfg, date)
        earnings = s.rows(
            "SELECT * FROM earnings_events WHERE instrument_id=? AND hidden=0", (i,)
        )
        anchors = s.rows(
            "SELECT * FROM custom_anchors WHERE instrument_id=? AND hidden=0 ORDER BY date",
            (i,),
        )
        by = run(raw, bench, cfg, earnings, anchors, inst["list_date"], asof, partial)
        if inst["market"] in ("IDX", "FUT") and by["avwap"]["status"]["code"] == "noearn":
            headline = "指数与期货没有财报，参照 52 周高低点、年初和自定义锚点。"
            by["avwap"].update(
                status=dict(code="noearn", label="无财报锚", tone="neutral"),
                headline=headline,
            )
            by["summary"]["notes"] = [
                "无财报锚 · " + headline if n.startswith("缺财报日期") else n
                for n in by["summary"]["notes"]
            ]
        for r in by.values():
            r["data_version"] = v if live else date
        # Keep even a disappearing signal visible after reopening the same version.
        for k in ("chan_d", "chan_w"):
            r = by[k]
            if live and not s.readonly and date and not provisional:
                prev = s.one(
                    "SELECT * FROM chan_bsp_history WHERE instrument_id=? AND timeframe=? ORDER BY rowid DESC LIMIT 1",
                    (i, k),
                )
                if prev:
                    r["events"] += (
                        json.loads(prev["events"])
                        if prev["version"] == v
                        else point_changes(
                            json.loads(prev["bsp_json"]), r["points"], date
                        )
                    )
        cutoff = (
            str(raw.index[-min(len(raw), cfg["sync"]["event_days"])].date())
            if len(raw)
            else ""
        )
        events = events_of(by, cutoff)
        by["summary"]["events"] = events[:3]
        snapshot = dict(
            spark=adjust(raw).close.tail(32).tolist(),
            cards=[compact(by[k]) for k in ORDER],
            playbook=by["summary"]["playbook"],
            last=date,
            events=events,
            partial=partial,
            provisional=provisional,
            close=float(raw.close.iloc[-1]) if len(raw) else None,
            change=float(adjust(raw).close.pct_change().iloc[-1] * 100)
            if len(raw) > 1
            else None,
        )
        if live and not s.readonly and self.version(i) == v:
            with s.transaction() as db:
                for k, r in by.items():
                    db.execute(
                        "INSERT INTO analysis_cache VALUES(?,?,?,?,?,?,CURRENT_TIMESTAMP) ON CONFLICT(instrument_id,method,timeframe,params_hash) DO UPDATE SET data_version=excluded.data_version,result_json=excluded.result_json,computed_at=CURRENT_TIMESTAMP",
                        (i, k, r["timeframe"], "default", v, packed(r)),
                    )
                    if k in ("chan_d", "chan_w") and date and not provisional:
                        db.execute(
                            "INSERT OR IGNORE INTO chan_bsp_history(instrument_id,timeframe,version,bsp_json,events) VALUES(?,?,?,?,?)",
                            (i, k, v, json.dumps(r["points"]), json.dumps(r["events"])),
                        )
                db.execute(
                    "INSERT INTO overview_cache VALUES(?,?,?) ON CONFLICT(instrument_id) DO UPDATE SET version=excluded.version,body=excluded.body",
                    (i, v, json.dumps(snapshot, ensure_ascii=False, allow_nan=False)),
                )
        if all_methods:
            return by
        return by[method] if method else snapshot

    def home(self):
        s = self.s
        try:
            records = s.rows(
                "SELECT i.*,z.status,z.message,z.last_bar_date,c.body AS cache FROM instruments i LEFT JOIN sync_state z ON z.instrument_id=i.id LEFT JOIN overview_cache c ON c.instrument_id=i.id ORDER BY i.created_at,i.id"
            )
        except Exception:
            if not s.readonly:
                raise
            records = []
        for row in records:
            cache = row.pop("cache")
            data = json.loads(cache) if cache else {}
            # Caches written before the scenario view lack it; refresh once.
            if data and "playbook" not in data and not s.readonly:
                try:
                    with s.compute_lock:
                        data = self.compute(row["id"])
                except Exception:
                    pass
            row.update(data)
            if row.get("status") in ("最新", None):
                try:
                    row["status"] = (
                        "最新"
                        if (row.get("last_bar_date") or "") >= latest(row["id"], s.cfg)
                        and not wanted(s, row["id"])[1]
                        else "待更新"
                    )
                except ValueError:
                    row["status"] = "日历待更新"
        return dict(
            rows=records,
            benchmarks=list(dict.fromkeys(s.cfg["benchmarks"]["default"].values())),
            root=str(s.root),
            database=str(s.path),
            warning=s.warning,
            readonly=s.readonly,
            training=self.training,
            refresh_minutes=s.cfg["sync"]["refresh_minutes"],
            ui=s.cfg["ui"],
            # Method parameters for the 指标学习 pages.
            params={
                k: s.cfg[k]
                for k in ("stage", "trend", "avwap", "profile", "chan", "levels", "playbook")
            },
        )

    def detail(self, a):
        i = a["id"]
        m = a["method"]
        s = self.s
        tf = a.get("tf") or ("W" if m in ("stage", "chan_w") else "D")
        asof = a.get("as_of") or None
        raw = self.frame(i, asof)
        q = adjust(raw)
        b = q if a.get("adj", "qfq") == "qfq" else raw
        overlays = a.get("overlays", [a["overlay"]] if a.get("overlay") else [])
        replay_methods = (
            self.compute(i, asof, all_methods=True)
            if asof and overlays and m != "environment"
            else {}
        )
        if m == "environment":
            i = s.inst(i)["bench_id"]
            raw = self.frame(i, asof)
            q = adjust(raw)
            b = q
            r = self.compute(i, asof, method="stage").copy()
            r.update(
                title="市场环境",
                method=m,
                notes=[
                    "基准 " + i,
                    self.compute(i, asof, method="trend_template")["headline"],
                    self.compute(i, asof, method="chan_w")["headline"],
                    "市场环境仅使用指数价格与结构，不含市场宽度。",
                ],
            )
        else:
            main = (
                replay_methods[m]
                if replay_methods and not a.get("params")
                else self.compute(i, asof, a.get("params"), m)
            )
            r = main.copy()
        if m == "summary" and len(b):
            from engine.analysis import line

            base = dict(layers=[])
            if tf == "W":
                wk = weekly(b)
                for k in ("short_weeks", "ma_weeks"):
                    n = s.cfg["stage"][k]
                    line(base, "ma" + str(n), f"MA{n} 周", wk.close.rolling(n).mean())
            else:
                for k in ("fast", "slow"):
                    n = s.cfg["trend"][k]
                    line(base, k, f"SMA{n}", b.close.rolling(n).mean())
            r["layers"] = base["layers"] + r["layers"]
        if m == "levels":
            for l, v in zip(r["layers"], r["levels"]):
                l["sources"] = list(dict.fromkeys(z["source"] for z in v["members"]))
                l["style"]["colorIndex"] = ORDER.index(l["sources"][0])
        for other_method in dict.fromkeys(overlays):
            if other_method not in ORDER or other_method in (m, "summary"):
                continue
            other = replay_methods.get(other_method) or self.compute(
                i, asof, method=other_method
            )
            r["layers"] = r["layers"] + [
                dict(
                    x,
                    id=f"overlay_{other_method}_{x['id']}",
                    label=f"{TITLES[other_method]} · {x['label']}",
                    pane="main"
                    if x["pane"] == "main"
                    else f"{other_method}_{x['pane']}",
                    style=x["style"].copy(),
                )
                for x in other["layers"]
            ]
        for n, l in enumerate(r["layers"]):
            l["style"].setdefault("colorIndex", n)
        if a.get("adj") == "raw":
            r["layers"] = []
        docs = ROOT / "docs/methods"
        doc = {
            "chan_d": "chan",
            "chan_w": "chan",
            "summary": "levels",
            "environment": "stage",
        }.get(m, m)
        r.update(
            bars=bars(weekly(b) if tf == "W" else b),
            partial=incomplete_week(i, s.cfg, str(b.index[-1].date()))
            if len(b)
            else False,
            provisional=None if asof else self.provisional(a["id"]),
            doc=(docs / (doc + ".md")).read_text(),
            entries=row_notes(s, a["id"], m),
            anchors=s.rows(
                "SELECT * FROM custom_anchors WHERE instrument_id=? AND hidden=0 ORDER BY date",
                (a["id"],),
            ),
            earnings=s.rows(
                "SELECT * FROM earnings_events WHERE instrument_id=? AND hidden=0 ORDER BY announce_date DESC",
                (a["id"],),
            ),
        )
        r["playbook"] = (
            replay_methods["summary"]
            if replay_methods
            else self.compute(a["id"], asof, method="summary")
        ).get("playbook")
        if asof:
            r["anchors"] = [p for p in r["anchors"] if p["date"] <= asof]
            r["earnings"] = [p for p in r["earnings"] if p["announce_date"] <= asof]
        if a.get("previous_points") is not None and m in ("chan_w", "chan_d") and asof:
            r["events"] += point_changes(
                a["previous_points"], r.get("points", []), r["as_of"]
            )
        return r

    def delete(self, i):
        """Removes an asset the user added by mistake. Notes are exported first."""
        s = self.s
        if self.training:
            raise ValueError("历史案例中的资产不可删除")
        s.writeable()
        if not s.one("SELECT id FROM instruments WHERE id=?", (i,)):
            raise ValueError("资产不存在")
        if i in s.cfg["benchmarks"]["default"].values():
            raise ValueError("默认基准指数不可删除；可在配置中更换默认基准后再删除")
        users = [
            r["id"]
            for r in s.rows(
                "SELECT id FROM instruments WHERE bench_id=? AND id<>? ORDER BY id", (i, i)
            )
        ]
        if users:
            raise ValueError("以下资产以它为基准：" + "、".join(users) + "。请先更改它们的基准")
        notes = s.rows(
            "SELECT * FROM notes WHERE instrument_id=? ORDER BY method,updated_at", (i,)
        )
        export = ""
        if notes:
            folder = s.root / "已删除资产"
            folder.mkdir(exist_ok=True)
            stamp = pd.Timestamp.now().strftime("%Y%m%d-%H%M%S")
            path = folder / (i.replace(":", "-") + "-" + stamp + ".md")
            path.write_text(
                "# "
                + i
                + " · 删除前导出的笔记\n\n"
                + "\n\n".join(
                    "## " + TITLES.get(n["method"], n["method"]) + " · " + n["updated_at"]
                    + "\n\n" + n["body_md"]
                    for n in notes
                ),
                encoding="utf-8",
            )
            export = str(path)
        with s.transaction() as db:
            for table in (
                "bars_daily", "bars_daily_archive", "adj_factors", "factors_archive",
                "earnings_events", "custom_anchors", "notes", "sync_state", "analysis_cache",
                "overview_cache", "chan_bsp_history", "source_changes",
            ):
                db.execute(f"DELETE FROM {table} WHERE instrument_id=?", (i,))
            db.execute("DELETE FROM instruments WHERE id=?", (i,))
        return dict(export=export)

    def handle(self, op, a):
        s = self.s
        i = a.get("id", "")
        if op == "home":
            return self.home()
        if op == "add" and self.training:
            raise ValueError("请返回个人工作区添加资产")
        if op == "add":
            return dict(
                id=s.add(
                    a["query"],
                    a.get("name", ""),
                    a.get("group", ""),
                    a.get("bench", ""),
                    a.get("list_date") or None,
                    a.get("currency") or None,
                )
            )
        if op == "overview":
            with s.compute_lock:
                r = self.compute(i)
                inst = s.inst(i)
                b = inst["bench_id"]
                env = self.compute(b)
                return dict(r, instrument=inst, environment=env, state=s.state(i))
        if op == "chart":
            from engine.analysis import line

            frame = self.frame(i)
            d = adjust(frame) if a.get("adj", "qfq") == "qfq" else frame
            if a.get("tf") == "W":
                d = weekly(d)
            r = dict(bars=bars(d), layers=[])
            if a.get("tf", "D") == "D":
                for k in ("fast", "slow"):
                    n = s.cfg["trend"][k]
                    line(r, k, f"SMA{n}", d.close.rolling(n).mean())
            return r
        if op == "detail":
            with s.compute_lock:
                return self.detail(a)
        if op == "sync":
            msg = sync(
                s, i, a.get("mode", "incremental"), a.get("source"), live=bool(a.get("live"))
            )
            with s.compute_lock:
                self.compute(i)
            return dict(message=msg)
        if op == "delete":
            return self.delete(i)
        if op in ("archive", "restore", "edit"):
            bench = parse(a["bench"]) if op == "edit" and a.get("bench") else None
            if bench:
                if not bench.startswith("IDX:"):
                    raise ValueError("基准须为指数")
                if not s.one("SELECT id FROM instruments WHERE id=?", (bench,)):
                    s.add(bench, group_name="指数")
            with s.transaction() as db:
                if op == "edit":
                    db.execute(
                        "UPDATE instruments SET name=?,group_name=?,bench_id=coalesce(?,bench_id),currency=coalesce(nullif(?,''),currency),list_date=coalesce(nullif(?,''),list_date),revision=revision+1 WHERE id=?",
                        (
                            a["name"],
                            a["group"],
                            bench,
                            a.get("currency", ""),
                            a.get("list_date", ""),
                            i,
                        ),
                    )
                else:
                    db.execute(
                        "UPDATE instruments SET archived=? WHERE id=?",
                        (int(op == "archive"), i),
                    )
            return {}
        if op == "quote_colors":
            s.writeable()
            red = a["red_up"]
            if type(red) is not bool:
                raise ValueError("无效的涨跌配色")
            text = ui_text(
                current_config_text(s.root / "tamon.toml"),
                {"red_up": "true" if red else "false"},
            )
            self.handle("config", {"text": text})
            s.cfg["ui"]["red_up"] = red
            return {}
        if op == "config_form":
            from engine.config_form import form

            return dict(blocks=form(s.cfg), readonly=s.readonly)
        if op == "config_update":
            from engine.config_form import apply

            s.writeable()
            text = apply(current_config_text(s.root / "tamon.toml"), a["changes"])
            return self.handle("config", {"text": text})
        if op == "config":
            import tomllib

            s.writeable()
            validate_config(tomllib.loads(a["text"]))
            with tempfile.NamedTemporaryFile(
                mode="w", encoding="utf-8", dir=s.root, delete=False
            ) as f:
                f.write(a["text"])
                f.flush()
                os.fsync(f.fileno())
            os.replace(f.name, s.root / "tamon.toml")
            return {}
        if op in ("wind_probe", "wind_quote"):
            from engine.data.adapters.client import fetch

            s.writeable()
            target = "IDX:CSI300" if op == "wind_probe" else i
            day = latest(target, s.cfg)
            action = "probe" if op == "wind_probe" else "quote"
            return fetch(s, "windpy", target, action, day, day)
        if op == "settings" and s.readonly and "完整性" in s.warning:
            return dict(
                root=str(s.root),
                database=str(s.path),
                config=current_config_text(s.root / "tamon.toml"),
                usage=[],
                reports=[],
                warning=s.warning,
                export="",
            )
        if op == "settings":
            return dict(
                calendars=calendar_warnings(s.cfg),
                root=str(s.root),
                database=str(s.path),
                config=current_config_text(s.root / "tamon.toml"),
                usage=s.rows(
                    "SELECT source,endpoint,count(*) calls,sum(rows) total,sum(fields) fields,sum(1-ok) failures FROM source_usage WHERE ts>=datetime('now',?) GROUP BY source,endpoint ORDER BY calls DESC",
                    ("-" + str(s.cfg["sync"]["usage_days"]) + " days",),
                ),
                reports=s.rows(
                    "SELECT * FROM source_changes ORDER BY rowid DESC LIMIT 30"
                ),
                warning=s.warning,
                export=s.cfg["paths"]["notes_export_dir"],
            )
        if op == "save_note":
            with s.transaction() as db:
                if a.get("key"):
                    db.execute(
                        "UPDATE notes SET body_md=?,updated_at=CURRENT_TIMESTAMP,hidden=? WHERE id=? AND instrument_id=? AND method=?",
                        (
                            a["body"],
                            int(a.get("hide", False)),
                            a["key"],
                            i,
                            a["method"],
                        ),
                    )
                else:
                    db.execute(
                        "INSERT INTO notes(instrument_id,method,body_md) VALUES(?,?,?)",
                        (i, a["method"], a["body"]),
                    )
            return {}
        if op == "export":
            target = a.get("directory") or s.cfg["paths"]["notes_export_dir"]
            if not target:
                raise ValueError("请选择导出目录")
            dest = s.root / Path(target).expanduser()
            dest.mkdir(parents=True, exist_ok=True)
            entries = row_notes(s, i, a["method"])
            with tempfile.NamedTemporaryFile(
                mode="w",
                encoding="utf-8",
                prefix=i.replace(":", "-") + "-" + a["method"] + "-",
                suffix=".md",
                dir=dest,
                delete=False,
            ) as f:
                f.write(
                    "# "
                    + i
                    + " · "
                    + TITLES[a["method"]]
                    + "\n\n"
                    + "\n\n".join(
                        "## " + n["updated_at"] + "\n\n" + n["body_md"] for n in entries
                    )
                )
                return dict(path=f.name)
        if op in ("anchor", "earning"):
            day = str(pd.Timestamp(a["date"]).date())
            with s.transaction() as db:
                if op == "anchor":
                    if not s.one(
                        "SELECT b.date FROM bars_daily b JOIN instruments i ON b.gen=i.gen AND i.id=b.instrument_id WHERE i.id=? AND b.date=?",
                        (i, day),
                    ):
                        raise ValueError("所选日期没有已收盘 K 线")
                    if a.get("key"):
                        db.execute(
                            "UPDATE custom_anchors SET date=?,label=?,note=?,hidden=? WHERE id=? AND instrument_id=?",
                            (
                                day,
                                a["label"],
                                a.get("note", ""),
                                int(a.get("hide", False)),
                                a["key"],
                                i,
                            ),
                        )
                    else:
                        db.execute(
                            "INSERT INTO custom_anchors(instrument_id,date,label,note) VALUES(?,?,?,?)",
                            (i, day, a["label"], a.get("note", "")),
                        )
                else:
                    if a["timing"] not in ("bmo", "amc", "unknown"):
                        raise ValueError("公告时段无效")
                    db.execute(
                        "INSERT INTO earnings_events VALUES(?,?,?,?,?,1,?) ON CONFLICT(instrument_id,period) DO UPDATE SET announce_date=excluded.announce_date,timing=excluded.timing,source='手工',is_manual=1,hidden=excluded.hidden",
                        (
                            i,
                            a["period"],
                            day,
                            a["timing"],
                            "手工",
                            int(a.get("hide", False)),
                        ),
                    )
                db.execute(
                    "UPDATE instruments SET revision=revision+1 WHERE id=?", (i,)
                )
            return {}
        raise ValueError("未知操作")
