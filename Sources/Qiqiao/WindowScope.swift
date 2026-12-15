// Persist stable identifiers. A missing AX value is neither true nor false.
enum WindowScope: String, CaseIterable, Sendable {
  case all, regular, minimized, fullScreen, excludeMinimized, excludeFullScreen

  var label: String {
    switch self {
    case .all: "全部状态"
    case .regular: "仅普通窗口"
    case .minimized: "仅最小化"
    case .fullScreen: "仅全屏"
    case .excludeMinimized: "排除最小化"
    case .excludeFullScreen: "排除全屏"
    }
  }

  func allows(_ row: Target) -> Bool {
    if self == .all { return true }
    guard !row.appOnly else { return false }
    switch self {
    case .all: return true
    case .regular: return row.minimizedKnown && !row.minimized && row.fullScreen == false
    case .minimized: return row.minimizedKnown && row.minimized
    case .excludeMinimized: return row.minimizedKnown && !row.minimized
    case .fullScreen: return row.fullScreen == true
    case .excludeFullScreen: return row.fullScreen == false
    }
  }
}
