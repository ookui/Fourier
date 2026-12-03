# Fourier
先写指标单元测试。分析函数为纯函数，不访问网络或数据库。网络只通过 engine/data/adapters，记录每次调用到 source_usage。
vendor/chanpy 固定版本，只新增 DataAPI/MemoryAPI.py。升级记录 commit 和输出差异。
不删除行情、因子和笔记。替换历史时先归档。唯一例外是用户在界面中确认“删除资产”：先把该资产笔记导出到工作目录的“已删除资产”文件夹，再删除其全部记录；默认基准和被其他资产引用的基准不可删除。阈值、窗口、路径与颜色集中在 tamon.toml。
界面只描述状态和价位。每个里程碑运行测试，更新 docs/DECISIONS.md 和 README.md。数据源差异按实际接口记录。
