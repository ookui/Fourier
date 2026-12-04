"""Menu-style editing of tamon.toml: a schema of labelled fields grouped by block.

The settings window renders these blocks; saving rewrites only the edited keys in
place, so comments and keys outside the form stay untouched.
"""

import itertools
import json
import re
import tomllib

from engine.config import ROOT, defaults, validate_config

SOURCES = [("wind", "Wind"), ("akshare", "AkShare"), ("yfinance", "Yahoo")]


def _orders():
    names = dict(SOURCES)
    out = []
    for n in (1, 2, 3):
        for combo in itertools.permutations([k for k, _ in SOURCES], n):
            out.append(dict(value=list(combo), label=" → ".join(names[k] for k in combo)))
    return out


def _indices():
    data = json.loads((ROOT / "engine/data/symbols.json").read_text())
    return [dict(value="IDX:" + k, label=f"{v[4]}（{k}）") for k, v in data.items()]


def F(key, label, kind="int", help="", unit="", options=None, section=None):
    return dict(key=key, label=label, kind=kind, help=help, unit=unit, options=options, section=section)


def schema():
    markets = [("US", "美股"), ("HK", "港股"), ("CN", "A 股"), ("IDX", "指数"), ("FUT", "期货")]
    return [
        dict(group="公共", blocks=[
            dict(id="sources", title="数据来源", icon="antenna.radiowaves.left.and.right", section="sources",
                 note="按市场设定取数的优先顺序：前一个来源失败时依次尝试下一个。首个成功的来源会固定到资产，之后可在资产右键菜单中切换。",
                 fields=[F(m, label, "order", "取数优先顺序", options=_orders()) for m, label in markets]
                 + [F("mode", "Wind 连接方式", "choice", "自动模式通过本机 Wind API 应用的 C++ SDK 取数，关闭后按市场配置使用其他来源。", section="sources.wind",
                      options=[dict(value="auto", label="自动"), dict(value="windpy", label="本机 Wind C++ SDK"), dict(value="off", label="关闭")]),
                    F("yahoo_client", "Yahoo 网络客户端", "choice", "选择 Yahoo 行情与财报日期请求使用的网络客户端。", section="sources.http",
                      options=[dict(value="impersonate", label="curl-impersonate"), dict(value="urlsession", label="URLSession")])]),
            dict(id="sync", title="同步与日期", icon="calendar", section="sync",
                 note="影响所有资产的取数范围和更新节奏。修改历史起点只对之后全量更新的资产生效。",
                 fields=[
                     F("history_start", "历史起点", "start", "默认取数据源能提供的最早日期。改为更早的起点后，已有资产在下次更新时补齐早期历史。"),
                     F("refresh_minutes", "自动刷新间隔", help="程序打开期间定时检查未更新的资产。", unit="分钟"),
                     F("overlap_days", "增量重叠天数", help="增量更新时重新拉取最近几天，用来发现历史修订。", unit="日"),
                     F("event_days", "近期事件天数", help="事件列表与场景触发只看最近几个交易日（阶段事件按周另计）。", unit="交易日"),
                     F("earnings_days", "财报日期刷新周期", help="多久重新查询一次财报日期。", unit="日"),
                     F("earnings_age_days", "财报日期过期天数", help="最近财报距今超过此天数时提前查询下一次。", unit="日"),
                     F("timeout", "公开源超时", unit="秒"),
                     F("wind_timeout", "Wind 超时", unit="秒"),
                     F("wind_login_seconds", "Wind 登录等待", unit="秒"),
                     F("usage_days", "调用记录保留", help="“数据调用”页统计的天数。", unit="日"),
                     F("price_revision", "价格修订阈值", "float", "重叠区间收盘差异超过此比例记为历史修订并归档旧值。"),
                     F("volume_revision", "成交量修订阈值", "float"),
                     F("factor_tolerance", "复权因子容差", "float"),
                     F("quote_rounding_relative", "报价舍入容差", "float", "高低价与开收盘相差小于此比例时视为舍入误差。"),
                 ]),
            dict(id="benchmarks", title="默认基准", icon="globe.asia.australia", section="benchmarks.default",
                 note="新添加资产时按市场选用的基准指数，用于相对强度和基准环境。已有资产的基准在“编辑资料与基准”中单独修改。",
                 fields=[F(m, label, "choice", options=_indices()) for m, label in markets if m != "IDX"]),
            dict(id="paths", title="路径", icon="folder", section="paths",
                 note="相对路径以工作目录为起点。切换工作目录请用“工作区”页。",
                 fields=[
                     F("data_dir", "数据目录", "text", "行情数据库所在目录。"),
                     F("database", "数据库文件名", "text"),
                     F("notes_export_dir", "笔记导出目录", "path", "留空时导出到工作目录。"),
                     F("wind_python", "回退引擎 WindPy 路径", "path", "Python 回退引擎使用的 Wind API 应用 python 目录。"),
                 ]),
        ]),
        dict(group="分析方法", blocks=[
            dict(id="stage", title="阶段与相对强度", icon="waveform.path.ecg", section="stage", lesson="stage", fields=[
                F("ma_weeks", "阶段均线", help="判断阶段的长期周均线。", unit="周"),
                F("short_weeks", "短周均线", help="只作图层和价位。", unit="周"),
                F("long_weeks", "长周均线", help="只作图层。", unit="周"),
                F("slope_lookback", "斜率回看", unit="周"),
                F("slope_flat_pct", "走平阈值", "float", "每周斜率在 ± 此值内视为走平。", "%/周"),
                F("confirm_weeks", "确认周数", help="原始判定需连续出现的完整周数。", unit="周"),
                F("rs_ma_weeks", "MRS 均值窗口", unit="周"),
                F("rs_change_weeks", "MRS 变化回看", unit="周"),
                F("breakout_vol_ratio", "放量突破门槛", "float", "确认周成交量与此前平均量之比。", "倍"),
                F("volume_weeks", "平均量周数", unit="周"),
                F("event_weeks", "事件保留", unit="周"),
            ]),
            dict(id="trend", title="趋势模板", icon="checklist", section="trend", lesson="trend_template", fields=[
                F("fast", "短期均线", unit="日"), F("mid", "中期均线", unit="日"), F("slow", "长期均线", unit="日"),
                F("rising_days", "长期均线上行回看", unit="交易日"),
                F("year", "年内高低点窗口", unit="交易日"),
                F("low_multiple", "低点倍数", "float", "收盘须不低于年内低点 × 此倍数。", "倍"),
                F("high_multiple", "高点倍数", "float", "收盘须不低于年内高点 × 此倍数。", "倍"),
                F("neutral_score", "中性色最低条数", help="也是“模板破坏”的判定线。", unit="条"),
            ]),
            dict(id="avwap", title="锚定 VWAP", icon="scope", section="avwap", lesson="avwap", fields=[
                F("year", "高低点锚窗口", unit="交易日"),
                F("test_pct", "测试距离", "float", "“测试中”和“回踩收回”的距离。", "%"),
                F("event_days", "事件天数", unit="交易日"),
            ]),
            dict(id="profile", title="成交量分布", icon="chart.bar.xaxis", section="profile", lesson="volume_profile", fields=[
                F("window", "统计窗口", unit="交易日"),
                F("bins", "价格分档", unit="档"),
                F("value_area", "价值区占比", "float", "0 到 1 之间，0.7 即 70%。"),
                F("nodes", "节点个数", help="列出的高量、低量节点数。", unit="个"),
            ]),
            dict(id="chan", title="缠论", icon="point.topleft.down.to.point.bottomright.curvepath", section="chan", lesson="chan", fields=[
                F("bi_strict", "严格笔", "bool", "两分型中心至少相隔 4 根合并后K线。"),
                F("bs_type", "识别的买卖点", "multi", "至少选一类。3a：中枢在一类点之后；3b：中枢在一类点之前。", options=[
                    dict(value="1", label="1 一类"), dict(value="1p", label="1p 盘整背驰"), dict(value="2", label="2 二类"),
                    dict(value="2s", label="2s 类二"), dict(value="3a", label="3a 三类（后）"), dict(value="3b", label="3b 三类（前）")]),
                F("divergence_rate", "背驰比例上限", "float", "离开中枢一笔的 MACD 力度不超过进入中枢一笔的此倍数，才记一类买卖点。1 表示力度不强于前一段；大于 100 时不过滤。"),
                F("macd_algo", "背驰力度口径", "choice", "比较两笔力度所用的 MACD 指标。", options=[
                    dict(value="full_area", label="笔内同向柱面积（缠论原文）"), dict(value="peak", label="柱峰值（chan.py 默认）"), dict(value="area", label="半段柱面积（chan.py）")]),
                F("daily_window", "日线计算根数", unit="根"),
                F("recent_daily", "日线近期标记", unit="根"),
                F("recent_weekly", "周线近期标记", unit="根"),
                F("trigger_step", "逐步触发计算", "bool", "chan.py 调试选项，一般保持关闭。"),
                F("print_warning", "打印引擎警告", "bool", "chan.py 调试选项，一般保持关闭。"),
            ]),
            dict(id="levels", title="关键价位梯", icon="square.3.layers.3d", section="levels", lesson="levels", fields=[
                F("merge_pct", "合并距离", "float", "同侧价位相距不足此值时合并为一组。", "%"),
                F("nearby", "两侧组数", help="收盘上下各列出的组数。", unit="组"),
            ]),
            dict(id="playbook", title="场景要点", icon="rectangle.split.3x1", section="playbook", lesson="playbook", fields=[
                F("template_min", "建仓 / 加仓模板下限", unit="/8"),
                F("risk_max_pct", "距下方支撑上限", "float", "建仓：收盘距下方最近支撑不超过此值。", "%"),
                F("extended_pct", "距 SMA50 上限", "float", "加仓：收盘高出 SMA50 不超过此值。", "%"),
                F("template_weak", "风控模板警示线", help="趋势模板低于此条数记一条警示。", unit="/8"),
                F("warn_many", "多项警示条数", help="警示数达到此值时改用负面色。", unit="项"),
            ]),
        ]),
        dict(group="界面", blocks=[
            dict(id="ui", title="界面与配色", icon="paintpalette", section="ui", fields=[
                F("theme", "外观", "choice", options=[dict(value="light", label="浅色"), dict(value="dark", label="深色")]),
                F("red_up", "涨跌配色", "choice", options=[dict(value=False, label="绿涨红跌"), dict(value=True, label="红涨绿跌")]),
                F("min_bars", "图表最少K线", help="缩放时至少显示的K线数。", unit="根"),
                F("icon_style", "图标样式", "choice", options=[dict(value="paper", label="纸本"), dict(value="night", label="夜光"), dict(value="teal", label="深青"), dict(value="single", label="单周期"), dict(value="ribbon", label="谐波丝带（旧）")],
                  help="重新构建应用后生效。"),
                F("up_color", "上涨色", "color"), F("down_color", "下跌色", "color"),
                F("accent", "主色", "color"), F("control", "控件强调色", "color"), F("action", "按钮色", "color"),
                F("replay", "回放色", "color"), F("background", "工作区底色", "color"), F("sidebar", "侧栏底色", "color"),
                F("ink", "文字色", "color"), F("positive", "正面色", "color"), F("neutral", "中性色", "color"),
                F("caution", "警示色", "color"), F("negative", "负面色", "color"),
            ]),
            dict(id="method_colors", title="方法配色", icon="swatchpalette", section="ui.method_colors", fields=[
                F(k, label, "color") for k, label in [
                    ("summary", "综合摘要"), ("stage", "阶段与相对强度"), ("trend_template", "趋势模板"), ("avwap", "锚定 VWAP"),
                    ("volume_profile", "成交量分布"), ("chan_d", "缠论 · 日线"), ("chan_w", "缠论 · 周线"), ("levels", "关键价位梯"),
                    ("environment", "基准环境")]
            ] + [F(k, label, "color", section="ui.scenario_colors") for k, label in [
                ("entry", "场景 · 建仓"), ("add", "场景 · 加仓"), ("reduce", "场景 · 风控"),
                ("pass", "条件成立"), ("fail", "条件不成立"), ("warn", "警示")]]),
        ]),
    ]


