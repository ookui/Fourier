"""Provider I/O. All historical endpoints return exchange-local ISO sessions."""

from datetime import date, timedelta, datetime
from zoneinfo import ZoneInfo
import json
import sys
import pandas as pd
import requests
from engine.data.symbols import symbols

PRICES = ["open", "high", "low", "close", "volume"]


def indexed(frame):
    frame = frame.copy()
    if "date" in frame:
        frame = frame.set_index("date")
    frame.index = pd.to_datetime(frame.index).tz_localize(None).normalize()
    return frame.sort_index()


def yahoo_chart(s, start, end, timeout):
    """Yahoo's chart transport, also used when yfinance's cookie endpoint is unavailable."""
    from urllib.parse import quote

    params = dict(
        period1=int(pd.Timestamp(start, tz="UTC").timestamp()) - 86400,
        period2=int(pd.Timestamp(end, tz="UTC").timestamp()) + 2 * 86400,
        interval="1d",
        events="history",
    )
    url = "https://query1.finance.yahoo.com/v8/finance/chart/" + quote(
        s["yfinance"], safe=""
    )
    response = requests.get(
        url, params=params, headers={"User-Agent": "Mozilla/5.0"}, timeout=timeout
    )
    response.raise_for_status()
    result = response.json()["chart"]["result"][0]
    meta = result["meta"]
    stamps = (
        pd.to_datetime(result["timestamp"], unit="s", utc=True)
        .tz_convert(meta["exchangeTimezoneName"])
        .tz_localize(None)
        .normalize()
    )
    d = pd.DataFrame(result["indicators"]["quote"][0], index=stamps)
    d["factor"] = (
        pd.Series(result["indicators"]["adjclose"][0]["adjclose"], index=stamps)
        / d.close
    )
    profile = dict(
        name=meta.get("longName") or meta.get("shortName"),
        currency=meta.get("currency"),
    )
    if meta.get("regularMarketTime"):
        profile["quote_time"] = (
            datetime.fromtimestamp(
                meta["regularMarketTime"], ZoneInfo(meta["exchangeTimezoneName"])
            )
            .strftime("%Y-%m-%d %H:%M:%S")
        )
    if meta.get("firstTradeDate"):
        profile["list_date"] = (
            datetime.fromtimestamp(
                meta["firstTradeDate"], ZoneInfo(meta["exchangeTimezoneName"])
            )
            .date()
            .isoformat()
        )
    return d.loc[start:end], profile


def yf_history(s, start, end, cfg):
    try:
        return yahoo_chart(s, start, end, cfg["sync"]["timeout"])
    except (requests.RequestException, KeyError, IndexError, ValueError, TypeError):
        pass
    import yfinance as yf

    ticker = yf.Ticker(s["yfinance"])
    try:
        d = ticker.history(
            start=start,
            end=(date.fromisoformat(end) + timedelta(days=1)).isoformat(),
            auto_adjust=False,
            actions=False,
            timeout=cfg["sync"]["timeout"],
            raise_errors=True,
        )
        d = indexed(d.rename(columns=str.lower))
        d["factor"] = d["adj close"] / d.close
        if d.empty:
            raise ValueError("空行情")
        meta = ticker.history_metadata
        info = dict(
            name=meta.get("longName") or meta.get("shortName"),
            currency=meta.get("currency"),
        )
        if meta.get("firstTradeDate"):
            info["list_date"] = (
                datetime.fromtimestamp(
                    meta["firstTradeDate"], ZoneInfo(meta["exchangeTimezoneName"])
                )
                .date()
                .isoformat()
            )
        return d, info
    except Exception:
        return yahoo_chart(s, start, end, cfg["sync"]["timeout"])


def ak_history(s, start, end, cfg):
    import akshare as ak

    region = s["region"]
    code = s["akshare"]
    if s["market"] == "IDX":
        fn = {
            "US": ak.index_us_daily_sina,
            "HK": ak.index_hk_daily_sina,
            "CN": ak.index_zh_daily_sina,
        }[region]
        d = indexed(fn(symbol=code))
        d["factor"] = 1.0
        return d.loc[start:end], {}
    if region == "HK":
        fn = ak.stock_hk_hist_sina
        kw = {"symbol": code}
        key = "qfq_factor"
    elif region == "CN":
        fn = ak.stock_zh_a_hist_sina
        kw = {"symbol": s["code"][-2:].lower() + code}
        key = "hfq_factor"
    else:
        raise ValueError("AkShare 未配置此市场")
    d = indexed(fn(**kw, adjust="")).loc[start:end]
    f = indexed(fn(**kw, adjust=key.replace("_", "-")))[key].astype(float)
    f = f[~f.index.duplicated(keep="last")]
    d["factor"] = f.reindex(d.index, method="ffill")
    return d, {}


