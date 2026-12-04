import sys
import pandas as pd
from engine.config import ROOT

sys.path.insert(0, str(ROOT / "vendor" / "chanpy"))
from Chan import CChan
from ChanConfig import CChanConfig
from Common.CEnum import KL_TYPE
from DataAPI.MemoryAPI import frame
from engine.analysis import (
    res,
    status,
    layer,
    level,
    line,
    check,
    metric,
    iso,
    fmt,
    event,
)


CHAN_FLOOR = pd.Timestamp("1980-01-01")
# Workspace keys handed to CChanConfig; the rest of chan.py keeps its upstream defaults.
CHAN_KEYS = ("bi_strict", "bs_type", "print_warning", "trigger_step", "divergence_rate", "macd_algo")


def chan(d, tf, p):
    r = res("chan_" + tf.lower(), tf)
    r["params"] = p
    if d.empty:
        return r
    cfg = {k: p[k] for k in CHAN_KEYS}
    if tf == "D":
        d = d.tail(p["daily_window"])
    # chan.py requires every bar to be later than its fixed 1980-01-01 sentinel.
    d = d.loc[d.index > CHAN_FLOOR]
    if d.empty:
        return r
    lv = KL_TYPE.K_DAY if tf == "D" else KL_TYPE.K_WEEK
    token = frame.set(d)
    try:
        engine = CChan(
            code="MEMORY",
            data_src="custom:MemoryAPI.MemoryAPI",
            lv_list=[lv],
            config=CChanConfig(cfg),
        )
    finally:
        frame.reset(token)
    kl = engine[0]

    def dt(k):
        return k.time.toDateStr("-")

    for key, name, items in [("bi", "笔", kl.bi_list), ("seg", "线段", kl.seg_list)]:
        layer(
            r,
            key,
            name,
            "polyline",
            [
                dict(
                    t1=dt(i.get_begin_klu()),
                    t2=dt(i.get_end_klu()),
                    low=i.get_begin_val(),
                    high=i.get_end_val(),
                    dashed=not i.is_sure,
                    direction="up" if i.is_up() else "down",
                )
                for i in items
            ],
            width=1.2 if key == "bi" else 2.7,
        )
    boxes = [
        dict(
            t1=dt(z.begin),
            t2=dt(z.end),
            low=z.low,
            high=z.high,
            peak_low=z.peak_low,
            peak_high=z.peak_high,
            direction="up" if z.begin_bi.is_up() else "down",
            dashed=not z.is_sure,
        )
        for z in kl.zs_list
    ]
    points = sorted(
        [
            dict(
                time=dt(b.klu),
                value=b.klu.low if b.is_buy else b.klu.high,
                text="/".join(v.value + ("买" if b.is_buy else "卖") for v in b.type)
                + ("" if b.bi.is_sure else "?"),
                buy=b.is_buy,
                dashed=not b.bi.is_sure,
            )
            for b in kl.bs_point_lst.bsp_iter()
        ],
        key=lambda a: a["time"],
    )
    layer(r, "zs", "中枢", "box", boxes)
    layer(r, "bsp", "结构标记", "marker", points)
    r["points"] = points
    units = [u for k in kl.lst for u in k.lst]
    for k, label in [("macd", "MACD"), ("DIF", "DIF"), ("DEA", "DEA")]:
        series = pd.Series([getattr(u.macd, k) for u in units], index=d.index)
        line(r, k, label, series, "sub1", "histogram" if k == "macd" else "line")
    c = d.close.iloc[-1]
    pos = "尚无中枢"
    form = "盘整" if boxes else "结构形成中"
    if boxes:
        z = boxes[-1]
        pos = (
            "中枢上方" if c > z["high"] else "中枢下方" if c < z["low"] else "中枢内部"
        )
        if len(boxes) > 1 and boxes[-2]["direction"] == z["direction"]:
            old = boxes[-2]
            if z["low"] > old["high"]:
                form = "上行趋势"
            if z["high"] < old["low"]:
                form = "下行趋势"
        for field, label in [("low", "下沿"), ("high", "上沿")]:
            level(r, ("日线" if tf == "D" else "周线") + "中枢" + label, z[field])
        check(
            r,
            "zs",
            "收盘处于中枢上方",
            c > z["high"],
            fmt(c),
            fmt(z["high"]),
            "最近中枢区间 "
            + fmt(z["low"])
            + "–"
            + fmt(z["high"])
            + ("（未确认）" if z["dashed"] else "（已确认）"),
            ["zs"],
        )
    recent = p["recent_daily"] if tf == "D" else p["recent_weekly"]
    latest = next(
        (
            x
            for x in reversed(points)
            if x["time"] >= iso(d.index[-min(len(d), recent)])
        ),
        None,
    )
    r["latest_point"] = latest
    tone = "neutral"
    if latest:
        if latest["buy"] and pos == "中枢上方" and not latest["dashed"]:
            tone = "positive"
        if not latest["buy"] and pos == "中枢下方":
            tone = "caution" if latest["dashed"] else "negative"
    bi = list(kl.bi_list)
    pen = (
        ("向上" if bi[-1].is_up() else "向下")
        + ("（已确认）" if bi[-1].is_sure else "（未确认）")
        if bi
        else "待形成"
    )
    signal = latest["text"] if latest else "无近期标记"
    status(r, "chan", pos, tone, f"{form} · 当前笔{pen} · {signal}")
    for key, name, v in [
        ("bi", "笔", len(bi)),
        ("seg", "线段", len(list(kl.seg_list))),
        ("zs", "中枢", len(boxes)),
    ]:
        metric(r, key, name, v)
    r["notes"] = ["虚线与问号表示未确认结构。"]
    return r


def point_changes(old, new, asof):
    def keyed(p):
        return {(v["time"], v["text"].rstrip("?")): v for v in p}

    a, b = keyed(old), keyed(new)
    out = []
    for keys, kind, label in [
        (b.keys() - a.keys(), "bsp_new", "新出现"),
        (a.keys() - b.keys(), "bsp_lost", "已消失"),
    ]:
        for dt, name in sorted(keys):
            out.append(
                event(
                    asof,
                    kind,
                    label + " " + name,
                    "caution" if kind == "bsp_lost" else "neutral",
                    "结构日期 " + dt,
                )
            )
    return out
