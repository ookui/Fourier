# Fourier 引擎 Swift 重写方案

## 1. 目标与边界

把 `engine/`（Python，约 3,900 行）和 `vendor/chanpy`（chan.py 核心约 6,000 行）改写为 Swift，从发行包中移除内嵌 Python。界面层（`Sources/Fourier`，约 4,000 行）保持不变。

| 项目 | 现状 | 目标 |
| --- | --- | --- |
| `Fourier.app` 解包体积 | 约 130MB，其中 Python 运行时 121MB | 10MB 以内（不含可选的 curl-impersonate） |
| 发行压缩包 | 39MB | 预计 5MB 左右，以 P6 实测为准 |
| 八项分析耗时（单资产 2,514 日） | 约 0.25 秒 | 不高于现值 |
| 冷启动至首页可用 | P0 实测 | 低于 P0 基线 |

不在本次范围：界面改版、新增分析方法、改变分析口径、改变数据库结构。重写后对同一输入，所有操作的输出与 Python 版一致（容差见 §7）。

AGENTS.md 的规则继续适用：分析函数为纯函数；网络只经数据适配层，每次调用写入 `source_usage`；不删除行情、因子和笔记，替换历史先归档；阈值、窗口、路径与颜色集中在 `tamon.toml`；每个阶段跑测试并更新 `docs/DECISIONS.md` 与 `README.md`。

## 2. 目标架构

### 2.1 SwiftPM 目标

- `FourierEngine`（library）：配置、存储、交易日历、代码解析、数据适配、同步、分析、缠论、场景要点、操作分发。不依赖 SwiftUI/AppKit。
- `Fourier`（executable）：现有界面，改为进程内调用 `FourierEngine`。
- Wind 工作进程：同一可执行文件以 `--wind-worker` 参数启动（不另建可执行文件，节省体积）。原因见 §5.5。
- `FourierEngineTests`：单元测试、黄金样本比对测试。

外部依赖只允许：TOML 解析库（建议 TOMLKit，MIT）；可选的 curl-impersonate（见 §5.3）。SQLite 用系统 `libsqlite3`，zlib 用系统 `libz`，JS 解码用系统 JavaScriptCore。

### 2.2 操作接口保持不变

现有 `engine/server.py` 以 JSON lines 接收 `{token, op, args}`，返回 `{token, data}` 或 `{token, error}`。Swift 版定义：

```swift
protocol Engine: Sendable {
    func handle(op: String, args: JSONValue) async throws -> JSONValue
}
```

- `op` 名称与 `args`、返回 JSON 的字段名、嵌套结构、`null` 出现的位置，与 `engine/service.py` 完全一致。当前操作：`home`、`add`、`overview`、`chart`、`detail`、`sync`、`delete`、`edit`、`archive`、`restore`、`quote_colors`、`config_form`、`config_update`、`config`、`wind_probe`、`wind_quote`、`settings`、`save_note`、`export`、`anchor`、`earning`。以 `service.py` 中 `handle` 的实际分支为准。
- `Model.swift` 只替换传输层：从子进程读写改为调用 `Engine.handle`。界面代码不改。类型化改造留到重写完成之后。
- 现有 `ThreadPoolExecutor(max_workers=4)` 的并发语义用 Swift 并发保留：同时最多 4 个请求，写库操作串行。

### 2.3 迁移期双引擎

- `PythonEngine`：包装现有子进程传输，实现同一协议。
- `SwiftEngine`：新实现。
- 选择方式：环境变量 `FOURIER_ENGINE=python|swift`，默认 `python`，直至 P6 切换。
- 两个引擎不同时打开同一个工作区（现有文件锁使第二个进程只读）。比对一律在工作区副本上进行。

## 3. 阶段划分

每个阶段独立可合并，完成后 Python 版照常可用。

| 阶段 | 内容 | 验收 |
| --- | --- | --- |
| P0 | 基线与比对框架 | 黄金样本生成，`compare_engines` 可运行，基线数据记录 |
| P1 | 存储、配置、日历、代码解析、非分析类操作 | 对应操作输出一致，存储测试全部移植通过 |
| P2 | 数据适配与同步、数据源健康检查、Yahoo 网络方案定案 | 三市场首次下载和增量同步结果与 Python 版一致 |
| P3 | 分析层（不含缠论）与场景要点 | 七项方法与场景要点在全部黄金样本上一致 |
| P4 | 缠论移植 | 日线、周线的笔、线段、中枢、买卖点逐项一致 |
| P5 | Wind 原生接入（接口说明另附） | 认证、WSQ、盘中价、探测功能与现版一致 |
| P6 | 切换默认引擎，移除 Python，精简构建 | 体积与性能达标，全部测试通过，文档更新 |

