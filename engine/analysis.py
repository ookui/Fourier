"""Pure price and volume studies. All inputs end at the decision date."""

import numpy as np
import pandas as pd


def iso(t):
    return str(t)[:10]


def fmt(v):
    if v is None or pd.isna(v):
        return "—"
    return f"{v:,.2f}"


def res(method, tf="D"):
    return dict(
        method=method,
        timeframe=tf,
        status=dict(code="empty", label="历史不足", tone="neutral"),
        headline="等待足够的已收盘行情",
        metrics=[],
        checks=[],
        events=[],
        levels=[],
        layers=[],
        params={},
        notes=[],
    )


def status(r, code, label, tone, headline):
    r.update(status=dict(code=code, label=label, tone=tone), headline=headline)


def metric(r, k, label, v, unit=""):
    r["metrics"].append(
        dict(
            key=k,
            label=label,
            value=None if pd.isna(v) else float(v),
            unit=unit,
            fmt="0.00",
        )
    )


def check(r, k, label, passed, actual, threshold, explain, targets=()):
    r["checks"].append(
        dict(
            key=k,
            label=label,
            passed=None if passed is None else bool(passed),
            actual=actual,
            threshold=threshold,
            explain=explain,
            targets=list(targets),
        )
    )


def event(date, kind, label, tone, detail=""):
    return dict(date=iso(date), type=kind, label=label, tone=tone, detail=detail)


def level(r, label, v):
    if pd.notna(v):
        r["levels"].append(
            dict(price=float(v), label=label, source=r["method"], kind="reference")
        )


def layer(r, key, label, typ, data, pane="main", **style):
    r["layers"].append(
        dict(id=key, type=typ, label=label, pane=pane, data=data, style=style)
    )


def line(r, key, label, series, pane="main", typ="line", **style):
    s = series.dropna()
    layer(
        r,
        key,
        label,
        typ,
        [
            dict(time=t, value=float(x))
            for t, x in zip(s.index.strftime("%Y-%m-%d"), s.to_numpy())
        ],
        pane,
        **style,
    )


def hline(r, k, name, v, pane="main"):
    if pd.notna(v):
        layer(r, k, name, "hline", [dict(value=float(v))], pane)


def zones(index, values):
    runs = []
    start = 0
    for i in range(1, len(values) + 1):
        if i == len(values) or values[i] != values[start]:
            if values[start]:
                runs.append(
                    dict(
                        t1=iso(index[start]),
                        t2=iso(index[i - 1]),
                        group=int(values[start]),
                    )
                )
            start = i
    return runs


def adjust(d):
    q = d.copy()
    if len(q):
        # Preserve the quoted raw tick in SQLite; enclose the body in the analysis candle.
        q["high"] = q[["high", "open", "close"]].max(axis=1)
        q["low"] = q[["low", "open", "close"]].min(axis=1)
        ratio = q.factor / q.factor.iloc[-1]
        cols = ["open", "high", "low", "close"]
        q[cols] = q[cols].mul(ratio, axis=0)
        q["volume"] = q.volume / ratio
    return q


def weekly(d):
    if d.empty:
        return d.copy()
    w = (
        d.assign(session=d.index)
        .resample("W-FRI")
        .agg(
            dict(
                open="first",
                high="max",
                low="min",
                close="last",
                volume="sum",
                session="last",
            )
        )
        .dropna()
    )
    return w.set_index("session")


def mansfield(w, b, n):
    rs = (
        w.close / b.close.reindex(w.index, method="ffill")
        if len(b)
        else w.close * np.nan
    )
    return rs, (rs / rs.rolling(n).mean() - 1) * 100


