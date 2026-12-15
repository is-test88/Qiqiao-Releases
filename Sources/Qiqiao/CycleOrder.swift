import SwiftUI

enum CycleOrder: String, CaseIterable {
  case front, recent, name, title, newest, oldest

  static let key = "windowCycle.order.v1"
  static let changed = Notification.Name("Qiqiao.cycleOrderChanged")
  static func resolve(_ value: String?) -> Self {
    value.flatMap(Self.init(rawValue:)) ?? .front
  }
  static var preference: Self { resolve(UserDefaults.standard.string(forKey: key)) }
  var chronological: Bool { self == .newest || self == .oldest }

  func label(applications: Bool) -> String {
    if self == .front && applications { return "前台应用优先（默认）" }
    if self == .title && applications { return CycleOrder.name.label }
    guard chronological else { return label }
    return (applications ? "应用启动时间" : "窗口首次发现") + (self == .newest ? " · 新到旧" : " · 旧到新")
  }

  var label: String {
    switch self {
    case .front: "前台与可见窗口（默认）"
    case .recent: "最近使用的应用（本次运行）"
    case .name: "应用名称"
    case .title: "窗口标题"
    case .newest: "新到旧"
    case .oldest: "旧到新"
    }
  }

  func sorted(_ targets: [Target], priority: [pid_t]) -> [Target] {
    switch self {
    case .front, .recent:
      var rank: [pid_t: Int] = [:]
      for pid in priority where rank[pid] == nil { rank[pid] = rank.count }
      return targets.sorted { (rank[$0.pid] ?? Int.max) < (rank[$1.pid] ?? Int.max) }
    case .newest, .oldest:
      // Missing dates belong at the end in both directions. Equal keys keep
      // provider order, including unrelated windows first seen together.
      return targets.sorted { a, b in
        let left = a.appOnly ? nil : a.discovery
        let right = b.appOnly ? nil : b.discovery
        if left != right {
          guard let left, let right else { return left != nil }
          return self == .newest ? left > right : left < right
        }
        let x = a.launched?.timeIntervalSinceReferenceDate
        let y = b.launched?.timeIntervalSinceReferenceDate
        guard let x, x.isFinite else { return false }
        guard let y, y.isFinite else { return true }
        return self == .newest ? x > y : x < y
      }
    case .name, .title:
      // In app-only mode detail is a count or status, never a window title.
      func keys(_ target: Target) -> (String, String) {
        let title = target.appOnly ? "" : target.detail
        return self == .title && !title.isEmpty ? (title, target.name) : (target.name, title)
      }
      return targets.sorted {
        let a = keys($0)
        let b = keys($1)
        let comparison = a.0.localizedStandardCompare(b.0)
        return comparison == .orderedSame
          ? a.1.localizedStandardCompare(b.1) == .orderedAscending : comparison == .orderedAscending
      }
    }
  }
}

struct CycleScopeChoices: View {
  @Binding var scope: WindowScope
  let applications: Bool

  var body: some View {
    if applications {
      Text("按应用切换时保留设置，暂不筛选窗口")
      Divider()
    }
    Picker("窗口状态", selection: $scope) {
      ForEach(WindowScope.allCases, id: \.self) { Text($0.label).tag($0) }
    }.pickerStyle(.inline)
  }
}

struct CycleDesktopChoices: View {
  @Binding var scope: DesktopScope

  static let appHint = "应用有一个窗口在屏就算在屏，全部窗口都在屏外才算屏外。"
  static let windowHint = "按窗口切换时，无法按位置唯一匹配的窗口归入「位置未确认」。"
  static let offScreenHint = "屏外也可能是最小化或隐藏，无法据此判断是否在其他桌面。"

  var body: some View {
    Picker("屏幕位置", selection: $scope) {
      ForEach(DesktopScope.allCases, id: \.self) { Text($0.label).tag($0) }
    }.pickerStyle(.inline)
    Divider()
    Text(Self.appHint)
    Text(Self.windowHint)
    Text(Self.offScreenHint)
  }
}

struct CyclePointerChoices: View {
  @Binding var mode: CyclePointerMode

  static let hint = "确认切换且目标可见时，指针移到窗口可见区域中心。移动鼠标或按住鼠标键时不移动。按应用切换时需能确认前台可见窗口。"

  var body: some View {
    Picker("指针跟随焦点", selection: $mode) {
      ForEach(CyclePointerMode.allCases, id: \.self) { Text($0.label).tag($0) }
    }.pickerStyle(.inline)
    Divider()
    Text("确认切换后，移到窗口可见区域中心")
    Text("鼠标移动中或按住鼠标键时不移动指针")
    Text("按应用切换时需能确认前台可见窗口")
  }
}

