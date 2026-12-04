# 缠论移植口径

对应 chan.py 提交 `7d123abd085e00a2949667d5fe6abfe4f6c934d7`，MIT 许可，版权归 Memos。Fourier 分别将已前复权、已截断的日线和交易周线交给单级别引擎。日线再保留配置规定的最近根数，两种频率均剔除 1980-01-01 及以前的记录。笔和线段的端点索引相对于传入引擎的截断数组，端点同价取最后出现的原始 K 线。

| 项目 | 当前有效配置 |
| --- | --- |
| 笔 | normal、严格分型检查、笔尾须为极值、允许次高低点、不把缺口折算成额外 K 线。严格笔间隔至少 4 根合并 K 线。关闭严格笔时至少间隔 3 根，且两端之间包含至少 3 根原始 K 线。 |
| 线段 | chan 特征序列。尾部线段依峰值划分。不确定笔曾经确认过可作为确认线段的证据。 |
| 中枢 | normal、允许合并、按中枢区间合并、关闭单笔中枢。 |
| 笔买卖点 | divergence_rate 与 macd_algo 取工作区 [chan]（默认 1.0 与 full_area；未配置时为上游的 ∞ 与 peak）、min_zs_cnt=1、bsp1_only_multibi_zs=true、max_bs2_rate=0.9999、bs1_peak=true、bsp2_follow_1=true、bsp3_follow_1=true、bsp3_peak=false、bsp2s_follow_2=false、max_bsp2s_lv=None、strict_bsp3=false、bsp3a_max_zs_cnt=1。默认类型 1、1p、2、2s、3a、3b，按工作区 bs_type 过滤。 |
| 指标 | MACD 快线 12、慢线 26、信号线 9、柱为 DIF 与 DEA 差的两倍。上游也更新 BOLL(20)，Fourier 不读取该值。RSI、KDJ、Demark、额外均线及趋势指标均关闭。 |
| 输入与运行 | 默认 trigger_step=false、skip_step=0、print_warning=false、print_err_time=true、kl_data_check=true、max_kl_misalgin_cnt=2、max_kl_inconsistent_cnt=5、auto_skip_illegal_sub_lv=false。Fourier 仅传一个周期，跨级别检查没有子级输入。 |
| 段级买卖点 | 上游段级配置沿用笔设置，但 macd_algo=slope、bsp1_only_multibi_zs=false。Fourier 读取的笔级买卖点独立于段级买卖点。 |

## 背驰过滤

一类点与盘整一类点按 chan.py 的 `CZS.is_divergence` 与 `treat_pz_bsp1` 比较力度：离开中枢的一笔（盘整时为最后一笔）的指标不超过 `divergence_rate` 乘以进入中枢一笔（盘整时为前一个同向笔）的指标才记录；`divergence_rate` 大于 100 时一类点不比较。Swift 的 `ChanDivergence.metric` 按 `CBi.cal_macd_metric` 实现三种口径，指标初值均为 1e-7，累加顺序与上游相同：`peak` 遍历笔两端合并 K 线覆盖的全部原始 K 线，取与笔方向同号的最大柱；`full_area` 累加起点至终点原始 K 线中同号柱；`area` 对进入笔从起点向后、对离开笔从终点向前累加，遇到符号改变即停止。未记录的一类点不进入二类、类二与三类点的计算（bsp2_follow_1、bsp3_follow_1 为真）。

## 实测

六个历史样本共 210 个截止日，逐个以相同前复权日线和对应周线输入两种实现。420 份结果的全部层、端点、方向、确认状态、买卖点、MACD、价位和状态文字按迁移方案的容差比对，差异数为零。另以 310 组生成行情交替设置严格笔和宽松笔，分别选择五种买卖点组合，覆盖同价折线、一字 K 线、仅一根输入及超过日线窗口的历史，结果差异数为零。

现有批处理入口在 `trigger_step=true` 时只构造引擎，不消费逐步迭代器；有有效 K 线时返回 MACD 数组与输入长度不匹配的错误。Swift 对这个选项保留相同返回。历史回放使用截止日截断及默认的批量计算路径。