def stage(w, b, p, partial):
    r = res("stage", "W")
    r["_history"] = []
    r["params"] = p
    if w.empty:
        return r
    c = w.close
    ma = c.rolling(p["ma_weeks"]).mean()
    short = c.rolling(p["short_weeks"]).mean()
    lag = p["slope_lookback"]
    slope = (ma / ma.shift(lag) - 1) * 100 / lag
    rs, m = mansfield(w, b, p["rs_ma_weeks"])
    vol = w.volume / w.volume.shift().rolling(p["volume_weeks"]).mean().replace(
        0, np.nan
    )
    codes = []
    active = candidate = streak = duration = 0
    prev = 0
    events = []
    recent_break = None
    tones = ["neutral", "neutral", "positive", "caution", "negative"]
    names = ["待确认", "筑底", "上涨", "做顶", "下跌"]
    for i, (t, s, v, avg) in enumerate(zip(w.index, slope, c, ma)):
        if pd.isna(s):
            codes.append(0)
            continue
        raw = (
            (2 if v > avg else 3)
            if s > p["slope_flat_pct"]
            else (4 if v < avg else 1)
            if s < -p["slope_flat_pct"]
            else (3 if prev in (2, 3) else 1)
        )
        closed = not (partial and i == len(c) - 1)
        if raw != candidate:
            candidate = raw
            streak = 0
        if closed:
            streak += 1
            prev = raw
        if closed and raw != active and streak >= p["confirm_weeks"]:
            events.append(
                event(t, "stage_change", f"阶段 {active or '—'}→{raw}", tones[raw])
            )
            active = raw
            duration = 0
            if raw == 2:
                recent_break = vol.iloc[i]
                if recent_break >= p["breakout_vol_ratio"]:
                    events.append(
                        event(
                            t,
                            "breakout",
                            "放量突破",
                            "positive",
                            fmt(recent_break) + " 倍",
                        )
                    )
        if closed and active:
            duration += 1
        codes.append(active)
    for k, n, series in [
        ("short", p["short_weeks"], short),
        ("ma", p["ma_weeks"], ma),
        ("long", p["long_weeks"], c.rolling(p["long_weeks"]).mean()),
    ]:
        line(r, k, f"MA{n}", series)
    if not candidate:
        return r
    r["stage_now"] = dict(active=active, candidate=candidate)
    mismatch = active != candidate
    label = (
        f"疑似进入第 {candidate} 阶段"
        if mismatch
        else f"第 {active} 阶段 · {names[active]}"
    )
    tone = "caution" if mismatch else tones[active]
    status(
        r,
        f"stage{active}",
        label,
        tone,
        f"{'已确认 ' + str(duration) + ' 周' if active else '等待周收盘确认'}，收盘偏离 {p['ma_weeks']} 周线 {fmt((c.iloc[-1] / ma.iloc[-1] - 1) * 100)}%。",
    )
    metric(r, "mrs", "Mansfield RS", m.iloc[-1])
    metric(r, "slope", "均线斜率", slope.iloc[-1], "%/周")
    metric(r, "weeks", "阶段持续", duration, "周")
    metric(r, "mrs_change", "MRS 变化", m.diff(p["rs_change_weeks"]).iloc[-1], "点")
    check(
        r,
        "position",
        "价格在均线上方",
        c.iloc[-1] > ma.iloc[-1],
        fmt(c.iloc[-1]) + " / " + fmt(ma.iloc[-1]),
        ">",
        "比较周收盘与长期均线。",
        ["ma"],
    )
    check(
        r,
        "slope",
        "均线向上",
        slope.iloc[-1] > p["slope_flat_pct"],
        fmt(slope.iloc[-1]),
        "> " + str(p["slope_flat_pct"]) + "%/周",
        "按回看期折算为每周变化。",
        ["ma"],
    )
    check(
        r,
        "confirm",
        "连续周收盘确认",
        not mismatch,
        str(streak),
        str(p["confirm_weeks"]) + " 周",
        "本周未完成时不累计确认周数。",
        ["stage_zones"],
    )
    check(
        r,
        "rs",
        "相对强度为正",
        None if pd.isna(m.iloc[-1]) else m.iloc[-1] > 0,
        fmt(m.iloc[-1]),
        "> 0",
        "相对基准比值与其历史均值比较。",
        ["mrs"],
    )
    if active == 2 and recent_break is not None:
        check(
            r,
            "volume",
            "进入阶段时放量",
            recent_break >= p["breakout_vol_ratio"],
            fmt(recent_break),
            str(p["breakout_vol_ratio"]) + " 倍",
            "确认周成交量与此前平均量之比。",
        )
    high = rs.shift().rolling(max(1, p["rs_ma_weeks"] - 1)).max()
    for i in range(max(1, len(c) - p["event_weeks"]), len(c)):
        if m.iloc[i] > 0 >= m.iloc[i - 1]:
            events.append(event(c.index[i], "mrs_up", "MRS 上穿 0", "positive"))
        if m.iloc[i] < 0 <= m.iloc[i - 1]:
            events.append(event(c.index[i], "mrs_down", "MRS 下穿 0", "caution"))
        if rs.iloc[i] > high.iloc[i]:
            events.append(event(c.index[i], "rs_high", "RS 创窗口新高", "positive"))
    r["_history"] = events
    r["events"] = [
        e for e in events if e["date"] >= iso(c.index[-min(len(c), p["event_weeks"])])
    ]
    layer(r, "stage_zones", "阶段区间", "bgzone", zones(w.index, codes))
    layer(
        r,
        "changes",
        "阶段切换",
        "marker",
        [
            dict(time=e["date"], text=e["label"], value=float(c.loc[e["date"]]))
            for e in events
            if e["type"] == "stage_change"
        ],
    )
    line(r, "mrs", "Mansfield RS", m, "sub1")
    hline(r, "zero", "零轴", 0, "sub1")
    line(r, "rs", "相对强度比值", rs, "sub2", hidden=True)
    level(r, f"MA{p['ma_weeks']} 周", ma.iloc[-1])
    level(r, f"MA{p['short_weeks']} 周", short.iloc[-1])
    r["notes"] = ["相对强度以指定基准指数计算。"]
    return r


