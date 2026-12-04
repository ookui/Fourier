from datetime import date, timedelta
import pandas as pd
from engine.data.adapters.client import fetch
from engine.data.calendar import latest, sessions as closed_sessions, trading


def sources(cfg, inst, requested):
    srcs = [requested] if requested else cfg["sources"][inst["market"]]
    out = []
    for s in srcs:
        if s not in ("wind", "windpy"):
            out.append(s)
            continue
        mode = cfg["sources"]["wind"]["mode"]
        if mode != "off":
            out.append("windpy")
    return out


def live_sources(cfg):
    out = [] if cfg["sources"]["wind"]["mode"] == "off" else ["windpy"]
    return out + ["yfinance"]


def usable(r):
    """A bar from a quote endpoint; the range is widened to hold open and close."""
    try:
        v = {k: float(r[k]) for k in ("open", "high", "low", "close", "volume")}
    except (KeyError, TypeError, ValueError):
        return None
    if not all(0 < v[k] < float("inf") for k in ("open", "high", "low", "close")):
        return None
    if not 0 <= v["volume"] < float("inf"):
        return None
    v["high"] = max(v["high"], v["open"], v["close"])
    v["low"] = min(v["low"], v["open"], v["close"])
    return dict(r, **v)


def fill(store, i, primary, end, fetcher, note="", lagging="滞后"):
    """Closed sessions the primary source has not published yet are taken from a quote
    source and marked as filled. Returns the status message."""
    cfg = store.cfg
    settled = store.settled(i)
    have = set(store.patched(i))
    want = [d for d in closed_sessions(i, cfg, settled, end) if d not in have]
    errors = []
    rows = []
    used = ""
    for src in live_sources(cfg) if want else []:
        try:
            got = {
                r["date"]: r
                for r in map(usable, fetcher(store, src, i, "live", want[0], end))
                if r and r["date"] in want
            }
            # Only an unbroken run from the first missing session is written.
            for d in want:
                if d not in got:
                    break
                rows.append(got[d])
            if rows:
                used = src
                break
            errors.append(src + " · 无 " + want[0] + " 行情")
        except Exception as e:
            errors.append(src + " · " + str(e))
    filled = sorted(have | {r["date"] for r in rows})
    head = note + ("；" if note else "") + primary + " 截至 " + (settled or "—")
    if filled:
        head += "，" + "、".join(filled) + " 为补齐数据" + ("（" + used + "）" if used else "")
    if errors and (not rows or rows[-1]["date"] < end):
        head += "；补齐失败：" + "；".join(errors)
    done = max(filled + [settled or ""]) >= end
    store.patch_bars(i, rows, used, "最新" if done else lagging, head)
    return head


def quote_now(store, i, fetcher):
    """During the session, the latest bar is kept apart from daily history."""
    day = trading(i, store.cfg)
    last = store.state(i).get("last_bar_date") or ""
    if not day or day <= last:
        return ""
    errors = []
    for src in live_sources(store.cfg):
        try:
            r = next(
                (
                    x
                    for x in map(usable, fetcher(store, src, i, "live", day, day))
                    if x and x["date"] == day
                ),
                None,
            )
            if not r:
                raise ValueError("无 " + day + " 盘中行情")
            with store.transaction() as db:
                db.execute(
                    "INSERT INTO live_bars(instrument_id,date,open,high,low,close,volume,amount,source,quote_time) VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(instrument_id) DO UPDATE SET date=excluded.date,open=excluded.open,high=excluded.high,low=excluded.low,close=excluded.close,volume=excluded.volume,amount=excluded.amount,source=excluded.source,quote_time=excluded.quote_time,fetched_at=CURRENT_TIMESTAMP",
                    (i, day, r["open"], r["high"], r["low"], r["close"], r["volume"], r.get("amount"), src, r.get("time") or ""),
                )
            stamp = (r.get("time") or "")[11:16]
            return "盘中" + (" " + stamp if stamp else "") + " 现价 " + f"{r['close']:,.2f}" + "（" + src + "）"
        except Exception as e:
            errors.append(src + " · " + str(e))
    return "盘中报价失败：" + "；".join(errors)


EARLIEST = "1900-01-01"


def wanted(store, i, inst=None, old=None):
    """First date to request, and whether stored history starts later than that.

    An empty history_start asks for the earliest data a source has. After each full
    download the requested start is kept in meta, so a later, earlier start pulls once more.
    """
    inst = inst or store.inst(i)
    old = old if old is not None else store.state(i)
    floor = store.cfg["sync"]["history_start"] or EARLIEST
    start = max(floor, inst["list_date"] or floor)
    if not old.get("last_bar_date"):
        return start, False
    reached = store.one("SELECT value FROM meta WHERE key=?", ("history_from:" + i,))
    if reached:
        return start, reached["value"] > start
    return start, (old.get("first_bar_date") or start) > start


def sync(store, i, mode="incremental", source=None, fetcher=fetch, cutoff=None, live=False):
    msg = history(store, i, mode, source, fetcher, cutoff)
    if live:
        extra = quote_now(store, i, fetcher)
        if extra:
            msg += " · " + extra
    return msg


def history(store, i, mode, source, fetcher, cutoff):
    store.writeable()
    with store.jobs[i]:
        inst = store.inst(i)
        cfg = store.cfg
        s = cfg["sync"]
        old = store.state(i)
        end = cutoff or latest(i, cfg)
        last = old.get("last_bar_date")
        patched = store.patched(i)
        settled = store.settled(i) if last else None
        start, backfill = wanted(store, i, inst, old)
        if mode == "incremental" and not source and last and last >= end and not patched and not backfill:
            return "已是最新"
        before = store.frame(i)
        legacy = inst["primary_source"] in ("bridge", "历史样本")
        full = not last or mode == "full" or bool(source) or legacy or backfill
        begin = (
            start
            if full
            else min(
                [str(before.index[-min(len(before), s["overlap_days"])].date())]
                + patched[:1]
            )
        )
        failures = []
        reason = (
            "数据源切换" if source else "补齐早期历史" if backfill and mode != "full"
            else "强制全量" if last else "首次下载"
        )
        selected = source or (None if legacy else inst["primary_source"])
        for src in sources(cfg, inst, selected):
            try:
                result = fetcher(store, src, i, "history", begin, end)
                rows = result["rows"]
                info = result.get("profile", {})
                factors = None
                if not rows or rows[-1]["date"] > end:
                    raise ValueError("无可写入的已收盘行情")
                if settled and rows[-1]["date"] < settled:
                    raise ValueError("来源返回的历史末日早于库内数据")
                if not full:
                    overlap = [
                        (r, before.loc[r["date"]])
                        for r in rows
                        if pd.Timestamp(r["date"]) in before.index
                        and r["date"] not in patched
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
                if settled and full and (not rows or rows[-1]["date"] < settled):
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
                if full:
                    with store.transaction() as db:
                        db.execute(
                            "INSERT OR REPLACE INTO meta VALUES(?,?)", ("history_from:" + i, start)
                        )
                break
            except Exception as e:
                failures.append(src + " · " + str(e))
        else:
            msg = "；".join(failures) or "未启用数据源"
            if last:
                return "离线数据 · " + fill(
                    store, i, inst["primary_source"] or "主源", end, fetcher, "主源失败：" + msg, "离线"
                )
            state = "失败"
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
        if rows[-1]["date"] < end:
            return fill(store, i, src, end, fetcher)
        return "已更新至 " + rows[-1]["date"]
