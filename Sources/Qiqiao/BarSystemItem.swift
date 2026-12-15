import Foundation

struct BarSystemItem: Equatable, Sendable {
  let title: String
  let symbol: String

  static func resolve(_ id: String, description: String = "") -> Self? {
    let key = id.lowercased()
    guard key.hasPrefix("com.apple.menuextra.") else { return nil }
    switch String(key.dropFirst("com.apple.menuextra.".count)) {
    case "clock": return .init(title: "时钟", symbol: "clock")
    case "wifi", "airport": return .init(title: "Wi-Fi", symbol: "wifi")
    case "focusmode", "donotdisturb": return .init(title: "专注模式", symbol: "moon.fill")
    case "controlcenter": return .init(title: "控制中心", symbol: "switch.2")
    case "battery": return .init(title: "电池", symbol: "battery.75percent")
    case "sound", "volume": return .init(title: "声音", symbol: "speaker.wave.2")
    case "bluetooth": return .init(title: "蓝牙", symbol: "antenna.radiowaves.left.and.right")
    case "spotlight": return .init(title: "聚焦", symbol: "magnifyingglass")
    case "airdrop": return .init(title: "隔空投送", symbol: "airplayaudio")
    case "screenmirroring": return .init(title: "屏幕镜像", symbol: "rectangle.on.rectangle")
    case "timemachine": return .init(title: "时间机器", symbol: "clock.arrow.circlepath")
    case "display": return .init(title: "显示器", symbol: "display")
    case "nowplaying": return .init(title: "正在播放", symbol: "play.circle")
    case "user": return .init(title: "快速用户切换", symbol: "person.circle")
    default:
      let title = description.prefix { !"，,\n".contains($0) }
      guard !title.isEmpty, title.count <= 32 else { return nil }
      return .init(title: String(title), symbol: "menubar.rectangle")
    }
  }
}

extension BarSystemItem {
  static func validFrame(_ frame: CGRect) -> Bool {
    frame.width >= 4 && frame.width <= 480 && frame.height >= 8 && frame.height <= 64
      && frame.midX.isFinite && frame.midY.isFinite
  }
}
