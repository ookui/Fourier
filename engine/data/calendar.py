from functools import lru_cache
import pandas as pd
import exchange_calendars as xc
from engine.data.symbols import symbols


@lru_cache(maxsize=12)
def calendar(name):
    return xc.get_calendar(name)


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