def trend(d, m, p):
    r = res("trend_template")
    r["params"] = p
    if d.empty:
        return r
    c = d.close
    a, b, z = [c.rolling(p[key]).mean() for key in ("fast", "mid", "slow")]
    lo = d.low.rolling(p["year"]).min()
    hi = d.high.rolling(p["year"]).max()
    prior = z.shift(p["rising_days"])
    fs, ms, ss = [f"SMA{p[k]}" for k in ("fast", "mid", "slow")]
    rules = [
        (
            f"收盘高于 {ms} 与 {ss}",
            c,
            pd.concat([b, z], axis=1).max(axis=1, skipna=False),
            ">",
            ["mid", "slow"],
        ),
        (f"{ms} 高于 {ss}", b, z, ">", ["mid", "slow"]),
        (f"{ss} 较前月上行", z, prior, ">", ["slow"]),
        (
            f"{fs} 高于两条长均线",
            a,
            pd.concat([b, z], axis=1).max(axis=1, skipna=False),
            ">",
            ["fast", "mid", "slow"],
        ),
        (f"收盘高于 {fs}", c, a, ">", ["fast"]),
        ("收盘较年内低点抬升", c, lo * p["low_multiple"], "≥", ["low_gate"]),
        ("收盘接近年内高点", c, hi * p["high_multiple"], "≥", ["high_gate"]),
        ("Mansfield RS 为正", m, m * 0, ">", []),
    ]
    passed = []
    valid = []
    for i, (name, x, y, op, targets) in enumerate(rules):
        ok = x >= y if op == "≥" else x > y
        known = x.notna() & y.notna()
        passed.append(ok)
        valid.append(known)
        check(
            r,
            str(i + 1),
            name,
            bool(ok.iloc[-1]) if known.iloc[-1] else None,
            fmt(x.iloc[-1]),
            op + " " + fmt(y.iloc[-1]),
            "阈值取同一交易日的前复权数据。"
            if i != 7
            else "以相对基准的 MRS 代替全市场排名。",
            targets,
        )
    score = sum(s.astype(int) for s in passed)
    n = int(score.iloc[-1])
    known = sum(bool(x.iloc[-1]) for x in valid)
    tone = (
        "negative"
        if valid[0].iloc[-1] and not passed[0].iloc[-1]
        else "positive"
        if n == 8
        else "neutral"
        if n >= p["neutral_score"]
        else "caution"
    )
    status(
        r,
        "score" + str(n),
        f"{n}/8 条成立",
        tone,
        f"已判断 {known} 条规则，{n} 条成立。",
    )
    metric(r, "score", "模板得分", n, "/8")
    metric(r, "high_gap", "距年内高点", (c.iloc[-1] / hi.iloc[-1] - 1) * 100, "%")
    metric(r, "ma_fast", fs, a.iloc[-1])
    for key, name, s in [("fast", fs, a), ("mid", ms, b), ("slow", ss, z)]:
        line(r, key, name, s)
    for key, name, s in [
        ("year_high", "52 周高点", hi),
        ("year_low", "52 周低点", lo),
        ("low_gate", "低点 × " + str(p["low_multiple"]), lo * p["low_multiple"]),
        ("high_gate", "高点 × " + str(p["high_multiple"]), hi * p["high_multiple"]),
    ]:
        hline(r, key, name, s.iloc[-1])
    for name, s in [(fs, a), (ss, z), ("52 周高点", hi), ("52 周低点", lo)]:
        level(r, name, s.iloc[-1])
    layer(
        r,
        "full",
        "模板成立区间",
        "bgzone",
        zones(c.index, (score == 8).astype(int).tolist()),
    )
    for t in score.index[(score == 8) & (score.shift() < 8)]:
        r["events"].append(event(t, "template_ok", "模板成立", "positive"))
    for t in score.index[(score <= p["neutral_score"]) & (score.shift() == 8)]:
        r["events"].append(event(t, "template_lost", "模板破坏", "negative"))
    r["notes"] = ["原版第八条使用全市场 RS 排名 ≥ 70。本平台以 Mansfield RS > 0 替代。"]
    return r


