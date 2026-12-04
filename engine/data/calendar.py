from functools import lru_cache
import pandas as pd
import exchange_calendars as xc
from engine.data.symbols import symbols


@lru_cache(maxsize=12)
def calendar(name):
    """The exchange calendar from its earliest supported session (exchange_calendars
    otherwise starts 20 years back, and bars before that would be dropped)."""
    lo = xc.get_calendar(name).bound_min()
    floor = pd.Timestamp("1900-01-01")
    return xc.get_calendar(name, start=max(lo, floor) if lo is not None else floor)


def latest(inst, cfg, now=None):
    cal = calendar(cfg["markets"][symbols(inst)["region"]])
    now = pd.Timestamp.now(tz="UTC") if now is None else pd.Timestamp(now)
    if now.tzinfo is None:
        now = now.tz_localize("UTC")
    today = now.tz_convert(cal.tz).date()
    if pd.Timestamp(today) > cal.last_session + pd.Timedelta(days=3):
        raise ValueError("交易日历超出覆盖范围，请更新交易日历")
    i = cal.closes.searchsorted(now, side="right") - 1
    if i < 0:
        raise ValueError("交易日历不覆盖该日期")
    return str(cal.sessions[i].date())


def incomplete_week(inst, cfg, date):
    if not date:
        return False
    cal = calendar(cfg["markets"][symbols(inst)["region"]])
    t = pd.Timestamp(date)
    i = cal.sessions.searchsorted(t, side="right")
    if i >= len(cal.sessions):
        return t.weekday() < 4
    return t.to_period("W-FRI") == cal.sessions[i].to_period("W-FRI")


def _now(now):
    now = pd.Timestamp.now(tz="UTC") if now is None else pd.Timestamp(now)
    return now.tz_localize("UTC") if now.tzinfo is None else now


def trading(inst, cfg, now=None):
    """The session in progress (open to close, lunch break included), else None."""
    cal = calendar(cfg["markets"][symbols(inst)["region"]])
    now = _now(now)
    day = pd.Timestamp(now.tz_convert(cal.tz).date())
    if not cal.is_session(day):
        return None
    if cal.session_open(day) <= now < cal.session_close(day):
        return str(day.date())
    return None


def sessions(inst, cfg, after, through):
    """Sessions in (after, through]."""
    cal = calendar(cfg["markets"][symbols(inst)["region"]])
    s = cal.sessions
    s = s[(s > pd.Timestamp(after or "1900-01-01")) & (s <= pd.Timestamp(through))]
    return [str(x.date()) for x in s]


def calendar_warnings(cfg, today=None):
    """Mirror the native distribution's published horizons in the development oracle."""
    from datetime import date
    import json
    from engine.config import ROOT

    today = today or date.today()
    warnings = []
    for name in dict.fromkeys(cfg["markets"].values()):
        path = ROOT / "Resources" / "calendars" / (name + ".json")
        if not path.is_file():
            path = ROOT / "calendars" / (name + ".json")
        if not path.is_file():
            continue
        end = date.fromisoformat(json.loads(path.read_bytes())["sessions"][-1][0])
        if (end - today).days < cfg["sync"]["calendar_warning_days"]:
            warnings.append(f"{name} 交易日历覆盖至 {end}，请更新日历。")
    return warnings
