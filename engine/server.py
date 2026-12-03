"""Private, local JSON-lines IPC. No listening port is opened by the Mac app."""

import sys, json, traceback, threading
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from engine.service import Service
from engine.config import defaults


def main():
    root = (
        sys.argv[1]
        if len(sys.argv) > 1 and sys.argv[1]
        else defaults()["paths"]["workdir"]
    )
    training = len(sys.argv) > 2 and sys.argv[2] == "practice"
    lock = threading.Lock()
    try:
        service = Service(root, training)
        startup_error = None
    except Exception as e:
        service = None
        startup_error = str(e)
        traceback.print_exc(file=sys.stderr)

    def reply(msg):
        try:
            if startup_error:
                raise RuntimeError(startup_error)
            data = service.handle(msg["op"], msg.get("args", {}))
            result = dict(token=msg["token"], data=data)
        except Exception as e:
            traceback.print_exc(file=sys.stderr)
            result = dict(token=msg["token"], error=str(e) or type(e).__name__)
        output = json.dumps(
            result, ensure_ascii=False, separators=(",", ":"), allow_nan=False
        )
        with lock:
            print(output, flush=True)

    with ThreadPoolExecutor(max_workers=4) as pool:
        for line in sys.stdin:
            pool.submit(reply, json.loads(line))


if __name__ == "__main__":
    main()