def reaction(d, announce, timing):
    i = int(d.index.searchsorted(pd.Timestamp(announce)))
    exact = i < len(d) and d.index[i] == pd.Timestamp(announce)
    if timing == "amc" and exact:
        i += 1
    if i >= len(d):
        return None, "等待反应日收盘"
    if timing != "unknown" or not exact:
        return d.index[i], {
            "amc": "盘后公告后的首个交易日",
            "bmo": "盘前公告后的首个交易日",
        }.get(timing, "休市日公告后的首个交易日")
    if i + 1 >= len(d):
        return None, "等待下一交易日比较跳空"
    if i == 0:
        return None, "缺少公告前收盘"
    gap = abs(d.open / d.close.shift() - 1).iloc[i : i + 2]
    return gap.idxmax(), "公告日与次日绝对跳空 " + fmt(
        gap.iloc[0] * 100
    ) + "% / " + fmt(gap.iloc[1] * 100) + "%，取较大者"


def avwap_curve(d):
    tp = (d.high + d.low + d.close) / 3
    v = d.volume
    cum = v.cumsum().replace(0, np.nan)
    m = (tp * v).cumsum() / cum
    return m, ((tp * tp * v).cumsum() / cum - m * m).clip(lower=0).pow(0.5)


def avwap(d, earnings, anchors, list_date, p):
    r = res("avwap")
    r["params"] = p
    if d.empty:
        return r
    y = d.iloc[-p["year"] :]
    end = d.index[-1]
    items = []
    dates = set()
    for e in sorted(earnings, key=lambda a: a["announce_date"], reverse=True):
        if e["announce_date"] > iso(end) or e["announce_date"] < iso(d.index[0]):
            continue
        t, why = reaction(d, e["announce_date"], e["timing"])
        if t is None or t in dates:
            continue
        k = "earn" if not dates else "prev"
        items.append((k, "最近财报" if not dates else "上次财报", t))
        dates.add(t)
        check(
            r,
            k,
            "财报反应日 · " + e["announce_date"],
            True,
            iso(t),
            e["timing"],
            why,
            [k],
        )
        if len(dates) == 2:
            break
    items += [
        ("high", "52 周高点", y.high.idxmax()),
        ("low", "52 周低点", y.low.idxmin()),
        ("year", "年初", d.loc[str(end.year) :].index[0]),
    ]
    if list_date and pd.Timestamp(list_date) in d.index:
        items.append(("ipo", "上市首日", pd.Timestamp(list_date)))
    items += [
        ("custom" + str(a["id"]), a["label"], pd.Timestamp(a["date"]))
        for a in anchors
        if a["date"] in d.index.strftime("%Y-%m-%d")
    ]
    if not dates:
        status(r, "noearn", "缺财报日期", "neutral", "可手工补充财报公告日及公告时段。")
    for k, name, t in items:
        sub = d.loc[t:]
        m, s = avwap_curve(sub)
        last = m.iloc[-1]
        if pd.isna(last):
            continue
        off = (d.close.iloc[-1] / last - 1) * 100
        metric(r, k, name + " AVWAP", last)
        metric(r, k + "_pct", name + "偏离", off, "%")
        metric(r, k + "_age", "距" + name, len(sub) - 1, "日")
        level(r, name + " AVWAP", last)
        hidden = k in ("prev", "ipo")
        line(r, k, name + " AVWAP", m, hidden=hidden)
        layer(
            r,
            k + "_anchor",
            name + "锚点",
            "vline",
            [dict(time=iso(t), text=name)],
            hidden=hidden,
        )
        for n in (1, 2):
            layer(
                r,
                k + "_sigma" + str(n),
                name + f" ±{n}σ",
                "band",
                [
                    dict(time=dt, low=float(l), high=float(h))
                    for dt, l, h in zip(
                        m.index.strftime("%Y-%m-%d"), m - n * s, m + n * s
                    )
                    if pd.notna(l)
                ],
                hidden=True,
            )
        if k == "earn":
            label = (
                "测试中"
                if abs(off) <= p["test_pct"]
                else "财报锚上方"
                if off > 0
                else "财报锚下方"
            )
            status(
                r,
                k,
                label,
                "neutral"
                if abs(off) <= p["test_pct"]
                else "positive"
                if off > 0
                else "negative",
                f"自 {iso(t)} 财报反应日起，加权成本 {fmt(last)}，收盘偏离 {fmt(off)}%。",
            )
        if k in ("earn", "high"):
            diff = sub.close - m
            for idx in range(max(1, len(sub) - p["event_days"]), len(sub)):
                a, b = diff.iloc[idx - 1 : idx + 1]
                if b > 0 >= a or b < 0 <= a:
                    r["events"].append(
                        event(
                            sub.index[idx],
                            "cross",
                            name + "锚" + ("上穿" if b > 0 else "下穿"),
                            "positive" if b > 0 else "caution",
                        )
                    )
                if (
                    abs(sub.low.iloc[idx] / m.iloc[idx] - 1) * 100 <= p["test_pct"]
                    and b > 0
                ):
                    r["events"].append(
                        event(sub.index[idx], "retest", name + "锚回踩收回", "positive")
                    )
    return r


