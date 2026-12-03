"""Fourier adapter. No network access; the caller owns the truncated frame."""

from contextvars import ContextVar
from Common.CTime import CTime
from KLine.KLine_Unit import CKLine_Unit
from DataAPI.CommonStockAPI import CCommonStockApi

frame = ContextVar("fourier_chan_frame")


class MemoryAPI(CCommonStockApi):
    def SetBasciInfo(self):
        self.name = self.code

    @classmethod
    def do_init(cls):
        pass

    @classmethod
    def do_close(cls):
        pass

    def get_kl_data(self):
        for row in frame.get().itertuples():
            t = row.Index
            yield CKLine_Unit(
                dict(
                    time_key=CTime(t.year, t.month, t.day, 0, 0),
                    open=row.open,
                    high=row.high,
                    low=row.low,
                    close=row.close,
                    volume=row.volume,
                )
            )
