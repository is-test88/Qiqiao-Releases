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
  var primaryAction: QuickAction {
    switch self {
    case .bar: .findBar
    case .paste: .pasteList
    case .capture: .area
    case .awake: .awake
    case .shelf: .shelf
    case .mouse: .mouse
    case .windows: .windows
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
          Text(tab == .bar ? "浏览全部图标与分组" : tab.management).font(WorkspaceType.row)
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
  private func clipboardTitle(_ name: String, _ action: QuickAction) -> String {
    name + (model.shortcut.bindings[action].map { "  " + $0.label } ?? "")
  }

  @ViewBuilder private var clipboard: some View {
    HStack {
      Button(clipboardTitle("剪贴板历史", .pasteList)) { model.runFromPreferences(.pasteList) }
        .buttonStyle(ClayButton(primary: true))
        .panelHint("打开快速列表，点按记录即可复制")
      let count = model.queue.ids.count
      Button(clipboardTitle(count == 0 ? "连续粘贴" : "连续粘贴（\(count)）", .pasteStack)) {
        model.runFromPreferences(.pasteStack)
      }.panelHint("从历史选取多条内容，按顺序粘贴")
      Text("在历史中选取多条，按顺序粘贴").font(.callout).foregroundStyle(Color.studioDetail)
    }
    ClipboardBehavior(model: model) {
      manage()
      model.editingClipPrivacy = true
    }
  }

  private var capture: some View {
    Group {
      HStack(spacing: 8) {
        ForEach([QuickAction.area, .shotLong, .ocr, .color], id: \.self) { action in
          Button(action.title) { model.runFromPreferences(action) }
            .panelHint(action.purpose)
        }
        Spacer()
      }
      WorkspaceGroup("截图方式 · 退出七巧后重置", target: .capture) {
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
        option("选区添加透明阴影", isOn: $model.shotOptions.shadow)
        Divider()
        option("窗口截图保留阴影", isOn: $model.shotOptions.windowShadow)
        Divider()
        HStack {
          Button("恢复默认选项") { model.shotOptions = ShotOptions() }
          if model.lastShot != nil { Button("忘记上次区域") { model.lastShot = nil } }
        }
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
    return Group {
      if model.shelfArchiveBlocked || trigger.exclusions.invalid {
        StudioRow(model.shelfArchiveBlocked ? "暂存架存档不可用" : "忽略列表异常，拖动唤出已暂停") {
          Button(model.shelfArchiveBlocked ? "查看存档" : "检查忽略列表") {
            manage()
            if !model.shelfArchiveBlocked { model.shelfPreferences = .exclusions }
          }
        }
      }
      HStack {
        Button("拼图…") { model.chooseImages(for: .collage) }
        Button("图片转 PDF…") { model.chooseImages(for: .pdf) }
        Button("转换格式…") { model.chooseImages(for: .convert) }
        Text("可缩放，导出副本时移除拍摄信息").font(.callout).foregroundStyle(Color.studioDetail)
      }
      ShelfTriggerOptions(trigger: trigger) {
        manage()
        model.shelfPreferences = .exclusions
      }
      WorkspaceGroup("暂存架浮窗", target: .shelf) {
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
        ShelfHideOptions(hide: model.shelfAutoHide)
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
        #if PREVIEW_FIXTURES
          .background(ManagementTarget(kind: .appearanceOpen).allowsHitTesting(false))
        #endif
        Divider()
        Button("切换时跳过的应用和窗口…") {
          manage()
          model.cycleRules.open()
        }
      }
    }
  }
}

struct ShelfCornerScreen: View {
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
  var width: CGFloat = 248
  var height: CGFloat = 155
  var body: some View {
    WheelTapeSurface(spacing: width >= 380 ? 128 : 200)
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
  let spacing: CGFloat
  func makeNSView(context: Context) -> Tape { Tape(frame: .zero) }
  func updateNSView(_ view: Tape, context: Context) {
    if view.spacing != spacing {
      view.reset(spacing: spacing)
      view.needsDisplay = true
    }
  }

  final class Tape: NSView {
    override var isFlipped: Bool { true }
    var spacing: CGFloat = 200
    var offset = CGPoint.zero
    private let places = ["山麓", "松林", "溪谷", "湖面", "浅滩", "灯塔", "海岸"]
    private let times = ["拂晓", "晨光", "正午", "午后", "黄昏", "入夜"]
    private let numbers = (1...99).map { String(format: "    %02d", $0) }
    func reset(spacing: CGFloat) {
      self.spacing = spacing
      offset = .zero
    }
    override func scrollWheel(with event: NSEvent) {
      // Observe the actual routed event. Applying the global speed or easing
      // here would falsely show smoothing even when rules bypass this app.
      let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 36
      move(event.scrollingDeltaX * scale, event.scrollingDeltaY * scale)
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
