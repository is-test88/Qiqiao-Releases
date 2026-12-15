import SwiftUI

@MainActor @Observable final class ShelfAutoHide {
  private static let copyKey = "shelf.autoHide.afterCopy.v1"
  private static let delayKey = "shelf.autoHide.delay.v1"
  static let delays = [0, 15, 60, 300]

  private let defaults: UserDefaults
  @ObservationIgnored var changed: () -> Void = {}

  var afterCopy: Bool {
    didSet {
      guard afterCopy != oldValue else { return }
      defaults.set(afterCopy, forKey: Self.copyKey)
      changed()
    }
  }

  private var seconds: Int
  var delay: Int {
    get { seconds }
    set {
      let value = Self.delays.contains(newValue) ? newValue : 0
      guard seconds != value else { return }
      seconds = value
      defaults.set(value, forKey: Self.delayKey)
      changed()
    }
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    if let flag = defaults.object(forKey: Self.copyKey) as? NSNumber,
      CFGetTypeID(flag) == CFBooleanGetTypeID()
    {
      afterCopy = flag.boolValue
    } else {
      afterCopy = defaults.object(forKey: Self.copyKey) == nil
    }

    // UserDefaults can coerce text and floating-point values to valid-looking seconds.
    if let number = defaults.object(forKey: Self.delayKey) as? NSNumber,
      CFGetTypeID(number) == CFNumberGetTypeID(), !CFNumberIsFloatType(number),
      let value = number as? Int, Self.delays.contains(value)
    {
      seconds = value
    } else {
      seconds = 0
    }
  }
}

struct ShelfAutoHideEditor: View {
  @Bindable var settings: ShelfAutoHide
  let finish: () -> Void

  var body: some View {
    VStack(spacing: 10) {
      HStack {
        Label("自动收起暂存浮窗", systemImage: "rectangle.compress.vertical").font(.headline)
        Spacer()
        Text(settings.afterCopy || settings.delay > 0 ? "更改立即生效" : "自动收起已关闭")
          .font(.system(size: 12))
        Button("完成", action: finish).buttonStyle(ClayButton(primary: true))
      }
      HStack {
        Toggle("拖出最后一项后收起", isOn: $settings.afterCopy).toggleStyle(ClaySwitch())
        Spacer()
        Text("取消拖动或对方未接收时，浮窗会保留。").font(.system(size: 12))
      }.clayRow()
      HStack(spacing: 14) {
        Label("闲置后收起", systemImage: "timer")
        ClaySegments(values: ShelfAutoHide.delays, selection: $settings.delay) { seconds in
          switch seconds {
          case 0: "关闭"
          case 15: "15 秒"
          default: "\(seconds / 60) 分钟"
          }
        }.accessibilityElement(children: .contain).accessibilityLabel("闲置后收起")
      }.clayRow()
      Text("拖出的文件原件保留在原处。固定的架不会自动收起。")
        .font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 12).foregroundStyle(Color.ink)
  }
}
