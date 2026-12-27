import SwiftUI

extension EnvironmentValues {
  @Entry var studio = true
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
    case .bar: .studioColor(0x574fbc, 0xada8ff)
    case .paste: .studioColor(0x185bb4, 0x88bafa)
    case .capture: .studioColor(0x8642a3, 0xe5a5ff)
    case .awake: .studioColor(0xa0520d, 0xffad69)
    case .shelf: .studioColor(0x007473, 0x76d8cf)
    case .mouse: .studioColor(0xb42b62, 0xff95b3)
    case .windows: .studioColor(0x23713e, 0x89dba4)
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

  // Keep the management surface one click away even at the minimum window height.
  var managementLink: (title: String, symbol: String)? {
    switch self {
    case .bar: ("全部图标", "list.bullet.rectangle")
    case .paste: ("管理历史", "rectangle.stack")
    case .capture: ("截图与标注", "pencil.tip")
    case .shelf: ("管理文件", "folder")
    case .windows: ("窗口列表", "list.bullet.rectangle")
    case .awake, .mouse: nil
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
    }.id(tab).buttonStyle(ClayButton()).toggleStyle(ClaySwitch())
  }

  private func option(_ title: String, isOn value: Binding<Bool>) -> some View {
    StudioToggleRow(title, isOn: value)
  }
  private func launch(_ action: QuickAction, _ symbol: String, title: String? = nil, primary: Bool = false,
                      hint: String? = nil) -> some View {
    let key = model.shortcut.activeLabel(for: action)
    return Button { model.runFromPreferences(action) } label: {
      HStack(spacing: 6) {
        Image(systemName: symbol).imageScale(.medium).accessibilityHidden(true)
        Text(title ?? action.title)
      }.lineLimit(1).frame(minHeight: 34).fixedSize()
    }.buttonStyle(ClayButton(primary: primary))
      .disabled(model.busy)
      .panelHint((hint ?? action.purpose) + (key.map { "（" + $0 + "）" } ?? ""))
  }

  @ViewBuilder private var clipboard: some View {
    HStack(spacing: 8) { clipboardActions }
    ClipboardBehavior(model: model) {
      manage()
      model.editingClipPrivacy = true
    }
  }

  @ViewBuilder private var clipboardActions: some View {
    launch(.pasteList, "doc.on.clipboard", primary: true, hint: "打开快速列表，从这里选取记录只会复制")
    let count = model.queue.ids.count
    launch(.pasteStack, "list.number", title: count == 0 ? "连续粘贴" : "连续粘贴（\(count)）",
           hint: "在历史中选择多条记录，按顺序粘贴")
  }

  private var collectShots: some View {
    Button(action: model.openShotBatch) {
      Label(model.shotBatch.map { "本批 \($0.count) 张" } ?? "连续截图",
            systemImage: "rectangle.stack")
        .lineLimit(1).frame(minHeight: 34).fixedSize()
    }
    .buttonStyle(ClayButton()).disabled(model.busy)
    .panelHint("截取多张图片后可排序、拖出或导出。采集时保留剪贴板。")
  }

