import SwiftUI

extension EnvironmentValues {
  @Entry var studio = true
}

extension Color {
  private static func studioColor(_ light: Int, _ dark: Int) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        return NSColor(
          srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
          blue: CGFloat(hex & 255) / 255, alpha: 1)
      })
  }
  static let studioCanvas = studioColor(0xfafbfc, 0x202022)
  static let studioAccent = studioColor(0xb83b0a, 0xff9866)
  static let foldOrange = studioColor(0xf66329, 0xff905e)
  static let studioAction = Color(red: 0.79, green: 0.24, blue: 0.052)
  static let studioRail = studioColor(0xeff4fa, 0x29292b)
  static let studioPanel = studioColor(0xffffff, 0x303032)
  static let studioInk = Color(nsColor: .labelColor)
  static let studioDetail = studioColor(0x596370, 0xbabec5)
  static let studioLine = Color(nsColor: .separatorColor)
}

extension Module {
  var symbol: String {
    switch self {
    case .bar: "menubar.rectangle"
    case .paste: "doc.on.clipboard"
    case .capture: "viewfinder"
    case .awake: "cup.and.saucer"
    case .shelf: "tray.full"
    case .mouse: "computermouse"
    case .windows: "macwindow.on.rectangle"
    }
  }
  var tint: Color {
    switch self {
    case .bar: .indigo
    case .paste: .blue
    case .capture: .purple
    case .awake: .orange
    case .shelf: .teal
    case .mouse: .pink
    case .windows: .green
    }
  }
  var entry: (action: QuickAction, label: String, hint: String) {
    switch self {
    case .bar: (.findBar, "查找图标", "按名称或拼音查找菜单栏中的图标。")
    case .paste: (.pasteList, "打开剪贴板", "从屏幕底部选取记录，按空格展开阅读。")
    case .capture: (.area, "区域截图", "框选后直接标注，回车复制，⌘E 继续编辑。")
    case .awake: (.awake, "选择时长", "在菜单栏直接开始或停止，也可以指定结束时间。")
    case .shelf: (.shelf, "显示暂存架", "把文件拖进浮窗，切换应用后再拖出去。")
    case .mouse: (.mouse, "打开滚动控制", "调整鼠标滚轮，不改变触控板的滚动方向。")
    case .windows: (.windows, "查找窗口", "输入窗口标题或应用名称，回车切换。")
    }
  }
  var management: String {
    switch self {
    case .bar: "查找菜单栏图标"
    case .paste: "管理历史与收藏板"
    case .capture: "截图、取色、识别与标注"
    case .awake: "计时与电源规则"
    case .shelf: "管理暂存架与文件"
    case .mouse: "滚动与应用规则"
    case .windows: "浏览窗口与预览"
    }
  }
}

struct StudioRow<Control: View>: View {
  let title: String
  let detail: String?
  @ViewBuilder let control: () -> Control
  init(_ title: String, _ detail: String? = nil, @ViewBuilder control: @escaping () -> Control) {
    self.title = title
    self.detail = detail
    self.control = control
  }
  var body: some View {
    HStack(spacing: 18) {
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(WorkspaceType.row)
        if let detail {
          Text(detail).font(WorkspaceType.detail).lineSpacing(2).foregroundStyle(Color.studioDetail)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 4)
      control().fixedSize(horizontal: true, vertical: false)
    }.frame(minHeight: 32)
  }
}

struct StudioModule: View {
  @Bindable var model: Model
  let manage: () -> Void
  private var tab: Module { model.tab }

  var body: some View {
    WorkspacePage {
      switch tab {
      case .paste: clipboard
      case .capture: capture
      case .awake: EmptyView()
      case .bar: menuBar
      case .shelf: shelf
      case .windows: windows
      case .mouse: EmptyView()
      }
      Button(action: manage) {
        HStack {
          Text(tab.management).font(WorkspaceType.row)
          Spacer()
          Image(systemName: "chevron.right").font(.caption.bold())
        }.padding(.horizontal, 16).frame(height: 42).contentShape(Rectangle())
          #if PREVIEW_FIXTURES
            .background(ManagementTarget().allowsHitTesting(false))
          #endif
      }.buttonStyle(.plain).foregroundStyle(Color.studioAccent)
        .workspaceSurface()
    }.id(tab).buttonStyle(ClayButton()).toggleStyle(ClaySwitch())
  }