struct CycleOrderMenu: View {
  @AppStorage(CycleOrder.key) private var value = CycleOrder.front.rawValue
  @State private var appearance = CycleAppearance.load()

  private func select<T>(_ key: WritableKeyPath<CycleAppearance, T>) -> Binding<T> {
    Binding(
      get: { appearance[keyPath: key] },
      set: { next in
        var updated = CycleAppearance.load()
        updated[keyPath: key] = next
        updated.save()
        appearance = updated
        NotificationCenter.default.post(name: CycleOrder.changed, object: nil)
      })
  }

  private func order(_ next: CycleOrder) {
    value = next.rawValue
    NotificationCenter.default.post(name: CycleOrder.changed, object: nil)
  }

  var body: some View {
    Menu("⌥ Tab 切换偏好") {
      let access = DesktopAccess.resolve(
        sandboxed: AppEnvironment.sandboxed, authorized: AXIsProcessTrusted())
      let applications = access != .controls || appearance.appsOnly
      if access == .sandbox {
        Text("此版本仅支持切换应用")
      } else {
        Picker("切换对象", selection: select(\.appsOnly)) {
          Text("窗口优先").tag(false)
          Text("应用优先").tag(true)
        }.pickerStyle(.inline)
        if access == .needsPermission && !appearance.appsOnly {
          Text("未获辅助功能权限，当前按应用切换")
        }
      }
      Menu("屏幕位置 · " + appearance.desktopScope.label) {
        CycleDesktopChoices(scope: select(\.desktopScope))
      }
      Menu("窗口状态 · " + appearance.windowScope.label + (applications ? "（暂不生效）" : "")) {
        CycleScopeChoices(scope: select(\.windowScope), applications: applications)
      }
      Toggle("同应用窗口放在一起" + (applications ? "（暂不生效）" : ""), isOn: select(\.grouped))
        .help(applications ? "按应用切换时保留分组设置" : "按当前排序将同一应用的窗口相邻显示")
      Divider()
      Picker(
        "排序",
        selection: Binding(
          get: {
            let current = CycleOrder.resolve(value)
            return current == .title && applications ? .name : current
          },
          set: order)
      ) {
        ForEach(CycleOrder.allCases, id: \.self) { option in
          if option != .title || !applications {
            Text(option.label(applications: applications)).tag(option)
          }
        }
      }.pickerStyle(.inline)
      if CycleOrder.resolve(value).chronological {
        Text(applications ? "启动时间未知的应用排在最后" : "从启用后首次切换起记录，同批按应用启动时间排列")
      }
      Divider()
      Picker("显示", selection: select(\.style)) {
        Text("完整列表").tag(CycleStyle.detail)
        Text(applications ? "仅应用名称" : "仅标题").tag(CycleStyle.title)
        Text("仅图标").tag(CycleStyle.icon)
      }.pickerStyle(.inline)
      Divider()
      Picker("大小", selection: select(\.size)) {
        Text("紧凑").tag(CycleSize.compact)
        Text("标准").tag(CycleSize.regular)
        Text("大").tag(CycleSize.large)
      }.pickerStyle(.inline)
      Divider()
      Menu("主题 · \(appearance.theme.label)") {
        Picker("主题", selection: select(\.theme)) {
          ForEach(CycleTheme.allCases, id: \.self) { Text($0.label).tag($0) }
        }.pickerStyle(.inline)
      }
      Menu("显示延时 · \(appearance.delay.label)") {
        Picker("显示延时", selection: select(\.delay)) {
          ForEach(CycleDelay.allCases, id: \.self) { Text($0.label).tag($0) }
        }.pickerStyle(.inline)
      }
      Menu("指针跟随焦点 · " + appearance.pointer.label) {
        CyclePointerChoices(mode: select(\.pointer))
      }
      Toggle("切换动效", isOn: select(\.animated))
      Divider()
      Button("恢复切换、排序、显示和指针默认值") {
        let defaults = CycleAppearance()
        defaults.save()
        appearance = defaults
        order(.front)
      }
    }
    .onAppear { appearance = CycleAppearance.load() }
    .onReceive(NotificationCenter.default.publisher(for: CycleOrder.changed)) { _ in
      appearance = CycleAppearance.load()
    }
  }
}

struct CycleRecency {
  private(set) var ids: [pid_t] = []
  mutating func update(_ pid: pid_t, active: Bool) {
    ids.removeAll { $0 == pid }
    if active && pid > 0 { ids.insert(pid, at: 0) }
  }
}
