import json, sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3]))
from engine.data.adapters.providers import perform, normalized


def process(args):
    try:
        v = perform(**args)
        if args["action"] == "history":
            d, info = v
            from engine.data.calendar import calendar
            from engine.data.symbols import symbols

            cal = calendar(args["cfg"]["markets"][symbols(args["inst"])["region"]])
            d = d[d.index.isin(cal.sessions)]
            v = dict(
                rows=normalized(
                    d,
                    args["start"],
                    args["end"],
                    args["cfg"]["sync"]["quote_rounding_relative"],
                    settlement=symbols(args["inst"])["market"] == "FUT",
                ),
                profile=info,
            )
        print("FOURIER_RESULT=" + json.dumps(v, default=str, allow_nan=False))
    except Exception as e:
        print(str(e) or type(e).__name__, file=sys.stderr)
        print(
            "FOURIER_ERROR=" + (str(e) or type(e).__name__).replace("\n", " "),
            flush=True,
        )
        return 1
    return 0


if __name__ == "__main__":
    if "--wind" in sys.argv:
        import os
        import threading
        import time

        parent = os.getppid()

        def stop_with_workspace():
            while os.getppid() == parent:
                time.sleep(1)
            os._exit(0)

        threading.Thread(target=stop_with_workspace, daemon=True).start()
        for line in sys.stdin:
            process(json.loads(line))

        os._exit(0)
    sys.exit(process(json.load(sys.stdin)))
