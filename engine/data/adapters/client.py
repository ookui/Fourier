import json, os, subprocess, sys
from engine.config import ROOT
from engine.data.adapters.wind_session import WindSession

wind = WindSession()


def fetch(store, source, i, action, start, end):
    args = dict(
        source=source,
        inst=i,
        action=action,
        start=start,
        end=end,
        cfg=store.cfg,
        wind_code=store.inst(i)["wind_code"],
    )
    try:
        timeout = (
            store.cfg["sync"]["wind_timeout"]
            if source == "windpy"
            else store.cfg["sync"]["timeout"] * (3 if action == "history" else 1)
        )
        if source == "windpy" and action == "probe":
            timeout += store.cfg["sync"]["wind_login_seconds"]
        if source == "windpy":
            return wind.request(store, args, timeout)
        proc = subprocess.run(
            [sys.executable, "-B", str(ROOT / "engine/data/adapters/worker.py")],
            input=json.dumps(args),
            text=True,
            capture_output=True,
            timeout=timeout,
            env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1"),
        )
        if proc.returncode:
            raise ValueError(
                (
                    proc.stderr.strip().splitlines()
                    or [f"取数进程退出 {proc.returncode}"]
                )[-1][:230]
            )
        data = json.loads(
            next(
                l[len("FOURIER_RESULT=") :]
                for l in reversed(proc.stdout.splitlines())
                if l.startswith("FOURIER_RESULT=")
            )
        )
        count = len(data["rows"]) if action == "history" else len(data)
        if source != "windpy":
            store.usage(
                source, i, action, count, True, fields=7 if action == "history" else 1
            )
        return data
    except Exception as e:
        message = (
            "取数超时"
            if isinstance(e, subprocess.TimeoutExpired)
            else str(e) or "取数进程无响应"
        )
        store.usage(source, i, action, 0, False, message)
        raise ValueError(message) from e
