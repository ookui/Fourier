"""One authenticated local Wind SDK process per engine, with bounded calls."""

import atexit
import json
import os
from queue import Empty, Queue
import subprocess
import sys
import threading
import time

from engine.config import ROOT


class WindSession:
    def __init__(self):
        self.lock = threading.Lock()
        self.process = None
        self.retry_after = 0
        atexit.register(self.close)

    def close(self):
        if self.process is not None:
            p, self.process = self.process, None
            if p.poll() is None:
                p.kill()
            p.wait()
            p.stdin.close()
            p.stdout.close()

    def launch(self):
        self.close()
        self.process = p = subprocess.Popen(
            [
                sys.executable,
                "-uB",
                str(ROOT / "engine/data/adapters/worker.py"),
                "--wind",
            ],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1"),
        )
        self.lines = queue = Queue()

        def read_lines():
            try:
                for line in p.stdout:
                    if line.startswith(b"FOURIER_"):
                        queue.put(line.decode(errors="replace").rstrip())
            finally:
                queue.put(None)

        threading.Thread(target=read_lines, daemon=True).start()

    def request(self, store, args, timeout):
        i = args["inst"]
        with self.lock:
            if args["action"] != "probe" and time.monotonic() < self.retry_after:
                raise ValueError("本机 Wind 尚未认证，可在设置中重新连接")
            if self.process is None or self.process.poll() is not None:
                self.launch()
            deadline = time.monotonic() + timeout
            stage = "import"
            try:
                self.process.stdin.write(json.dumps(args).encode() + b"\n")
                self.process.stdin.flush()
                while True:
                    line = self.lines.get(timeout=max(0, deadline - time.monotonic()))
                    if line is None:
                        raise BrokenPipeError("本机 Wind SDK 进程已退出")
                    prefix, _, payload = line.partition("=")
                    if prefix == "FOURIER_WIND":
                        audit = json.loads(payload)
                        store.usage(
                            "windpy",
                            i,
                            audit["endpoint"],
                            audit["rows"],
                            audit["ok"],
                            audit["message"],
                            audit["fields"],
                        )
                    elif prefix == "FOURIER_STAGE":
                        stage = payload
                    elif prefix == "FOURIER_RESULT":
                        self.retry_after = 0
                        return json.loads(payload)
                    elif prefix == "FOURIER_ERROR":
                        if stage == "start":
                            self.defer_login(store)
                        raise ValueError(payload)
            except (Empty, BrokenPipeError) as e:
                self.close()
                if stage == "start":
                    self.defer_login(store)
                message = (
                    "WindPy 登录未完成，请在「设置与数据 → 数据调用」连接本机 Wind。"
                    if stage == "start"
                    else "Wind " + stage + " 未返回结果"
                )
                store.usage("windpy", i, stage, 0, False, message)
                raise ValueError(message) from e

    def defer_login(self, store):
        self.retry_after = time.monotonic() + store.cfg["sync"]["refresh_minutes"] * 60
