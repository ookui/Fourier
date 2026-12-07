# Fourier
只维护 macOS 原生（Swift）版本，Python 版本已放弃；与原生版本无关的代码直接删除，不为其编写或运行测试。
先写指标单元测试。分析函数为纯函数，不访问网络或数据库。网络请求只通过 Sources/FourierEngine/Data/Adapters，记录每次调用到 source_usage。
缠论实现移植自 chan.py（commit 7d123abd085e00a2949667d5fe6abfe4f6c934d7，MIT，许可见 Resources/licenses/chan.py-LICENSE）。
不删除行情、因子和笔记。替换历史时先归档。唯一例外是用户在界面中确认“删除资产”：先把该资产笔记导出到工作目录的“已删除资产”文件夹，再删除其全部记录；默认基准和被其他资产引用的基准不可删除。阈值、窗口、路径与颜色集中在 tamon.toml。
Swift 测试使用 ./scripts/test-swift.sh；运行时资源放在 Resources/（engine/ 下为 schema.sql、代码表、配置表单与案例数据）。改变分析输出时提升 StoreCache 中的计算版本号。
界面只描述状态和价位。每个里程碑运行测试，更新 docs/DECISIONS.md 和 README.md。数据源差异按实际接口记录。