class AuditedWind:
    def __init__(self, api):
        self.api = api

    def __getattr__(self, name):
        method = getattr(self.api, name)

        def invoke(*args, **kwargs):
            print("FOURIER_STAGE=" + name, file=sys.stderr, flush=True)
            result = method(*args, **kwargs)
            fields = len(args[1].split(",")) if name in ("wsd", "wss", "wsq") else 0
            data = getattr(result, "Data", []) or []
            rows = (
                sum(any(value is not None for value in row) for row in zip(*data))
                if data and all(isinstance(col, (list, tuple)) for col in data)
                else 0
            )
            empty = bool(fields and not result.ErrorCode and not rows)
            audit = dict(
                endpoint=name,
                fields=fields,
                rows=rows,
                ok=not result.ErrorCode and not empty,
                message="错误码 0，字段全部为空" if empty else str(result.ErrorCode),
            )
            print("FOURIER_WIND=" + json.dumps(audit), file=sys.stderr, flush=True)
            return result

        return invoke


def wind_call(w, s, action, start, end):
    code = s["wind"]
    if action == "history":
        fields = "open,high,low,close,volume,amt" + (
            "" if s["market"] in ("IDX", "FUT") else ",adjfactor"
        )
        r = w.wsd(code, fields, start, end, "PriceAdj=U;Days=Trading")
        if r.ErrorCode:
            raise ValueError("Wind WSD " + str(r.ErrorCode))
        d = pd.DataFrame(
            dict(zip(fields.split(","), r.Data)), index=pd.to_datetime(r.Times)
        ).rename(columns={"amt": "amount", "adjfactor": "factor"})
        if s["market"] in ("IDX", "FUT"):
            d["factor"] = 1.0
        return d, {}
    if action == "factors":
        r = w.wsd(code, "adjfactor", start, end, "Days=Trading")
        if r.ErrorCode:
            raise ValueError("Wind 因子错误 " + str(r.ErrorCode))
        return [
            dict(date=str(t)[:10], factor=float(v))
            for t, v in zip(r.Times, r.Data[0])
            if v and v > 0
        ]
    if action == "profile":
        r = w.wss(code, "sec_name,ipo_date,trade_currency", "")
        if r.ErrorCode:
            raise ValueError("Wind WSS " + str(r.ErrorCode))
        vals = [x[0] for x in r.Data]
        return dict(
            name=vals[0],
            list_date=str(vals[1])[:10] if vals[1] else None,
            currency=vals[2],
            wind_code=code,
        )
    # Wind's actual announcement date for each financial reporting period.
    events = []
    for period in pd.date_range(end=pd.Timestamp(end), periods=8, freq="QE"):
        r = w.wss(code, "stm_issuingdate", "rptDate=" + period.strftime("%Y%m%d"))
        if r.ErrorCode:
            raise ValueError("Wind 财报日期 " + str(r.ErrorCode))
        v = r.Data[0][0]
        if v and str(v)[:10] > "1900-01-01":
            events.append(
                dict(
                    period=str(period.date()),
                    announce_date=str(v)[:10],
                    timing="unknown",
                )
            )
    return events


def wind_quote(w, code):
    r = w.wsq(code, "rt_date,rt_time,rt_last,rt_pre_close")
    fields = {
        field.upper(): values[0] for field, values in zip(r.Fields, r.Data) if values
    }
    price = fields.get("RT_LAST")
    if r.ErrorCode or not price or not (0 < float(price) < float("inf")):
        raise ValueError(f"Wind WSQ 未返回 {code} 的有效报价（错误码 {r.ErrorCode}）")
    day, clock = fields.get("RT_DATE"), fields.get("RT_TIME")
    stamp = ""
    if day and clock is not None:
        stamp = datetime.strptime(
            f"{int(day):08d} {int(clock):06d}", "%Y%m%d %H%M%S"
        ).strftime("%Y-%m-%d %H:%M:%S")
    return dict(
        price=float(price), previous=fields.get("RT_PRE_CLOSE"), time=stamp, code=code
    )


