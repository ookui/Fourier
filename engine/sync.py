from datetime import date, timedelta
import pandas as pd
from engine.data.adapters.client import fetch
from engine.data.calendar import latest


def sources(cfg, inst, requested):
    srcs = [requested] if requested else cfg["sources"][inst["market"]]
    out = []
    for s in srcs:
        if s != "wind":
            out.append(s)
            continue
        mode = cfg["sources"]["wind"]["mode"]
        if mode != "off":
            out.append("windpy")
    return out


def sync(store, i, mode="incremental", source=None, fetcher=fetch, cutoff=None):
    store.writeable()
    with store.jobs[i]:
        inst = store.inst(i)
        cfg = store.cfg
        s = cfg["sync"]
        old = store.state(i)
        end = cutoff or latest(i, cfg)
        last = old.get("last_bar_date")
        if mode == "incremental" and not source and last and last >= end:
            return "已是最新"
        start = max(s["history_start"], inst["list_date"] or s["history_start"])
        before = store.frame(i)
        legacy = inst["primary_source"] in ("bridge", "历史样本")
        full = not last or mode == "full" or bool(source) or legacy
        begin = (
            start
            if full
            else str(before.index[-min(len(before), s["overlap_days"])].date())
        )
        failures = []
        reason = "数据源切换" if source else "强制全量" if last else "首次下载"
        selected = source or (None if legacy else inst["primary_source"])
        for src in sources(cfg, inst, selected):
            try:
                result = fetcher(store, src, i, "history", begin, end)
                rows = result["rows"]
                info = result.get("profile", {})
                factors = None
                if not rows or rows[-1]["date"] > end:
                    raise ValueError("无可写入的已收盘行情")
                if inst["market"] == "IDX" and rows[-1]["date"] < end:
                    raise ValueError(
                        "指数来源尚未更新至 " + end + "，当前末日 " + rows[-1]["date"]
                    )
                if last and rows[-1]["date"] < last:
                    raise ValueError("来源返回的历史末日早于库内数据")
                if not full:
                    overlap = [
                        (r, before.loc[r["date"]])
                        for r in rows
                        if pd.Timestamp(r["date"]) in before.index
                    ]
                    revision = not overlap or any(
                        abs(r["close"] / o.close - 1) > s["price_revision"]
                        or abs(r["volume"] - o.volume) > s["volume_revision"] * o.volume
                        for r, o in overlap
                    )
                    if revision:
                        result = fetcher(store, src, i, "history", start, end)
                        rows = result["rows"]
                        full = True
                        reason = "重叠区修订"
                    elif any(
                        abs(r["factor"] / o.factor - 1) > s["factor_tolerance"]
                        for r, o in overlap
                    ):
                        factors = fetcher(store, src, i, "factors", start, end)
                        if not set(before.index.strftime("%Y-%m-%d")).issubset(
                            {f["date"] for f in factors}
                        ):
                            raise ValueError("重取因子未覆盖已有行情")
                if last and full and (not rows or rows[-1]["date"] < last):
                    raise ValueError("全量数据未覆盖已有末日")
                if (
                    not last
                    and inst["market"] not in ("IDX", "FUT")
                    and (not info.get("name") or not info.get("list_date"))
                ):
                    try:
                        info.update(
                            {
                                k: v
                                for k, v in fetcher(
                                    store, src, i, "profile", start, end
                                ).items()
                                if v
                            }
                        )
                    except Exception:
                        pass
                store.commit_bars(i, rows, src, full, reason, info, factors)
                break
            except Exception as e:
                failures.append(src + " · " + str(e))
        else:
            msg = "；".join(failures) or "未启用数据源"
            state = "离线" if last else "失败"
            with store.transaction() as db:
                db.execute(
                    "INSERT INTO sync_state(instrument_id,status,message) VALUES(?,?,?) ON CONFLICT(instrument_id) DO UPDATE SET status=excluded.status,message=excluded.message",
                    (i, state, msg),
                )
            return ("离线数据，截至 " + last if last else "更新失败") + " · " + msg
        today = date.today()
        checked = old.get("last_earnings_at")
        latest_event = store.one(
            "SELECT max(announce_date) AS d FROM earnings_events WHERE instrument_id=? AND hidden=0 AND announce_date<=?",
            (i, end),
        ).get("d")
        overdue = (
            latest_event
            and (today - date.fromisoformat(latest_event)).days
            >= s["earnings_age_days"]
            and (
                not checked
                or checked
                < str(
                    date.fromisoformat(latest_event)
                    + timedelta(days=s["earnings_age_days"])
                )
            )
        )
        if inst["market"] not in ("IDX", "FUT") and (
            not checked
            or (today - date.fromisoformat(checked)).days >= s["earnings_days"]
            or overdue
        ):
            try:
                items = fetcher(store, src, i, "earnings", start, end)
                with store.transaction() as db:
                    for e in items:
                        db.execute(
                            """INSERT INTO earnings_events(instrument_id,period,announce_date,timing,source,is_manual) VALUES(?,?,?,?,?,0) ON CONFLICT(instrument_id,period) DO UPDATE SET announce_date=excluded.announce_date,timing=excluded.timing WHERE is_manual=0""",
                            (i, e["period"], e["announce_date"], e["timing"], src),
                        )
                    db.execute(
                        "UPDATE sync_state SET last_earnings_at=? WHERE instrument_id=?",
                        (str(today), i),
                    )
            except Exception:
                pass
        return "已更新至 " + rows[-1]["date"]