## 4. P0：基线与比对框架

1. **记录基线**：`Fourier.app` 与压缩包体积；冷启动至首页数据返回的耗时；`home`、`detail`、`sync` 的耗时；单资产八项分析耗时。写入 `docs/DECISIONS.md`。
2. **导出黄金样本**：新增开发用脚本 `scripts/export_goldens.py`（只在开发机运行，不进发行包）。对 `tests/fixtures` 的六个样本（NVDA、0700、600519.SH、SPX、HSI、CSI300）执行：
   - `studies.run` 的全部方法，日线、周线各一次；
   - 回放截止日：最近两年内每隔 20 个交易日取一个，另加除权日、财报日前后各一日；
   - `structure.chan` 输出完整的笔、线段、中枢、买卖点列表（含索引、日期、方向、价格、类型、是否确认）；
   - `playbook` 输出；
   - `analysis.adjust`、`weekly`、`mansfield` 等中间序列。

   结果写入 `tests/goldens/*.json`，记录生成时的 commit。
3. **引擎比对工具** `compare_engines`：复制指定工作区到临时目录，依次用两个引擎执行一组操作序列（启动、`home`、每个资产的 `overview`/`detail`/`chart`、配置读取），按 §7 的容差比对 JSON，输出差异报告。
4. **Engine 协议与 PythonEngine**：先完成传输层抽象，界面改为依赖协议。此步不改变行为。

## 5. 各模块要求

### 5.1 存储（`store.py`、`schema.sql`）

- 沿用同一个 SQLite 文件和 `schema.sql` 的 16 张表，不改结构。用户现有工作区直接打开。
- 保留 DELETE journal、进程文件锁（与 Python 版使用同一锁文件和 `fcntl` 语义）、启动完整性检查；锁冲突时只读，完整性检查失败时保留原库并报告。
- 分析缓存（`analysis_cache`、`overview_cache`）：计算版本号升为新值（例如 `studies-swift-1`），旧缓存自然失效、重算。不清空这些表的旧行，由现有逻辑覆盖。
- `chan_bsp_history`：版本号变化不得单独产生“买卖点变化”事件。首次由 Swift 计算时，与该资产最近一条 Python 记录按内容比较。
- 行情、因子、笔记、锚点、财报日不得因切换引擎而改写。

### 5.2 配置（`config.py`、`config_form.py`）

- 用 TOML 库解析 `tamon.toml`。默认值合并（`merge`）与校验（`validate_config`）逐条移植，错误信息保持中文原文。
- 写回配置时必须保留注释和表单外的键。按现有做法逐行定位、替换（`ui_text` 与 `config_form` 中的正则替换逻辑），不要用 TOML 库重新序列化整个文件。校验不通过时原文件不变。
- `config_form.py` 的表单定义原样移植，字段类型、分组、选项顺序不变。

### 5.3 数据适配（`engine/data/adapters`）

参照实现：akshare 1.20.73 与 yfinance 1.8.0 中对应函数的源码，按实际请求的地址、参数、请求头和解码逻辑移植。只实现当前用到的接口：

| 来源 | 接口 | 用途 |
| --- | --- | --- |
| 新浪 | `index_us_daily_sina`、`index_hk_daily_sina`、`index_zh_daily_sina` | 指数日线 |
| 新浪 | `stock_hk_hist_sina`（未复权与 qfq-factor） | 港股日线与因子 |
| 新浪 | `stock_zh_a_hist_sina`（未复权与 hfq-factor） | A 股日线与因子 |
| 新浪 | `stock_financial_report_sina`（利润表） | A 股财报披露日 |
| 东方财富 | `stock_hk_security_profile_em`、`stock_individual_info_em` | 港股、A 股公司资料 |
| Yahoo | v8 chart（现有 `yahoo_chart`）、`Ticker.history`（`auto_adjust=False`）、`get_earnings_dates` | 日线、因子、盘中价、财报日 |

要求：

- 新浪返回数据中需要 JS 解码的部分，用 JavaScriptCore 执行 akshare 内置的同一段 JS（现在由 `scripts/runtime/apple_javascript.py` 代替 mini_racer，原理相同）。
- 所有现有的数据处理逻辑原样保留：按交易日历筛选、`normalized` 的舍入容差、期货结算价扩展高低点、港股零成交占位行处理、指数开盘价为零判失败、因子计算口径、复权因子校验。逐条对照 `providers.py`、`worker.py`、`sync.py`。
- 每次网络调用写入 `source_usage`（来源、资产、接口、字段数、行数、成功与否、信息），字段与现版一致。
- 超时取自 `[sync] timeout`。

