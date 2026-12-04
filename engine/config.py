import hashlib
import json
import re
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def defaults():
    return tomllib.loads((ROOT / "tamon.toml").read_text())


def merge(base, changes):
    for key, value in changes.items():
        if isinstance(value, dict) and isinstance(base.get(key), dict):
            merge(base[key], value)
        else:
            base[key] = value
    return base


def ui_text(text, changes):
    """Edit scalar keys in [ui] while preserving unrelated settings and comments."""
    section = re.search(r"(?m)^\[ui\][^\n]*\n(?:[^\[\n][^\n]*\n|\n)*", text + "\n")
    if section is None:
        return (
            text.rstrip()
            + "\n\n[ui]\n"
            + "".join(f"{k} = {v}\n" for k, v in changes.items())
        )
    body = section.group()
    for key, literal in changes.items():
        pattern = rf"(?m)^([ \t]*{key}[ \t]*=[ \t]*)([^\n]*?)([ \t]+#[^\n]*)?$"
        if re.search(pattern, body):
            body = re.sub(
                pattern, lambda m: m[1] + literal + (m[3] or ""), body, count=1
            )
        else:
            body = body.rstrip() + f"\n{key} = {literal}\n"
    return text[: section.start()] + body + text[section.end() :]


def current_config_text(path):
    text = path.read_text()
    ui = tomllib.loads(text).get("ui", {})
    version = ui.get("palette_version", 1)
    template = defaults()["ui"]
    if version not in (1, 2, 3):
        return text
    old = dict(
        accent="#176B73",
        background="#F5F6F3",
        ink="#21323C",
        positive="#147E88",
        negative="#974B42",
        caution="#B0751E",
    )
    if version == 3:
        old = {}
    elif version == 2:
        old = dict(background="#E0EDF4", sidebar="#DAE4F3")
    elif ui.get("up_color") == "#d23f31" and ui.get("down_color") == "#1a9a5b":
        old.update(up_color="#d23f31", down_color="#1a9a5b")
    # Icon (palette 4): woven 1×, 2×, 3× ribbon → paper style (1×, 3×, 5× light ribbons and their soft square wave).
    old.update(icon_colors=["#FFFFFF", "#E39A0B", "#10A08E", "#E2506B"], icon_style="ribbon")
    changes = {
        k: json.dumps(template[k]) for k, value in old.items() if ui.get(k) == value
    }
    changes["palette_version"] = str(template["palette_version"])
    return ui_text(text, changes)


def load(workdir):
    workdir.mkdir(parents=True, exist_ok=True)
    path = workdir / "tamon.toml"
    if not path.exists():
        try:
            with path.open("x") as f:
                f.write((ROOT / "tamon.toml").read_text())
        except FileExistsError:
            pass
    return validate_config(tomllib.loads(current_config_text(path)))


def digest(value):
    return hashlib.sha256(
        json.dumps(value, sort_keys=True, default=str).encode()
    ).hexdigest()[:20]


def validate_config(settings):
    import re
    from engine.data.symbols import parse
    from datetime import date

    cfg = merge(defaults(), settings)
    for group in ("sync", "stage", "trend", "avwap", "chan", "profile", "levels", "playbook"):
        for key, ref in defaults()[group].items():
            value = cfg[group][key]
            if type(ref) is int and (type(value) is not int or value < 1):
                raise ValueError(f"{group}.{key} 须为正整数")
            if type(ref) is float and (
                not isinstance(value, (float, int)) or not 0 < value < float("inf")
            ):
                raise ValueError(f"{group}.{key} 须为有限正数")
    if cfg["profile"]["value_area"] > 1:
        raise ValueError("价值区占比上限为 1")
    if cfg["chan"]["macd_algo"] not in ("area", "peak", "full_area"):
        raise ValueError("未知背驰力度口径")
    if cfg["stage"]["rs_ma_weeks"] < 2:
        raise ValueError("Mansfield 窗口至少两周")
    wind = cfg["sources"]["wind"]
    if wind["mode"] == "bridge":
        wind["mode"] = "windpy"
    wind.pop("bridge_url", None)
    if wind["mode"] not in ["auto", "windpy", "off"]:
        raise ValueError("未知 Wind 模式")
    if cfg["sources"]["http"]["yahoo_client"] not in ("urlsession", "impersonate"):
        raise ValueError("未知 Yahoo 网络客户端")
    for market in ("US", "HK", "CN", "IDX", "FUT"):
        if not isinstance(cfg["sources"][market], list) or any(
            s not in ("wind", "akshare", "yfinance") for s in cfg["sources"][market]
        ):
            raise ValueError("数据源配置错误")
    for i in cfg["benchmarks"]["default"].values():
        if not parse(i).startswith("IDX:"):
            raise ValueError("默认基准须为指数")
    if cfg["sync"]["history_start"]:
        date.fromisoformat(cfg["sync"]["history_start"])
    if (
        type(cfg["ui"]["red_up"]) is not bool
        or type(cfg["ui"]["min_bars"]) is not int
        or cfg["ui"]["min_bars"] < 1
    ):
        raise ValueError("涨跌方向须为布尔值，最小图表窗口须为正整数")
    colors = [
        cfg["ui"][k]
        for k in (
            "up_color",
            "down_color",
            "positive",
            "neutral",
            "caution",
            "negative",
            "accent",
            "control",
            "action",
            "replay",
            "background",
            "sidebar",
            "ink",
        )
    ] + cfg["ui"]["palette"] + cfg["ui"]["icon_colors"]
    colors += list(cfg["ui"]["method_colors"].values()) + list(cfg["ui"]["scenario_colors"].values())
    for spec in cfg["ui"].get("icon_styles", {}).values():
        colors += spec.get("tile", []) + spec.get("line", []) + [c for pair in spec.get("harmonics", []) for c in pair]
        colors += [spec[k] for k in ("glow", "backglow") if k in spec]
    if any(not re.fullmatch(r"#[0-9a-fA-F]{6}", c) for c in colors):
        raise ValueError("颜色使用 #RRGGBB 格式")
    return cfg
