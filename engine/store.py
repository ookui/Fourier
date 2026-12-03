import fcntl, sqlite3, threading
from pathlib import Path
from collections import defaultdict
from contextlib import contextmanager
from engine.config import load, ROOT
from engine.data.symbols import symbols, parse
import pandas as pd


class Store:
    def __init__(self, root):
        self.root = Path(root).expanduser().resolve()
        self.cfg = load(self.root)
        directory = self.root / Path(self.cfg["paths"]["data_dir"]).expanduser()
        directory.mkdir(parents=True, exist_ok=True)
        self.path = directory / self.cfg["paths"]["database"]
        self.readonly = False
        self.warning = ""
        self.lock = (self.path.with_suffix(".lock")).open("a")
        try:
            fcntl.flock(self.lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            self.readonly = True
            self.warning = "另一个 Fourier 实例正在使用此库，当前以只读方式打开。"
        self.local = threading.local()
        self.jobs = defaultdict(threading.RLock)
        self.compute_lock = threading.RLock()
        try:
            result = self.db.execute("PRAGMA integrity_check").fetchone()[0]
            if result != "ok":
                raise sqlite3.DatabaseError(result)
        except sqlite3.DatabaseError as e:
            self.db.close()
            del self.local.conn
            self.readonly = True
            self.warning = "数据库完整性检查失败，已切换只读：" + str(e)
            return
        if not self.readonly:
            self.db.execute("PRAGMA journal_mode=DELETE")
            self.db.executescript(
                "BEGIN;" + (ROOT / "engine/schema.sql").read_text() + "COMMIT;"
            )
            for i in self.cfg["benchmarks"]["default"].values():
                if not self.one("SELECT id FROM instruments WHERE id=?", (i,)):
                    self.add(i, group_name="指数")

    @property
    def db(self):
        if not hasattr(self.local, "conn"):
            path = self.path.as_uri() + "?mode=ro" if self.readonly else str(self.path)
            self.local.conn = sqlite3.connect(path, uri=self.readonly, timeout=20)
            self.local.conn.row_factory = sqlite3.Row
        return self.local.conn

    def writeable(self):
        if self.readonly:
            raise ValueError(self.warning)

    @contextmanager
    def transaction(self):
        self.writeable()
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            yield self.db

    def one(self, q, args=()):
        row = self.db.execute(q, args).fetchone()
        return dict(row) if row else {}

    def rows(self, q, args=()):
        return [dict(x) for x in self.db.execute(q, args)]

    def inst(self, i):
        r = self.one("SELECT * FROM instruments WHERE id=?", (i,))
        if not r:
            raise ValueError("找不到该资产")
        return r

    def add(
        self, query, name="", group_name="观察", bench="", list_date=None, currency=None
    ):
        i = parse(query)
        s = symbols(i)
        bench = (
            parse(bench) if bench else self.cfg["benchmarks"]["default"][s["region"]]
        )
        if not bench.startswith("IDX:"):
            raise ValueError("基准须为预置指数")
        with self.transaction() as db:
            db.execute(
                "INSERT INTO instruments(id,market,code,name,currency,list_date,exchange,bench_id,group_name) VALUES(?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET archived=0",
                (
                    i,
                    s["market"],
                    s["code"],
                    name.strip() or s["name"],
                    currency or s["currency"],
                    list_date,
                    s["region"],
                    bench,
                    group_name.strip() or "观察",
                ),
            )
        if bench != i and not self.one(
            "SELECT id FROM instruments WHERE id=?", (bench,)
        ):
            self.add(bench, group_name="指数")
        return i

    def frame(self, i, asof="9999-12-31"):
        q = """SELECT b.date,b.open,b.high,b.low,b.close,b.volume,f.factor FROM bars_daily b JOIN instruments i ON b.instrument_id=i.id AND b.gen=i.gen JOIN adj_factors f ON f.instrument_id=i.id AND f.gen=i.gen AND f.date=b.date WHERE i.id=? AND b.date<=? ORDER BY b.date"""
        d = pd.read_sql_query(
            q,
            self.db,
            params=(i, asof or "9999-12-31"),
            index_col="date",
            parse_dates=["date"],
        )
        d.index = pd.DatetimeIndex(d.index)
        return d.astype(float)

    PATCH = "·补齐"

    def patched(self, i):
        """Dates whose bar was filled from a secondary source while the primary lagged."""
        return [
            r["date"]
            for r in self.rows(
                "SELECT b.date FROM bars_daily b JOIN instruments i ON b.instrument_id=i.id AND b.gen=i.gen WHERE i.id=? AND b.source LIKE ? ORDER BY b.date",
                (i, "%" + self.PATCH),
            )
        ]

    def settled(self, i):
        """Last bar written by the primary source."""
        return self.one(
            "SELECT max(b.date) AS d FROM bars_daily b JOIN instruments i ON b.instrument_id=i.id AND b.gen=i.gen WHERE i.id=? AND b.source NOT LIKE ?",
            (i, "%" + self.PATCH),
        ).get("d")

    def patch_bars(self, i, rows, source, status, message):
        """Appends closed sessions the primary source has not published yet. The factor carries
        forward; the primary source's later bars replace these rows without a revision."""
        with self.transaction() as db:
            inst = self.inst(i)
            gen = inst["gen"]
            factor = db.execute(
                "SELECT factor FROM adj_factors WHERE instrument_id=? AND gen=? ORDER BY date DESC LIMIT 1",
                (i, gen),
            ).fetchone()[0]
            tag = source + self.PATCH
            for r in rows:
                db.execute(
                    """INSERT INTO bars_daily(instrument_id,gen,date,open,high,low,close,volume,amount,source) VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(instrument_id,gen,date) DO UPDATE SET open=excluded.open,high=excluded.high,low=excluded.low,close=excluded.close,volume=excluded.volume,amount=excluded.amount,source=excluded.source,fetched_at=CURRENT_TIMESTAMP""",
                    (i, gen, r["date"], r["open"], r["high"], r["low"], r["close"], r["volume"], r.get("amount"), tag),
                )
                db.execute(
                    "INSERT INTO adj_factors VALUES(?,?,?,?,?) ON CONFLICT(instrument_id,gen,date) DO UPDATE SET factor=excluded.factor,source=excluded.source",
                    (i, gen, r["date"], factor, tag),
                )
            if rows:
                db.execute(
                    "UPDATE instruments SET revision=revision+1 WHERE id=?", (i,)
                )
            last = db.execute(
                "SELECT max(date) FROM bars_daily WHERE instrument_id=? AND gen=?", (i, gen)
            ).fetchone()[0]
            db.execute(
                "UPDATE sync_state SET last_bar_date=?,last_factor_date=?,status=?,message=? WHERE instrument_id=?",
                (last, last, status, message, i),
            )

    def state(self, i):
        return self.one("SELECT * FROM sync_state WHERE instrument_id=?", (i,))

    def usage(self, src, i, endpoint, count, ok, message="", fields=0):
        with self.transaction() as db:
            db.execute(
                "INSERT INTO source_usage(source,instrument_id,endpoint,fields,rows,ok,message) VALUES(?,?,?,?,?,?,?)",
                (src, i, endpoint, fields, count, int(ok), message),
            )

    def commit_bars(
        self, i, rows, source, full=False, reason="", profile=None, factors=None
    ):
        if not rows:
            raise ValueError("无有效交易日")
        info = profile or {}
        latest = rows[-1]
        with self.transaction() as db:
            inst = self.inst(i)
            old = inst["gen"]
            gen = old + 1 if full else old
            if full and inst["primary_source"]:
                before = self.frame(i)
                for src, dst in [
                    ("bars_daily", "bars_daily_archive"),
                    ("adj_factors", "factors_archive"),
                ]:
                    db.execute(
                        f"INSERT INTO {dst} SELECT *,CURRENT_TIMESTAMP,? FROM {src} WHERE instrument_id=? AND gen=?",
                        (reason, i, old),
                    )
                after = pd.Series({pd.Timestamp(x["date"]): x["close"] for x in rows})
                aligned = after.reindex(before.index)
                delta = (aligned / before.close - 1).abs()
                report = (
                    f"{inst['primary_source']} → {source}，旧 {len(before)} 日，新 {len(rows)} 日，重合 {aligned.count()} 日，最大收盘差 {delta.max() * 100:.3f}%"
                    if aligned.count()
                    else f"新旧区间无重合，旧 {len(before)} 日，新 {len(rows)} 日"
                )
                db.execute(
                    "INSERT INTO source_changes(instrument_id,reason,report) VALUES(?,?,?)",
                    (i, reason, report),
                )
            if not full:
                first = rows[0]["date"]
                db.execute(
                    "INSERT INTO bars_daily_archive SELECT *,CURRENT_TIMESTAMP,'增量重叠' FROM bars_daily WHERE instrument_id=? AND gen=? AND date>=?",
                    (i, gen, first),
                )
                db.execute(
                    "INSERT INTO factors_archive SELECT *,CURRENT_TIMESTAMP,'因子更新' FROM adj_factors WHERE instrument_id=? AND gen=? AND date>=?",
                    (i, gen, "" if factors else first),
                )
            db.executemany(
                """INSERT INTO bars_daily(instrument_id,gen,date,open,high,low,close,volume,amount,source) VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(instrument_id,gen,date) DO UPDATE SET open=excluded.open,high=excluded.high,low=excluded.low,close=excluded.close,volume=excluded.volume,amount=excluded.amount,source=excluded.source,fetched_at=CURRENT_TIMESTAMP""",
                [
                    (
                        i,
                        gen,
                        *[
                            r[k]
                            for k in ("date", "open", "high", "low", "close", "volume")
                        ],
                        r.get("amount"),
                        source,
                    )
                    for r in rows
                ],
            )
            db.executemany(
                """INSERT INTO adj_factors VALUES(?,?,?,?,?) ON CONFLICT(instrument_id,gen,date) DO UPDATE SET factor=excluded.factor,source=excluded.source""",
                [(i, gen, r["date"], r["factor"], source) for r in (factors or rows)],
            )
            db.execute(
                """UPDATE instruments SET gen=?,revision=revision+1,primary_source=?,name=CASE WHEN name=code THEN coalesce(?,name) ELSE name END,currency=coalesce(?,currency),list_date=coalesce(list_date,?),wind_code=coalesce(?,wind_code),updated_at=CURRENT_TIMESTAMP WHERE id=?""",
                (
                    gen,
                    source,
                    info.get("name"),
                    info.get("currency"),
                    info.get("list_date"),
                    info.get("wind_code"),
                    i,
                ),
            )
            db.execute(
                """INSERT INTO sync_state(instrument_id,first_bar_date,last_bar_date,last_factor_date,last_factor_value,last_sync_at,last_full_at,status,message) VALUES(?,?,?,?,?,CURRENT_TIMESTAMP,CURRENT_TIMESTAMP,'最新','') ON CONFLICT(instrument_id) DO UPDATE SET first_bar_date=CASE WHEN ? THEN excluded.first_bar_date ELSE min(first_bar_date,excluded.first_bar_date) END,last_bar_date=excluded.last_bar_date,last_factor_date=excluded.last_factor_date,last_factor_value=excluded.last_factor_value,last_sync_at=CURRENT_TIMESTAMP,last_full_at=CASE WHEN ? THEN CURRENT_TIMESTAMP ELSE last_full_at END,status='最新',message=''""",
                (
                    i,
                    rows[0]["date"],
                    latest["date"],
                    latest["date"],
                    latest["factor"],
                    full,
                    full,
                ),
            )
