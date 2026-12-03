"""Scenario view. Regroups existing rule states and price levels by position action.

Pure function: reads results already computed by engine.studies and adds no new
indicator. Labels describe states and prices; they are not trade instructions.
"""

from engine.analysis import fmt

TRIGGERS = {"breakout", "rs_high", "retest", "template_ok", "mrs_up", "cross"}


def _metric(r, key):
    for m in (r or {}).get("metrics", []):
        if m["key"] == key:
            return m["value"]
    return None


def _check(r, key):
    for c in (r or {}).get("checks", []):
        if c["key"] == key:
            return c["passed"]
    return None


def _now(r):
    s = (r or {}).get("stage_now") or {}
    return s.get("active"), s.get("candidate")


def _pct(price, close):
    return None if price is None or not close else (price / close - 1) * 100


def _ladder(by, close):
    if not close:
        return [], []
    rows = by.get("levels", {}).get("levels", [])
    below = sorted((v for v in rows if v["price"] < close), key=lambda v: -v["price"])
    above = sorted((v for v in rows if v["price"] > close), key=lambda v: v["price"])
    return below, above


def _from_ladder(v, role, label, note):
    return dict(
        role=role,
        label=label,
        name=v["label"],
        price=v["price"],
        distance=v["distance"],
        method=v["source"].split(" / ")[0] if v.get("source") else "levels",
        note=note,
    )


def _level(role, label, name, price, close, method, note):
    return dict(role=role, label=label, name=name, price=price,
                distance=_pct(price, close), method=method, note=note)


def _item(key, label, state, detail, method):
    return dict(key=key, label=label, detail=detail, method=method, **state)


def _require(checks):
    known = [c for c in checks if c["passed"] is not None]
    if not known:
        return dict(label="资料不足", tone="neutral")
    n = sum(1 for c in known if c["passed"])
    total = len(checks)
    if n == total:
        return dict(label="条件齐备", tone="positive")
    if n == total - 1:
        return dict(label="差 1 项", tone="neutral")
    return dict(label=f"{n}/{total} 项具备", tone="caution")


def _warn(checks, p):
    known = [c for c in checks if c["hit"] is not None]
    if not known:
        return dict(label="资料不足", tone="neutral")
    n = sum(1 for c in known if c["hit"])
    if n == 0:
        return dict(label="无警示", tone="positive")
    return dict(label=f"{n} 项警示", tone="negative" if n >= p["warn_many"] else "caution")