def profile(d, p):
    r = res("volume_profile")
    r["params"] = p
    if d.empty:
        return r
    y = d.loc[p["anchor"] :] if p.get("anchor") else d.tail(p["window"])
    if y.empty:
        return r
    low, high = float(y.low.min()), float(y.high.max())
    n = p["bins"]
    v = np.zeros(n)
    edges = np.linspace(low, high, n + 1)
    centers = (edges[:-1] + edges[1:]) / 2
    for l, h, q in zip(y.low, y.high, y.volume):
        if h == l:
            v[min(n - 1, max(0, np.searchsorted(edges, h, side="right") - 1))] += q
        else:
            v += (
                np.maximum(0, np.minimum(h, edges[1:]) - np.maximum(l, edges[:-1]))
                / (h - l)
                * q
            )
    if v.sum() == 0:
        r["headline"] = "区间内缺少成交量"
        return r
    poc = int(v.argmax())
    a = b = poc
    total = v[poc]
    while total < v.sum() * p["value_area"] and (a or b < n - 1):
        if b < n - 1 and (not a or v[b + 1] > v[a - 1]):
            b += 1
            total += v[b]
        else:
            a -= 1
            total += v[a]
    val, vah = edges[a], edges[b + 1]
    c = y.close.iloc[-1]
    label = "上方" if c > vah else "下方" if c < val else "内部"
    status(
        r,
        "area" + label,
        "价值区" + label,
        "neutral",
        f"{len(y)} 个交易日中，主要成交区间 {fmt(val)}–{fmt(vah)}。",
    )
    for key, value in [("POC", centers[poc]), ("VAH", vah), ("VAL", val)]:
        level(r, key, value)
        metric(r, key, key, value)
        hline(r, key, key, value)
    for high_node, key in [(True, "HVN"), (False, "LVN")]:
        candidates = [
            i
            for i in range(n)
            if (i == 0 or (v[i] >= v[i - 1] if high_node else v[i] <= v[i - 1]))
            and (i == n - 1 or (v[i] > v[i + 1] if high_node else v[i] < v[i + 1]))
        ]
        for j, i in enumerate(
            sorted(candidates, key=lambda i: v[i], reverse=high_node)[: p["nodes"]]
        ):
            metric(r, key + str(j), key + str(j + 1), centers[i])
            if high_node:
                level(r, key + str(j + 1), centers[i])
    check(
        r,
        "area",
        "收盘处于价值区",
        val <= c <= vah,
        fmt(c),
        fmt(val) + "–" + fmt(vah),
        "从最大成交量档向相邻成交量较大的一侧扩展。",
        ["area", "VAH", "VAL"],
    )
    layer(
        r,
        "distribution",
        "分价成交量",
        "hprofile",
        [
            dict(low=float(l), high=float(h), value=float(q))
            for l, h, q in zip(edges[:-1], edges[1:], v)
        ],
    )
    layer(
        r,
        "area",
        "价值区",
        "box",
        [
            dict(
                t1=iso(y.index[0]), t2=iso(y.index[-1]), low=float(val), high=float(vah)
            )
        ],
    )
    return r
