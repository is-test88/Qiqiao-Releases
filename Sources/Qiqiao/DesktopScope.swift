// A window's presence in the on-screen list is not a Space identifier.
enum DesktopScope: String, CaseIterable, Sendable {
  case all, onScreen, offScreen, unknown

  var label: String {
    switch self {
    case .all: "全部桌面"
    case .onScreen: "当前在屏"
    case .offScreen: "仅屏外"
    case .unknown: "位置未确认"
    }
  }

  func allows(_ row: Target) -> Bool {
    self == .all || row.placement == self
  }

  var hint: String {
    switch self {
    case .all: "不按窗口位置筛选"
    case .onScreen: "在屏窗口可能被遮挡"
    case .offScreen: "可能在其他桌面，也可能已最小化或隐藏"
    case .unknown: "窗口信息不足或位置有冲突，刷新后再试"
    }
  }
}