def playbook(by, close, env, p):
    stage = by.get("stage", {})
    trend = by.get("trend_template", {})
    avwap = by.get("avwap", {})
    active, candidate = _now(stage)
    e_active, e_candidate = _now(env)
    score = _metric(trend, "score")
    mrs = _metric(stage, "mrs")
    sma = _metric(trend, "ma_fast")
    earn = _metric(avwap, "earn")
    earn_pct = _metric(avwap, "earn_pct")
    below, above = _ladder(by, close)
    s1 = below[0] if below else None
    s2 = below[1] if len(below) > 1 else None
    r1 = above[0] if above else None
    stage_label = stage.get("status", {}).get("label") or "—"
    env_label = (env or {}).get("status", {}).get("label") or "—"
    tmin = p["template_min"]

    def yes(value):
        return dict(passed=value)

    def hit(value):
        return dict(hit=value)

    stage2 = None if active is None else (active == 2 and candidate == 2)
    template_ok = None if score is None else score >= tmin
    rs_pos = None if mrs is None else mrs > 0
    env_ok = None if e_active is None else (e_active != 4 and e_candidate != 4)
    chan_points = {
        k: by.get(k, {}).get("latest_point") for k in ("chan_d", "chan_w")
    }
    daily = chan_points["chan_d"]
    sells = [
        (k, v) for k, v in chan_points.items() if v and not v.get("buy")
    ]

    # 建仓：尚未持有。
    entry_checks = [
        _item("stage", "周线第 2 阶段（已确认）", yes(stage2), stage_label, "stage"),
        _item("template", f"趋势模板 ≥ {tmin}/8", yes(template_ok),
              "—" if score is None else f"{int(score)}/8", "trend_template"),
        _item("rs", "相对强度为正", yes(rs_pos), "MRS " + fmt(mrs), "stage"),
        _item("env", "基准不在第 4 阶段", yes(env_ok), env_label, "environment"),
        _item("risk", f"距下方支撑 ≤ {fmt(p['risk_max_pct'])}%",
              yes(None if s1 is None else -s1["distance"] <= p["risk_max_pct"]),
              "下方无参照价位" if s1 is None
              else f"{s1['label']} {fmt(s1['price'])}（{fmt(s1['distance'])}%）", "levels"),
        _item("chan", "缠论日线近期无卖点",
              yes(None if close is None or "chan_d" not in by else not (daily and not daily.get("buy"))),
              daily["text"] + " · " + daily["time"] if daily else "近期无结构标记", "chan_d"),
    ]
    entry_levels = []
    if r1:
        entry_levels.append(_from_ladder(r1, "breakout", "突破参照", "收盘站上此位为突破"))
    if s1:
        entry_levels.append(_from_ladder(s1, "support", "回踩参照 · 失效价", "回踩至此附近为参照；收盘跌破即失效"))
    if s2:
        entry_levels.append(_from_ladder(s2, "support2", "次级支撑", "失效价下方的下一参照"))

    # 加仓：已持有且在上升结构中。
    triggers = [
        e for k, r in by.items() if k not in ("summary", "levels")
        for e in r.get("events", [])
        if e.get("tone") == "positive" and e.get("type") in TRIGGERS
    ]
    if daily and daily.get("buy") and not daily.get("dashed"):
        triggers.append(dict(label="缠论日线 " + daily["text"], date=daily["time"]))
    extended = None if not sma or not close else (close / sma - 1) * 100
    add_checks = [
        _item("stage", "周线第 2 阶段（已确认）", yes(stage2), stage_label, "stage"),
        _item("avwap", "收盘在最近财报 AVWAP 上方", yes(None if earn_pct is None else earn_pct > 0),
              "—" if earn is None else f"{fmt(earn)}（偏离 {fmt(earn_pct)}%）", "avwap"),
        _item("template", f"趋势模板 ≥ {tmin}/8", yes(template_ok),
              "—" if score is None else f"{int(score)}/8", "trend_template"),
        _item("extended", f"距 SMA50 ≤ {fmt(p['extended_pct'])}%",
              yes(None if extended is None else extended <= p["extended_pct"]),
              "—" if extended is None else f"SMA50 {fmt(sma)}（收盘偏离 {fmt(extended)}%）", "trend_template"),
        _item("trigger", "近期出现加仓触发",
              yes(None if close is None else bool(triggers)),
              "、".join(dict.fromkeys(t["label"] for t in triggers)) or "近期无突破、回踩收回或买点",
              "levels"),
    ]
    pull = [
        (price, name, method)
        for price, name, method in [(earn, "最近财报 AVWAP", "avwap"), (sma, "SMA50", "trend_template")]
        if price is not None and close and price < close
    ]
    add_levels = []
    if r1:
        add_levels.append(_from_ladder(r1, "breakout", "突破加仓参照", "收盘站上此位为突破"))
    if pull:
        price, name, method = max(pull)
        add_levels.append(_level("pullback", "回踩加仓参照", name, price, close, method, "回踩至此附近并收回为参照"))
    if s1:
        add_levels.append(_from_ladder(s1, "defend", "加仓后防守位", "收盘跌破即加仓依据失效"))

    # 减仓 / 风控：已持有。
    sell_text = "、".join(
        ("日线 " if k == "chan_d" else "周线 ") + v["text"] + " · " + v["time"] for k, v in sells
    )
    reduce_checks = [
        _item("stage", "周线阶段转为 3 或 4",
              hit(None if active is None else (active in (3, 4) or candidate in (3, 4))), stage_label, "stage"),
        _item("sma50", "收盘跌破 SMA50", hit(None if _check(trend, "5") is None else not _check(trend, "5")),
              "—" if sma is None else f"SMA50 {fmt(sma)}", "trend_template"),
        _item("avwap", "收盘跌破最近财报 AVWAP", hit(None if earn_pct is None else earn_pct < 0),
              "—" if earn is None else f"{fmt(earn)}（偏离 {fmt(earn_pct)}%）", "avwap"),
        _item("template", f"趋势模板低于 {p['template_weak']}/8",
              hit(None if score is None else score < p["template_weak"]),
              "—" if score is None else f"{int(score)}/8", "trend_template"),
        _item("rs", "相对强度转负", hit(None if mrs is None else mrs < 0), "MRS " + fmt(mrs), "stage"),
        _item("chan", "缠论近期出现卖点",
              hit(None if close is None or "chan_d" not in by else bool(sells)), sell_text or "近期无卖点",
              sells[0][0] if sells else "chan_d"),
        _item("env", "基准处于第 4 阶段",
              hit(None if e_active is None else (e_active == 4 or e_candidate == 4)), env_label, "environment"),
    ]
    reduce_levels = []
    if s1:
        reduce_levels.append(_from_ladder(s1, "line1", "第一道防线", "收盘跌破后看第二道防线"))
    ma = next((v for v in stage.get("levels", []) if v["label"].startswith("MA")), None)
    if ma:
        reduce_levels.append(_level(
            "line2", "第二道防线", ma["label"], ma["price"], close, "stage",
            "周收盘已在此线下方" if close and ma["price"] >= close else "周收盘跌破对应阶段 2 结束的条件"))
    if r1:
        reduce_levels.append(_from_ladder(r1, "overhead", "上方压力", "反弹至此为上方参照"))

    return dict(
        as_of=by.get("summary", {}).get("as_of", ""),
        close=close,
        scenarios=[
            dict(key="entry", title="建仓", scope="尚未持有", mode="require",
                 verdict=_require(entry_checks), checks=entry_checks, levels=entry_levels),
            dict(key="add", title="加仓", scope="已持有、处于上升结构", mode="require",
                 verdict=_require(add_checks), checks=add_checks, levels=add_levels),
            dict(key="reduce", title="减仓 / 风控", scope="已持有", mode="warn",
                 verdict=_warn(reduce_checks, p), checks=reduce_checks, levels=reduce_levels),
        ],
    )
