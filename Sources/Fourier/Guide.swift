import SwiftUI

/// First-run panel on the home page of an empty personal workspace.
struct GettingStarted: View {
  @EnvironmentObject var m: Model
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("三步开始").font(.title3.weight(.semibold))
      HStack(alignment: .top, spacing: 14) {
        GuideStep(number: 1, tone: 1, title: "添加资产", text: "输入 NVDA、700、600519 等代码。首次打开会下载已收盘行情和对应基准。")
        GuideStep(number: 2, tone: 2, title: "看场景要点", text: "资产页右侧按建仓、加仓、减仓三种情形列出条件是否成立，以及参照价位。")
        GuideStep(number: 3, tone: 3, title: "点进依据", text: "点任一条件或方法，图上画出它的均线、成本线或结构；可叠加多种方法、逐根回放。")
      }
      HStack {
        Button {
          m.editRow = J()
          m.sheet = "add"
        } label: {
          Label("添加第一个资产", systemImage: "plus")
        }.buttonStyle(TagButtonStyle(tint: m.color("action"), filled: true, raised: true, size: 13)).disabled(m.home["readonly"].flag)
        Button("先看指标学习") { m.showLesson("stage") }
          .buttonStyle(TagButtonStyle(tint: m.color("action"), filled: true, raised: true, size: 13))
        Spacer()
        Button("完整使用说明") { m.sheet = "guide" }.buttonStyle(.plain).foregroundStyle(m.control)
          .padding(.horizontal, 5).padding(.vertical, 2).hoverHighlight(radius: 4, strength: 0.07)
      }
    }.panel()
  }
}

struct GuideStep: View {
  @EnvironmentObject var m: Model
  let number: Int
  /// Index into [ui] icon_colors: the three harmonic colours of the app icon.
  let tone: Int
  let title: String
  let text: String
  var body: some View {
    let hex = m.home["ui"]["icon_colors"].array.map(\.string)
    let color = hex.count > tone ? Color(hex: hex[tone]) : m.accent
    HStack(alignment: .top, spacing: 10) {
      Text("\(number)").font(.callout.weight(.bold)).foregroundStyle(.white)
        .frame(width: 24, height: 24).background(color, in: Circle())
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.headline)
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }.frame(maxWidth: .infinity, alignment: .topLeading)
  }
}

/// Help → 使用说明.
struct GuideSheet: View {
  @EnvironmentObject var m: Model
  @AppStorage("FourierTipWorkbench") var tipDismissed = false

  let shortcuts: [(String, String)] = [
    ("⌘N", "添加资产"), ("⌘1", "回到全部资产"), ("⌘[ / ⌘]", "后退 / 前进"),
    ("⌥1 – ⌥9", "资产页切换方法（顺序同图表上方按钮）"), ("↑ / ↓", "图表内放大 / 缩小时间轴（先点击图表）"), ("⌥R", "开关历史回放"),
    ("⌥← / ⌥→", "回放上一根 / 下一根 K 线"), ("↑ ↓ 回车", "资产列表选择并打开"), ("⌘,", "设置与数据"),
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Fourier 使用说明").font(.title2.bold())
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          section("全部资产（首页）", [
            "列表每行汇总一只资产：周线阶段、建仓 / 加仓 / 风控三种场景的状态、下方最近支撑和近期事件。",
            "左栏“资产”下的“全部资产”、各分组和归档筛选同一个工作区；英伟达、腾讯控股、贵州茅台和三个基准指数也在其中。",
            "左栏“指标学习”逐篇图解六种方法和场景要点，示意图可以拖动、播放，参数与当前工作区的 tamon.toml 一致。资产页“说明”标签也可直接打开对应图解。",
            "单击资产打开资产页；列头可排序，“恢复默认排序”把有警示事件的资产排在前面。“更多列”可显示 MRS、趋势模板、缠论等指标。",
            "右键资产可更新、切换数据源、编辑资料或归档。",
          ])
          section("资产页", [
            "左侧是 K 线图：滚轮或捏合缩放，拖动平移，右上角按钮恢复范围；点击图表后，↑ 放大、↓ 缩小。单击图表开启十字光标，右侧轴显示指针处价位，底部轴显示日期，再次单击关闭。",
            "右侧“场景要点”分建仓、加仓、减仓 / 风控三栏。建仓和加仓列出需要满足的条件，风控列出已出现的警示；下方是参照价位，同时以虚线画在图上。",
            "点击某个条件或价位，会切换到提供依据的方法，并在下方展开结论、规则、事件、说明和笔记。",
            "图表上方是方法按钮：点击名称切换方法，悬停显示说明和当前结论；名称旁的小字“叠加”把该方法的图层画到同一张图上。圆点颜色表示该方法当前状态。",
            "右栏宽度可拖动两栏之间的竖线调整。",
            "“回放”把行情截到所选日期，场景要点和当前方法按当日数据重算，用于复盘当时的判断。",
          ])
          section("口径", [
            "场景要点只重新组织各方法已有的规则状态和价位，阈值在 tamon.toml 的 [playbook] 中设置，不产生买卖指令。",
            "已收盘行情才参与计算；本周未完成时，周线阶段不累计确认周数。",
          ])
          VStack(alignment: .leading, spacing: 6) {
            Text("快捷键").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 5) {
              ForEach(shortcuts, id: \.0) { k, v in
                GridRow {
                  Text(k).font(.callout.monospaced())
                  Text(v).font(.callout).foregroundStyle(.secondary)
                }
              }
            }
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack {
        Button("重新显示资产页提示") { tipDismissed = false }.disabled(!tipDismissed)
        Spacer()
        Button("好") { m.sheet = "" }.keyboardShortcut(.defaultAction)
      }
    }.padding(24).frame(width: 560, height: 600)
  }

  func section(_ title: String, _ lines: [String]) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.headline)
      ForEach(lines, id: \.self) { line in
        HStack(alignment: .top, spacing: 6) {
          Text("•").foregroundStyle(.secondary)
          Text(line).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }
}