  private func option(_ title: String, isOn value: Binding<Bool>) -> some View {
    StudioRow(title) { Toggle(title, isOn: value).labelsHidden() }
  }
  private var clipboard: some View {
    ClipboardBehavior(model: model) {
      manage()
      model.editingClipPrivacy = true
    }
  }

  private var capture: some View {
    Group {
      WorkspaceGroup("截图方式 · 本次运行") {
        StudioRow("框选尺寸") {
          Picker("选区尺寸", selection: $model.shotOptions.preset) {
            ForEach(ShotOptions.Preset.allCases, id: \.self) { Text($0.rawValue) }
          }.pickerStyle(.segmented).labelsHidden()
        }
        let waits = [0, 3, 5, 10]
        Text("截图延时").fontWeight(.medium)
        StudioScale(
          name: "截图延时", labels: ["立即", "3 秒", "5 秒", "10 秒"],
          index: Binding(
            get: { waits.firstIndex(of: model.shotOptions.delay) ?? 0 },
            set: { model.shotOptions.delay = waits[$0] }))
        Divider()
        option("自动识别指针下的窗口", isOn: $model.shotOptions.snap)
        Divider()
        option("窗口截图保留阴影", isOn: $model.shotOptions.windowShadow)
        Divider()
        StudioRow("提示音、触感与通知") {
          Button("设置…") { model.editingFeedback = true }
        }
      }
      CapturePreferences(model: model)
    }
  }
  private var shelf: some View {
    @Bindable var trigger = model.shelfTriggers
    @Bindable var hide = model.shelfAutoHide
    return Group {
      if model.shelfArchiveBlocked || trigger.exclusions.invalid {
        StudioRow(model.shelfArchiveBlocked ? "暂存架存档不可用" : "忽略列表异常，拖动唤出已暂停") {
          Button(model.shelfArchiveBlocked ? "查看存档" : "检查忽略列表") {
            manage()
            if !model.shelfArchiveBlocked { model.shelfPreferences = .triggers }
          }
        }
      }
      WorkspaceGroup("拖动时唤出") {
        HStack(spacing: 26) {
          ShelfCornerScreen(corner: $trigger.corner)
          VStack(spacing: 10) {
            option("摇动指针", isOn: $trigger.shake)
            if trigger.shake {
              StudioScale(name: "摇动灵敏度", labels: ["稳重", "标准", "灵敏"], index: $trigger.sensitivity)
            }
            option("按住 Shift", isOn: $trigger.shift)
          }
        }
        if NSScreen.screens.contains(where: { $0.safeAreaInsets.top > 0 }) || trigger.notch {
          option("停在刘海下方", isOn: $trigger.notch)
        }
        Button("拖动时忽略的应用…") {
          manage()
          model.shelfPreferences = .triggers
        }
      }
      WorkspaceGroup("暂存架浮窗") {
        if !model.shelfArchiveBlocked {
          HStack(spacing: 10) {
            Button { model.runFromPreferences(.shelf) } label: {
              Label("显示暂存架", systemImage: "tray")
            }.disabled(model.busy)
            Button { model.runFromPreferences(.newShelf) } label: {
              Label("新建空架", systemImage: "plus")
            }.disabled(!model.acceptsShelfFiles)
          }
        }
        if !model.shelfArchiveBlocked { Divider() }
        option("拖出最后一项后自动收起", isOn: $hide.afterCopy)
        Text("闲置多久后收起").fontWeight(.medium)
        let delays = [0, 15, 60, 300]
        StudioScale(name: "闲置多久后收起", labels: ["关闭", "15 秒", "1 分钟", "5 分钟"],
          index: Binding(get: { delays.firstIndex(of: hide.delay) ?? 0 }, set: { hide.delay = delays[$0] }))
        Button("自动接收文件夹中的新文件（仅本次）…") {
          manage()
          model.shelfPreferences = .watch
        }
      }
    }
  }
  private var menuBar: some View {
    BarArrangement(model: model)
  }
  private var windows: some View {
    Group {
      SwitchPreferences(model: model, manage: manage)
      WorkspaceGroup("外观与例外") {
        Button("外观与显示延时…") {
          manage()
          model.cycleProfile.open()
        }
        Divider()
        Button("切换时跳过的应用和窗口…") {
          manage()
          model.cycleRules.open()
        }
      }
    }
  }
}