  private var capture: some View {
    Group {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) {
          launch(.area, "viewfinder", primary: true)
          collectShots
          launch(.shotLong, "rectangle.portrait")
          launch(.ocr, "text.viewfinder")
          launch(.color, "eyedropper")
        }.fixedSize()
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 8) {
            launch(.area, "viewfinder", primary: true)
            collectShots
            launch(.shotLong, "rectangle.portrait")
          }
          HStack(spacing: 8) {
            launch(.ocr, "text.viewfinder")
            launch(.color, "eyedropper")
          }
        }
      }
      WorkspaceGroup("截图方式", target: .capture) {
        StudioRow("框选尺寸") {
          Picker("选区尺寸", selection: $model.shotOptions.preset) {
            ForEach(ShotOptions.Preset.allCases, id: \.self) { Text($0.rawValue) }
          }.pickerStyle(.segmented).labelsHidden()
        }
        let waits = [0, 3, 5, 10]
        Text("截图延时")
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
            .panelHint("退出七巧时也会恢复本组默认选项")
          if model.lastShot != nil { Button("忘记上次区域") { model.lastShot = nil } }
        }
        Divider()
        Button("设置提示音、触感与通知…") { model.editingFeedback = true }
      }
      CapturePreferences(model: model)
    }
  }
  private var shelf: some View {
    @Bindable var trigger = model.shelfTriggers
    return Group {
      if model.shotBatch != nil {
        StudioRow("连续截图") { collectShots }
      }
      if model.shelfArchiveBlocked || trigger.exclusions.invalid {
        StudioRow(model.shelfArchiveBlocked ? "暂存架存档不可用" : "忽略列表异常，拖动唤出已暂停") {
          Button(model.shelfArchiveBlocked ? "查看存档" : "检查忽略列表") {
            manage()
            if !model.shelfArchiveBlocked { model.shelfPreferences = .exclusions }
          }
        }
      }
      HStack(spacing: 8) {
        if !model.shelfArchiveBlocked {
          launch(.shelf, "tray", title: "显示暂存架", primary: true)
          launch(.newShelf, "plus", title: "新建暂存架").disabled(!model.acceptsShelfFiles)
          Spacer(minLength: 4)
        }
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 6) { imageActions }.fixedSize()
          Menu {
            imageActions
          } label: {
            Label("图片工具", systemImage: "photo.on.rectangle")
          }.clayMenu().fixedSize()
        }.help("选择图片后可缩放，导出副本会移除拍摄信息")
      }.featureTarget(.shelf)
      ShelfTriggerOptions(trigger: trigger) {
        manage()
        model.shelfPreferences = .exclusions
      }
      WorkspaceGroup("收起与自动接收") {
        ShelfHideOptions(hide: model.shelfAutoHide)
        Button("选择自动接收文件夹…") {
          manage()
          model.shelfPreferences = .watch
        }.panelHint("接收文件夹中的新文件，退出七巧时停止")
      }
    }
  }
  @ViewBuilder private var imageActions: some View {
    Button("拼图…") { model.chooseImages(for: .collage) }
    Button("导出 PDF…") { model.chooseImages(for: .pdf) }
    Button("转换格式…") { model.chooseImages(for: .convert) }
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
          .fill(Color.primary.opacity(0.065))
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
              .font(.system(size: 14, weight: .semibold))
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
  @State private var resetID = 0
  @State private var moved = false

  var body: some View {
    WheelTapeSurface(spacing: width >= 380 ? 128 : 200, resetID: resetID) {
      moved = $0
    }
      .frame(width: width, height: height)
      .background(Color.primary.opacity(0.035))
      .overlay {
        Rectangle().fill(Color.foldOrange.opacity(0.09)).frame(height: 36).allowsHitTesting(false)
      }.clipShape(RoundedRectangle(cornerRadius: 10))
      .accessibilityElement(children: .ignore).accessibilityLabel("试滚纸带，可横向和纵向滚动")
      .overlay(alignment: .topTrailing) {
        if moved {
          Button {
            resetID &+= 1
            moved = false
          } label: {
            Image(systemName: "arrow.counterclockwise").font(.system(size: 11, weight: .semibold))
              .frame(width: 26, height: 26).foregroundStyle(Color.studioAccent)
              .background(Color.studioPanel, in: Circle())
              .overlay(Circle().strokeBorder(Color.studioLine)).contentShape(Circle())
          }.buttonStyle(.plain).padding(5).accessibilityLabel("纸带回到起点")
            .panelHint("纸带回到起点，方便比较前后手感")
        }
      }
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

struct WheelTapeSurface: NSViewRepresentable {
  let spacing: CGFloat
  let resetID: Int
  let movement: (Bool) -> Void
  func makeNSView(context: Context) -> Tape { Tape(frame: .zero) }
  func updateNSView(_ view: Tape, context: Context) {
    view.movement = movement
    if view.resetID != resetID {
      view.resetID = resetID
      view.reset()
    }
    if view.spacing != spacing {
      view.offset.x *= spacing / view.spacing
      view.spacing = spacing
      view.needsDisplay = true
    }
  }

  final class Tape: NSView {
    override var isFlipped: Bool { true }
    var spacing: CGFloat = 200
    var offset = CGPoint.zero
    var resetID = 0
    var movement: (Bool) -> Void = { _ in }
    private let columns = ["一", "二", "三", "四", "五", "六", "七"]
    private let rows = Array(1...99)
    func reset() {
      offset = .zero
      needsDisplay = true
    }
    override func scrollWheel(with event: NSEvent) {
      // Observe the actual routed event. Applying the global speed or easing
      // here would falsely show smoothing even when rules bypass this app.
      let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 36
      move(event.scrollingDeltaX * scale, event.scrollingDeltaY * scale)
    }
    private func move(_ dx: CGFloat, _ dy: CGFloat) {
      guard dx != 0 || dy != 0 else { return }
      let atStart = offset == .zero
      offset = WheelTapePattern.wrapped(CGPoint(x: offset.x + dx, y: offset.y + dy), spacing: spacing)
      // Scrolling stays in AppKit. SwiftUI only hears about leaving or
      // returning to the starting point, never about each displacement.
      if atStart != (offset == .zero) { movement(offset != .zero) }
      needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
      let origin = CGPoint(x: bounds.midX + offset.x - spacing * 3.5, y: bounds.midY + offset.y - 450)
      let ticks = NSBezierPath()
      let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12),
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
        let row = rows[WheelTapePattern.index(i, count: rows.count)]
        for col in columns {
          let x = origin.x + (CGFloat(col) + 0.5) * spacing
          let column = self.columns[WheelTapePattern.index(col, count: self.columns.count)]
          let text = "第\(column)列 第 \(row) 行" as NSString
          let size = text.size(withAttributes: attributes)
          let left = x - size.width / 2
          text.draw(at: CGPoint(x: left, y: y + 21 - size.height / 2), withAttributes: attributes)
        }
      }
      NSColor.secondaryLabelColor.withAlphaComponent(0.45).setFill()
      ticks.fill()
    }
  }
}