def _get(cfg, section, key):
    node = cfg
    for part in section.split("."):
        node = node.get(part, {})
    return node.get(key)


def form(cfg):
    base = defaults()
    out = schema()
    for g in out:
        for b in g["blocks"]:
            for f in b["fields"]:
                sec = f["section"] or b["section"]
                f["section"] = sec
                f["value"] = _get(cfg, sec, f["key"])
                f["default"] = _get(base, sec, f["key"])
                if f["kind"] == "multi":
                    f["value"] = [x.strip() for x in str(f["value"] or "").split(",") if x.strip()]
                    f["default"] = [x.strip() for x in str(f["default"] or "").split(",") if x.strip()]
    return out


def literal(kind, value):
    if kind == "bool" or isinstance(value, bool):
        if type(value) is not bool:
            raise ValueError("开关须为是或否")
        return "true" if value else "false"
    if kind == "int":
        if isinstance(value, float) and value.is_integer():
            value = int(value)
        if type(value) is not int:
            raise ValueError("须为整数")
        return str(value)
    if kind == "float":
        if not isinstance(value, (int, float)):
            raise ValueError("须为数字")
        return repr(float(value))
    if kind == "order":
        if not isinstance(value, list) or not value:
            raise ValueError("至少选择一个数据源")
        return json.dumps(value)
    if kind == "multi":
        if not isinstance(value, list) or not value:
            raise ValueError("至少选择一类买卖点")
        return json.dumps(",".join(value), ensure_ascii=False)
    if not isinstance(value, str):
        raise ValueError("须为文本")
    return json.dumps(value, ensure_ascii=False)