**Yahoo 网络客户端**：定义 `HTTPClient` 协议，提供两个实现：

1. `URLSessionClient`：默认。
2. `ImpersonateClient`：链接 curl-impersonate（模拟 Chrome 的 TLS 与 HTTP/2 特征，即 curl_cffi 底层所用的库）。

由配置 `[sources.http] yahoo_client = "urlsession" | "impersonate"` 选择。P2 中在用户本机实测 `URLSessionClient`：用 NVDA、0700.HK、^GSPC、BTC=F 连续 3 天、每天 3 次完整同步，并请求财报日期。全部成功则不打包 curl-impersonate；出现限流或 401/429，则改为默认 `impersonate` 并打包。实测结果写入 DECISIONS.md。cookie 与 crumb 的处理按 yfinance 1.8.0 的实现移植。

**数据源健康检查**（新增，替代 akshare 的上游维护）：

- 对表中每个接口固定一个样本（例如 600519、0700、NVDA、CSI300），每天首次启动时各请求一次最近 10 个交易日。检查字段是否齐全、行数、价格是否为正、与库内已有数据在重叠日期是否一致。
- 结果写入 `source_usage`，`endpoint` 前缀记为 `health:`。在设置页的数据调用区显示各接口最近一次检查结果。失败时在首页高亮“数据源异常”，不推送通知。
- 健康检查失败不影响正常同步，按现有来源顺序换用下一个来源。

### 5.4 同步（`sync.py`）与交易日历（`calendar.py`）

- 同步逻辑逐条移植：增量与全量、重叠天数、价格与成交量修订阈值、归档后替换、“补齐早期历史”、收盘后补齐（Wind WSQ 或 Yahoo）、补齐行的覆盖规则、盘中价写入 `live_bars`、状态（最新、滞后、离线）与说明文字。
- 交易日历：`exchange_calendars` 不进入发行包。新增开发用脚本 `scripts/export_calendars.py`，从 `exchange_calendars` 导出 XNYS、XHKG、XSHG、CMES 自最早支持日（1900 年起，XHKG 自 1960 年，XSHG 自 1990-12-03）至导出年份后第 3 年末的每个交易日，含开盘、收盘时间（UTC）及午休，写入 `Resources/calendars/*.json`。
- `latest`、`incomplete_week`、`trading`、`sessions` 按现有语义移植。日历超出覆盖范围时的报错保留。另在日历剩余覆盖少于 180 天时于设置页提示更新。
- 每年运行一次导出脚本更新日历，记入 README 的维护事项。

### 5.5 Wind

接口说明由用户另附（C++ 接口）。本方案只规定边界：

- Wind 调用放在独立工作进程中（同一可执行文件，`--wind-worker` 参数），通过标准输入输出交换带请求编号的 JSON。原因：已观察到厂商库认证调用会长时间阻塞，进程隔离才能可靠超时和终止。沿用现有 `wind_session.py` 的会话复用、超时、`retry_after` 和调用阶段记录。
- 对引擎暴露的动作与现版一致：`probe`、`quote`（WSQ）、盘中当日K线、`history`、`profile`、`earnings`。WSD 和 WSS 目前在用户账号下返回空值，保留现有的失败处理与记录方式，不做额外规避。
- 登录窗口继续使用 `FourierWindLogin.dylib`。
- Wind 未安装或认证失败时，行为与现版一致：按来源顺序换用下一来源。

### 5.6 分析层（`analysis.py`、`studies.py`、`playbook.py`）

- 移植 `adjust`、`weekly`、`mansfield`、`stage`、`trend`、`reaction`、`avwap_curve`、`avwap`、`profile`、`playbook`，以及结果构造函数（`res`、`status`、`metric`、`check`、`event`、`level`、`layer`、`line`、`hline`、`zones`、`iso`、`fmt`）。
- 实现一个小型时间序列类型（日期索引加 `Double` 数组，`NaN` 表示缺失），只覆盖当前用到的运算，并严格复现 pandas 语义：
  - `rolling(n)`：默认 `min_periods = n`，窗口未满为 NaN；窗口内有 NaN 时结果为 NaN（若某处调用指定了 `min_periods`，按指定值）；
  - `shift`、`diff`、`pct_change`（是否先填充缺失值，按锁定的 pandas 3.1.2 实际行为复现，以黄金样本为准）、`cumsum`（跳过 NaN）、`clip`；
  - `reindex(method="ffill")`；
  - `to_period("W-FRI")` 分组：周以周五结束，跨市场假日周的对齐方式与 `studies.run` 一致；
  - `resample`：按 `weekly()` 的实际参数复现标签与聚合规则；
  - `idxmax`、`idxmin`：返回第一次出现的位置；`searchsorted` 的 `side` 参数一致。
