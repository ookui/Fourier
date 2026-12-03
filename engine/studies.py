import pandas as pd
import numpy as np
from engine.analysis import *
from engine.structure import chan
from engine.playbook import playbook

ORDER = [
    "summary",
    "stage",
    "trend_template",
    "avwap",
    "volume_profile",
    "chan_d",
    "chan_w",
    "levels",
]
TITLES = dict(
    zip(
        ORDER,
        [
            "综合摘要",
            "阶段与相对强度",
            "趋势模板",
            "锚定 VWAP",
            "成交量分布",
            "缠论 · 日线",
            "缠论 · 周线",
            "关键价位梯",
        ],
    )
)
TITLES["environment"] = "市场环境"


def run(
    raw, bench, cfg, earnings=(), anchors=(), list_date=None, as_of=None, partial=False
):
    if as_of:
        raw = raw.loc[:as_of]
        bench = bench.loc[:as_of]
    if len(raw):
        bench = bench.loc[: raw.index[-1]]
    d = adjust(raw)
    b = adjust(bench)
    w = weekly(d)
    # Forward-fill on asset sessions first, including cross-market holiday weeks.
    aligned = (
        b.close.reindex(d.index, method="ffill")
        if len(b)
        else pd.Series(np.nan, index=d.index)
    )
    wb = aligned.reindex(w.index).to_frame("close")
    s = stage(w, wb, cfg["stage"], partial)
    s.pop("_history", None)
    n = cfg["stage"]["rs_ma_weeks"]
    ratio = d.close / aligned
    weekly_ratio = ratio.groupby(ratio.index.to_period("W-FRI")).last()
    prior_sum = weekly_ratio.shift().rolling(n - 1).sum() if n > 1 else weekly_ratio * 0
    prev = ratio.index.to_period("W-FRI").map(prior_sum)
    daily_mrs = (ratio / ((np.asarray(prev, dtype=float) + ratio) / n) - 1) * 100
    results = [
        s,
        trend(d, daily_mrs, cfg["trend"]),
        avwap(d, earnings, anchors, list_date, cfg["avwap"]),
        profile(d, cfg["profile"]),
        chan(d, "D", cfg["chan"]),
        chan(w, "W", cfg["chan"]),
    ]
    by = {r["method"]: r for r in results}
    ladder = res("levels")
    summary = res("summary")
    if len(d):
        c = float(d.close.iloc[-1])
        groups = []
        for v in sorted(
            (v for r in results for v in r["levels"]), key=lambda v: v["price"]
        ):
            if (
                groups
                and (v["price"] / groups[-1][0]["price"] - 1) * 100
                < cfg["levels"]["merge_pct"]
                and (v["price"] >= c) == (groups[-1][0]["price"] >= c)
            ):
                groups[-1].append(v)
            else:
                groups.append([v])
        for j, g in enumerate(groups):
            value = min((z["price"] for z in g), key=lambda x: abs(x - c))
            name = " / ".join(z["label"] for z in g)
            level(ladder, name, value)
            ladder["levels"][-1].update(
                source=" / ".join(dict.fromkeys(z["source"] for z in g)),
                distance=(value / c - 1) * 100,
                kind="support" if value < c else "resistance",
                members=g,
            )
            hline(ladder, "level" + str(j), name, value)
        supports = [x for x in reversed(ladder["levels"]) if x["price"] < c][
            : cfg["levels"]["nearby"]
        ]
        resistance = [x for x in ladder["levels"] if x["price"] > c][
            : cfg["levels"]["nearby"]
        ]
        for v in supports + resistance:
            metric(ladder, v["label"], v["label"], v["price"])
        status(
            ladder,
            "ladder",
            f"{len(groups)} 组价位",
            "neutral",
            "按收盘上下分组；相近价位合并，保留来源。",
        )
        msg = (
            (
                "下方最近参照 "
                + fmt(supports[0]["price"])
                + "（"
                + fmt(supports[0]["distance"])
                + "%）。"
            )
            if supports
            else "下方暂无参照价位。"
        )
        status(
            summary,
            "summary",
            s["status"]["label"],
            s["status"]["tone"],
            f"{s['status']['label']}，趋势模板 {by['trend_template']['status']['label']}。{msg}",
        )
        summary["notes"] = [
            by[k]["status"]["label"] + " · " + by[k]["headline"]
            for k in ("avwap", "volume_profile", "chan_d")
        ]
        summary["notes"] += [
            "周收盘与 "
            + v["label"]
            + " "
            + fmt(v["price"])
            + " 比较，并结合均线斜率及确认周数判断阶段。"
            for v in s["levels"][:1]
        ]
        summary["notes"] += [
            "收盘跌至 "
            + v["label"]
            + " "
            + fmt(v["price"])
            + " 或以下，对应均线位置规则将不成立。"
            for v in by["trend_template"]["levels"][:2]
        ]
        summary["metrics"] = (
            s["metrics"][:1]
            + by["trend_template"]["metrics"][:1]
            + ladder["metrics"][:1]
        )
    by.update(summary=summary, levels=ladder)
    for r in by.values():
        r["title"] = TITLES[r["method"]]
        r["as_of"] = iso(d.index[-1]) if len(d) else ""
        if len(d):
            r["events"] = (
                [
                    e
                    for e in r["events"]
                    if e["date"]
                    >= iso(d.index[-min(len(d), cfg["sync"]["event_days"])])
                ]
                if r["method"] != "stage"
                else r["events"]
            )
    env = None
    if len(b):
        wb_env = weekly(b)
        env = stage(wb_env, wb_env[["close"]], cfg["stage"], partial)
        env.pop("_history", None)
    summary["playbook"] = playbook(
        by, float(d.close.iloc[-1]) if len(d) else None, env, cfg["playbook"]
    )
    return by