def wind_bar(w, code):
    """Today's bar from Wind WSQ: open, high, low, last and cumulative volume and amount."""
    fields = "rt_date,rt_time,rt_open,rt_high,rt_low,rt_last,rt_vol,rt_amt"
    r = w.wsq(code, fields)
    got = {f.upper(): v[0] for f, v in zip(r.Fields or [], r.Data or []) if v}
    price = got.get("RT_LAST")
    if r.ErrorCode or not price or not got.get("RT_DATE"):
        raise ValueError(f"Wind WSQ 未返回 {code} 的当日行情（错误码 {r.ErrorCode}）")
    day = datetime.strptime(f"{int(got['RT_DATE']):08d}", "%Y%m%d")
    clock = int(got.get("RT_TIME") or 0)
    return [
        dict(
            date=day.strftime("%Y-%m-%d"),
            open=got.get("RT_OPEN"),
            high=got.get("RT_HIGH"),
            low=got.get("RT_LOW"),
            close=float(price),
            volume=got.get("RT_VOL"),
            amount=got.get("RT_AMT"),
            time=day.strftime("%Y-%m-%d ") + f"{clock:06d}"[:2] + ":" + f"{clock:06d}"[2:4],
        )
    ]


def yahoo_bars(s, start, end, cfg):
    """Daily bars from Yahoo's chart endpoint; the current session's bar is included while it trades."""
    d, profile = yahoo_chart(s, start, end, cfg["sync"]["timeout"])
    d = d.dropna(subset=["close"])
    # Yahoo serves single-precision prices; seven significant digits drop the noise.
    def num(v, k):
        if pd.isna(v):
            return None
        return float(v) if k == "volume" else float(f"{float(v):.7g}")

    rows = [
        dict(
            date=str(t.date()),
            **{k: num(r[k], k) for k in PRICES},
            amount=None,
            time="",
        )
        for t, r in d.iterrows()
    ]
    if rows and profile.get("quote_time", "")[:10] == rows[-1]["date"]:
        rows[-1]["time"] = profile["quote_time"][:16]
    return rows