- `fmt` 的数值格式化、舍入方式和日期字符串格式逐字一致。JSON 中原本因 `allow_nan=False` 而输出为 `null` 的位置保持一致。
- `[stage]`、`[trend]`、`[avwap]` 等参数全部从配置读取，不写死。
- 单元测试：移植 `tests/test_indicators.py`、`test_playbook.py`、`test_regression.py`（`snapshots.json` 的八项指纹）。

### 5.7 缠论（`vendor/chanpy`、`structure.py`）

- 移植 chan.py 固定版本（commit `7d123abd085e00a2949667d5fe6abfe4f6c934d7`）中当前调用路径实际用到的部分：K 线合并与分型、笔、线段、中枢、买卖点，以及 `structure.py` 使用的配置项（`bi_strict`、`bs_type`、`trigger_step`，其余取上游默认值）。不移植 `Plot`、`ChanModel`、`App`、`Debug`、`Script`、`Image` 及 xgboost 相关代码。
- 移植前先列出 `CChanConfig` 在当前参数下实际生效的全部选项，写入 DECISIONS.md。
- 保留 1980-01-01 哨兵约束（`structure.py` 只传入 1980-01-02 及以后的 K 线），日线 `daily_window` 截取、日周独立计算。
- Swift 源码放在 `Sources/FourierEngine/Chan/`，文件头注明上游项目、commit 和 MIT 许可。
- 验收：黄金样本中全部截止日的笔、线段、中枢、买卖点逐项一致（索引、日期、方向、价格、类型、确认状态）。任何不一致都先定位原因再修复，不放宽容差。

### 5.8 其他

- `symbols.py`、`symbols.json`、`futures.json`、历史案例数据（`engine/data/cases`）、`docs/methods`、`docs/learn`（WKWebView 页面）原样作为资源打包。
- 导出笔记为 Markdown、删除资产前导出等文件操作，路径与文件名规则不变。

## 6. P6：切换与打包

1. 默认引擎改为 Swift，在用户真实工作区副本上跑 `compare_engines` 完整比对，无差异后切换。保留 `FOURIER_ENGINE=python` 一个版本周期作为回退，下一版删除 `PythonEngine`。
2. `scripts/build.sh` 删除 Python 运行时下载、pip 安装、site-packages 处理与 `lipo` 精简步骤。保留 Swift 构建、登录 dylib 编译、图标生成（`icns.py` 改为 Swift 或 `iconutil`）、资源复制、签名与校验。
3. 构建后检查：解包体积、压缩包体积、`codesign --verify --deep --strict`、首次启动打开现有工作区成功、八项分析耗时。
4. Python 保留为开发依赖，只用于 `export_goldens.py`、`export_calendars.py` 和迁移期比对，记入 README。测试改为 `swift test`。
5. 更新 `AGENTS.md`（测试与依赖说明）、`README.md`、`docs/DECISIONS.md`。

## 7. 比对容差

- 字符串、日期、枚举、布尔值、事件列表、缠论结构：完全一致。
- 价格、指标、比率：相对误差不超过 1e-9，或绝对误差不超过 1e-9（取宽者）。超出即视为差异。
- 经 `fmt` 格式化后进入界面的文字：完全一致。
- 列表顺序：完全一致（包括事件排序）。
- 差异报告列出操作、资产、方法、JSON 路径、两边的值。

## 8. 风险与处理

| 风险 | 处理 |
| --- | --- |
| Yahoo 拒绝 URLSession 请求 | P2 实测；不通过则启用 curl-impersonate，体积增加约 5MB |
| 新浪、东方财富接口变动 | 健康检查及时发现；修复时参照 akshare 最新版对应函数 |
| pandas 边界语义差异导致数值偏离 | 黄金样本覆盖多截止日、除权日、财报日；逐项比对 |
| chan.py 移植出现细微结构差异 | 只移植实际调用路径；按截止日逐项比对，不放宽容差 |
| 交易日历过期 | 打包覆盖至未来 3 年；剩余少于 180 天时提示；每年更新 |
| Wind 厂商库阻塞 | 独立工作进程，超时后终止并按来源顺序换源 |