private struct ShelfCornerScreen: View {
  @Binding var corner: Int
  private let names = ["关闭", "左上角", "右上角", "左下角", "右下角"]

  var body: some View {
    VStack(spacing: 5) {
      ZStack {
        RoundedRectangle(cornerRadius: 12)
          .fill(
            LinearGradient(
              colors: [.cyan.opacity(0.13), .indigo.opacity(0.10)],
              startPoint: .topLeading, endPoint: .bottomTrailing)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 12).strokeBorder(Color.studioDetail.opacity(0.35)))
        VStack(spacing: 4) {
          Text(corner == 0 ? "选择唤出角落" : "拖到" + names[corner]).fontWeight(.medium)
          if corner != 0 {
            Button("关闭") { corner = 0 }.controlSize(.small)
              .accessibilityLabel("关闭角落唤出").panelHint("关闭角落唤出")
          }
        }
        ForEach(1...4, id: \.self) { i in
          let selected = corner == i
          Button {
            corner = selected ? 0 : i
          } label: {
            Image(systemName: selected ? "tray.fill" : "plus")
              .font(.system(size: selected ? 16 : 12, weight: .semibold))
              .frame(width: 32, height: 28)
              .foregroundStyle(selected ? Color.white : Color.studioDetail)
              .background(
                selected ? Color.studioAccent : Color.studioPanel,
                in: RoundedRectangle(cornerRadius: 7)
              )
              .shadow(color: .black.opacity(0.09), radius: 1, y: 1)
          }.buttonStyle(.plain).accessibilityLabel(names[i]).panelHint(selected ? "关闭角落唤出" : "拖到" + names[i] + "时唤出")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .frame(
              maxWidth: .infinity, maxHeight: .infinity,
              alignment: [Alignment.topLeading, .topTrailing, .bottomLeading, .bottomTrailing][
                i - 1]
            )
            .padding(6)
        }
      }.frame(width: 204, height: 116)
      Capsule().fill(Color.studioDetail.opacity(0.27)).frame(width: 68, height: 4)
    }
  }
}

struct WheelSampleTape: View {
  let feel: WheelFeel
  let tuning: WheelTuning
  var width: CGFloat = 248
  var height: CGFloat = 155
  var body: some View {
    WheelTapeSurface(feel: feel, tuning: tuning, spacing: width >= 380 ? 128 : 200)
      .frame(width: width, height: height)
      .background(Color.studioPanel)
      .overlay {
        ZStack {
          Rectangle().fill(Color.foldOrange.opacity(0.09)).frame(height: 36)
          HStack {
            Image(systemName: "arrowtriangle.right.fill"); Spacer();
            Image(systemName: "arrowtriangle.left.fill")
          }
          .font(.caption2).foregroundStyle(Color.studioAccent)
          LinearGradient(
            colors: [.black.opacity(0.09), .clear, .clear, .clear, .black.opacity(0.09)],
            startPoint: .top, endPoint: .bottom)
        }.allowsHitTesting(false).accessibilityHidden(true)
      }.clipShape(RoundedRectangle(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10).strokeBorder(Color.studioLine).allowsHitTesting(false)
      )
      .accessibilityElement(children: .ignore).accessibilityLabel("试滚纸带，可横向和纵向滚动")
  }
}

enum WheelTapePattern {
  static func index(_ value: Int, count: Int) -> Int {
    let r = value % count
    return r < 0 ? r + count : r
  }

  // Bound coordinates only after a movement. Wrapping an easing target would
  // animate backwards across the entire tape at the seam.
  static func wrapped(_ point: CGPoint, spacing: CGFloat) -> CGPoint {
    // 25 copies align the 128 pt columns with the 200 pt tick cycle.
    CGPoint(x: point.x.truncatingRemainder(dividingBy: spacing * 7 * 25),
            y: point.y.truncatingRemainder(dividingBy: 36 * 198))
  }
}

private struct WheelTapeSurface: NSViewRepresentable {
  let feel: WheelFeel
  let tuning: WheelTuning
  let spacing: CGFloat
  func makeNSView(context: Context) -> Tape { Tape(frame: .zero) }
  func updateNSView(_ view: Tape, context: Context) {
    if view.feel != feel || view.tuning != tuning {
      view.stop()
      view.feel = feel
      view.tuning = tuning
    }
    if view.spacing != spacing {
      view.reset(spacing: spacing)
      view.needsDisplay = true
    }
  }