def section_text(text, section, changes):
    """Rewrite scalar keys of one [section] in place; comments and other keys stay."""
    source = text if text.endswith("\n") else text + "\n"
    found = re.search(rf"(?m)^\[{re.escape(section)}\][^\n]*\n(?:[^\[\n][^\n]*\n|\n)*", source)
    if found is None:
        return source.rstrip() + f"\n\n[{section}]\n" + "".join(f"{k} = {v}\n" for k, v in changes.items())
    body = found.group()
    for key, lit in changes.items():
        pattern = rf"(?m)^([ \t]*{re.escape(key)}[ \t]*=[ \t]*)([^\n]*?)([ \t]+#[^\n]*)?$"
        if re.search(pattern, body):
            body = re.sub(pattern, lambda m: m[1] + lit + (m[3] or ""), body, count=1)
        else:
            stripped = body.rstrip("\n")
            body = stripped + f"\n{key} = {lit}\n" + body[len(stripped) + 1:]
    return source[: found.start()] + body + source[found.end():]


def apply(text, changes):
    """changes: [{section, key, value}] from the settings window. Returns new text, validated."""
    kinds = {(f["section"] or b["section"], f["key"]): f["kind"] for g in schema() for b in g["blocks"] for f in b["fields"]}
    grouped = {}
    for c in changes:
        k = (c["section"], c["key"])
        if k not in kinds:
            raise ValueError("未知配置项 " + ".".join(k))
        grouped.setdefault(c["section"], {})[c["key"]] = literal(kinds[k], c["value"])
    for section, items in grouped.items():
        text = section_text(text, section, items)
    validate_config(tomllib.loads(text))
    return text
