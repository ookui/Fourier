import json
import re
from pathlib import Path

INDICES = json.loads(Path(__file__).with_suffix(".json").read_text())
# Continuous futures: Wind-style code -> [Yahoo continuous symbol, name, currency].
FUTURES = json.loads((Path(__file__).parent / "futures.json").read_text())
YAHOO_FUTURES = {v[0]: k for k, v in FUTURES.items()}


def parse(query):
    code = query.strip().upper()
    prefix, sep, tail = code.partition(":")
    if sep:
        code = tail
    if code in YAHOO_FUTURES:
        code = YAHOO_FUTURES[code]
    if code in INDICES:
        market = "IDX"
    elif code in FUTURES:
        market = "FUT"
    elif re.fullmatch(r"(SH|SZ|BJ)[0-9]{6}", code):
        market = "CN"
        code = code[2:] + "." + code[:2]
    elif re.fullmatch(r"[0-9]{6}(\.(SH|SZ|BJ))?", code):
        market = "CN"
        if "." not in code:
            if code.startswith(("4", "8", "92")):
                code += ".BJ"
            elif code.startswith(("6", "9")):
                code += ".SH"
            elif code.startswith(("0", "3")):
                code += ".SZ"
            else:
                raise ValueError("无法识别 A 股交易所，请加 .SH、.SZ 或 .BJ")
    elif re.fullmatch(r"[0-9]{1,5}(\.HK)?", code):
        market = "HK"
        code = str(int(code.split(".")[0])).zfill(4)
    elif re.fullmatch(r"[A-Z]+([.-][A-Z]+)?", code):
        market = "US"
    else:
        raise ValueError("请输入有效证券代码。期货支持 " + "、".join(FUTURES))
    if sep and prefix != market:
        raise ValueError("市场与代码不匹配")
    return market + ":" + code


def symbols(inst):
    market, code = inst.split(":")
    currency = None
    if market == "IDX":
        region, wind, ak, yahoo, name = INDICES[code]
    elif market == "FUT":
        region, wind, ak = "FUT", code, None
        yahoo, name, currency = FUTURES[code]
    else:
        region = market
        name = code
        wind = {"US": code + ".O", "CN": code, "HK": code + ".HK"}[market]
        ak = code.zfill(5) if market == "HK" else code.split(".")[0]
        yahoo = (
            code + ".HK"
            if market == "HK"
            else code.replace(".SH", ".SS")
            if market == "CN"
            else code.replace(".", "-")
        )
    return dict(
        market=market,
        code=code,
        region=region,
        wind=wind,
        akshare=ak,
        yfinance=yahoo,
        name=name,
        currency=currency or {"US": "USD", "HK": "HKD", "CN": "CNY"}[region],
    )