  final class Tape: NSView {
    override var isFlipped: Bool { true }
    var spacing: CGFloat = 200
    var offset = CGPoint.zero
    var feel = WheelFeel.standard
    var tuning = WheelTuning()
    private var xMotion = WheelMotion(), yMotion = WheelMotion()
    private var link: CADisplayLink?
    private let places = ["山麓", "松林", "溪谷", "湖面", "浅滩", "灯塔", "海岸"]
    private let times = ["拂晓", "晨光", "正午", "午后", "黄昏", "入夜"]
    private let numbers = (1...99).map { String(format: "    %02d", $0) }
    func reset(spacing: CGFloat) {
      stop()
      self.spacing = spacing
      offset = .zero
    }
    func stop() {
      link?.invalidate()
      link = nil
      xMotion = WheelMotion()
      yMotion = WheelMotion()
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow == nil { stop() }
      super.viewWillMove(toWindow: newWindow)
    }
    override func scrollWheel(with event: NSEvent) {
      // Precise events already include trackpad momentum or our wheel filter.
      let precise = event.hasPreciseScrollingDeltas
      let scale: CGFloat = precise ? 1 : 36 * CGFloat(tuning.gain) / 100
      let dx = event.scrollingDeltaX * scale, dy = event.scrollingDeltaY * scale
      if precise || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        stop()
        move(dx, dy)
        return
      }
      let now = CACurrentMediaTime()
      xMotion.add(Int(dx.rounded()), at: now)
      yMotion.add(Int(dy.rounded()), at: now)
      if link == nil {
        link = displayLink(target: self, selector: #selector(step(_:)))
        link?.add(to: .main, forMode: .common)
      }
    }
    @objc private func step(_ sender: CADisplayLink) {
      let now = CACurrentMediaTime()
      let dx = xMotion.take(at: now, feel: feel, tuning: tuning)
      let dy = yMotion.take(at: now, feel: feel, tuning: tuning)
      move(CGFloat(dx), CGFloat(dy))
      if xMotion.remaining == 0 && yMotion.remaining == 0 { stop() }
    }
    private func move(_ dx: CGFloat, _ dy: CGFloat) {
      guard dx != 0 || dy != 0 else { return }
      offset = WheelTapePattern.wrapped(CGPoint(x: offset.x + dx, y: offset.y + dy), spacing: spacing)
      needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
      let origin = CGPoint(x: bounds.midX + offset.x - spacing * 3.5, y: bounds.midY + offset.y - 450)
      let ticks = NSBezierPath()
      let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
        .foregroundColor: NSColor.labelColor,
      ]
      let left = dirtyRect.minX - origin.x
      let right = dirtyRect.maxX - origin.x
      let marks = Int(floor(left / 20))..<Int(ceil(right / 20))
      let columns = Int(floor(left / spacing))..<Int(ceil(right / spacing))
      let first = Int(floor((dirtyRect.minY - origin.y) / 36))
      let end = Int(ceil((dirtyRect.maxY - origin.y) / 36))
      for i in first..<end {
        let y = origin.y + CGFloat(i) * 36
        for mark in marks {
          let tick = WheelTapePattern.index(mark, count: 10)
          let h: CGFloat = tick == 5 ? 8 : tick == 0 ? 6 : 3
          ticks.appendRect(CGRect(x: origin.x + CGFloat(mark) * 20 + 10, y: y, width: 1, height: h))
        }
        let time = times[WheelTapePattern.index(i, count: times.count)]
        let number = numbers[WheelTapePattern.index(i, count: numbers.count)]
        for col in columns {
          let x = origin.x + (CGFloat(col) + 0.5) * spacing
          let place = places[WheelTapePattern.index(col, count: places.count)]
          let text = (place + " · " + time + number) as NSString
          let size = text.size(withAttributes: attributes)
          text.draw(at: CGPoint(x: x - size.width / 2, y: y + 21 - size.height / 2), withAttributes: attributes)
        }
      }
      NSColor.secondaryLabelColor.withAlphaComponent(0.45).setFill()
      ticks.fill()
    }
  }
}