def perform(source, inst, action, start, end, cfg, wind_code=None):
    s = symbols(inst)
    if source == "windpy":
        if cfg["paths"]["wind_python"] not in sys.path:
            sys.path.insert(0, cfg["paths"]["wind_python"])
        from WindPy import w

        connected = getattr(w, "_fourier_connected", False) and w.isconnected()
        api = w
        w = AuditedWind(api)
        if not connected:
            if action == "probe":
                import ctypes
                from engine.config import ROOT

                presenter = ROOT.parent / "Frameworks/FourierWindLogin.dylib"
                if presenter.exists():
                    library = ctypes.CDLL(str(presenter))
                    library.FourierPresentWindLogin.restype = None
                    library.FourierPresentWindLogin()
            r = w.start(
                waitTime=cfg["sync"]["wind_login_seconds"] if action == "probe" else 5
            )
            if r.ErrorCode:
                raise ValueError(f"Wind 登录 {r.ErrorCode} · {r.Data}")
            api._fourier_connected = True
        if action == "probe":
            r = w.wsd(s["wind"], "close", start, end, "Days=Trading")
            if (
                not r.ErrorCode
                and r.Times
                and str(r.Times[-1])[:10] == end
                and r.Data
                and r.Data[0]
            ):
                close = r.Data[0][-1]
                if close is not None and 0 < float(close) < float("inf"):
                    return dict(
                        close=float(close),
                        message=f"Wind 已登录。WSD 返回 {end} 沪深 300 收盘 {close:,.2f}。",
                    )
            reason = (
                f"WSD 错误码 {r.ErrorCode}"
                if r.ErrorCode
                else f"WSD 未返回 {end} 的有效收盘价（错误码 0）"
            )
            try:
                quote = wind_quote(w, s["wind"])
                return dict(
                    close=None,
                    quote=quote,
                    message=f"Wind 已登录。WSQ 沪深 300 报价 {quote['price']:,.2f}（{quote['time']}）。{reason}。",
                )
            except ValueError as error:
                return dict(close=None, message=f"Wind 已登录。{reason}。{error}。")
        codes = [wind_code or s["wind"]]
        if not wind_code and s["market"] == "US":
            codes = [s["code"] + suffix for suffix in [".O", ".N", ".A"]]
        for code in codes:
            try:
                if action == "quote":
                    return wind_quote(w, code)
                if action == "live":
                    return wind_bar(w, code)
                v = wind_call(w, dict(s, wind=code), action, start, end)
                if action == "history":
                    d, info = v
                    if d.close.dropna().empty:
                        raise ValueError(
                            f"Wind WSD 的历史收盘价全部为空（{code}，错误码 0）"
                        )
                    return d, dict(info, wind_code=code)
                return v
            except Exception:
                if code == codes[-1]:
                    raise
    if action == "factors":
        if source == "akshare" and s["market"] != "IDX":
            import akshare as ak

            hk = s["region"] == "HK"
            fn = ak.stock_hk_hist_sina if hk else ak.stock_zh_a_hist_sina
            col = "qfq_factor" if hk else "hfq_factor"
            f = indexed(
                fn(
                    symbol=s["akshare"]
                    if hk
                    else s["code"][-2:].lower() + s["akshare"],
                    adjust=col.replace("_", "-"),
                )
            )[col]
            days = pd.date_range(start, end)
            f = (
                f[~f.index.duplicated(keep="last")]
                .reindex(days, method="ffill")
                .dropna()
            )
        else:
            d, _ = yf_history(s, start, end, cfg)
            f = d.factor.dropna()
        return [
            dict(date=str(t.date()), factor=float(v)) for t, v in f.items() if v > 0
        ]
    if action == "history":
        return {"yfinance": yf_history, "akshare": ak_history}[source](
            s, start, end, cfg
        )
    if action == "live":
        if source != "yfinance":
            raise ValueError("该来源不提供当日行情")
        return yahoo_bars(s, start, end, cfg)
    if source == "akshare" and action == "profile" and s["market"] == "HK":
        import akshare as ak

        row = ak.stock_hk_security_profile_em(symbol=s["akshare"]).iloc[0]
        return dict(name=row["证券简称"], list_date=str(row["上市日期"])[:10])
    if source == "akshare" and action == "earnings" and s["market"] == "CN":
        import akshare as ak

        data = ak.stock_financial_report_sina(
            symbol=s["code"][-2:].lower() + s["akshare"], indicator="利润表"
        )
        events = []
        for _, row in data.iterrows():
            t = pd.to_datetime(str(row["公告日期"]), errors="coerce")
            period = pd.to_datetime(str(row["报告日"]), errors="coerce")
            if pd.notna(t) and pd.notna(period) and start <= str(t.date()) <= end:
                events.append(
                    dict(
                        period=str(period.date()),
                        announce_date=str(t.date()),
                        timing="unknown",
                    )
                )
        return events
    if source == "akshare" and action == "profile" and s["market"] == "CN":
        import akshare as ak

        d = ak.stock_individual_info_em(symbol=s["akshare"]).set_index("item").value
        return dict(
            name=d.get("股票简称"),
            list_date=str(pd.to_datetime(str(d["上市时间"])).date())
            if "上市时间" in d
            else None,
        )
    if source == "yfinance" and action == "earnings":
        import yfinance as yf

        df = yf.Ticker(s["yfinance"]).get_earnings_dates(limit=12)
        out = []
        if df is not None:
            for stamp in df.index:
                timing = "unknown"
                if s["region"] == "US" and stamp.hour != 0:
                    t = stamp.tz_convert("America/New_York") if stamp.tzinfo else stamp
                    timing = (
                        "bmo"
                        if (t.hour, t.minute) < (9, 30)
                        else "amc"
                        if t.hour >= 16
                        else "unknown"
                    )
                out.append(
                    dict(
                        period="公告 " + str(stamp.date()),
                        announce_date=str(stamp.date()),
                        timing=timing,
                    )
                )
        return out
    if action == "earnings":
        raise ValueError("该来源缺少可用的财报公告日接口")
    return {}


def normalized(d, start, end, tolerance=0, settlement=False):
    """`settlement`: futures closes are settlement prices and may sit outside the traded
    high and low; the range is widened to include open and close instead of rejecting the bar."""
    import numpy as np

    d = indexed(d).loc[start:end].copy()
    cols = PRICES + ["factor"]
    d[cols] = d[cols].apply(pd.to_numeric, errors="coerce")
    if settlement:
        d["high"] = d[["high", "open", "close"]].max(axis=1)
        d["low"] = d[["low", "open", "close"]].min(axis=1)
    # Provider suspension placeholders have no close. Reject malformed traded bars.
    d = d.dropna(subset=["close"])
    d = d[d.close > 0]
    if d.empty:
        raise ValueError("此区间无行情")
    a = d[cols].to_numpy()
    if (
        not np.isfinite(a).all()
        or (d[["open", "high", "low", "factor"]] <= 0).any().any()
        or (d.volume < 0).any()
    ):
        raise ValueError("行情或复权因子缺失")
    if (d.high * (1 + tolerance) < d[["open", "close", "low"]].max(axis=1)).any() or (
        d.low * (1 - tolerance) > d[["open", "close"]].min(axis=1)
    ).any():
        raise ValueError("最高、最低价不一致")
    if "amount" not in d:
        d["amount"] = None
    d = d[~d.index.duplicated(keep="last")][cols + ["amount"]]
    d.index = d.index.strftime("%Y-%m-%d")
    d.index.name = "date"
    return json.loads(d.reset_index().to_json(orient="records", double_precision=14))
