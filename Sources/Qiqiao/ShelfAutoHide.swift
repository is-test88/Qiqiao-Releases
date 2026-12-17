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

struct ShelfHideOptions: View {
  @Bindable var hide: ShelfAutoHide

  var body: some View {
    Toggle("拖出最后一项后自动收起", isOn: $hide.afterCopy)
    Text("闲置多久后收起").fontWeight(.medium)
    let delays = ShelfAutoHide.delays
    StudioScale(name: "闲置多久后收起", labels: ["关闭", "15 秒", "1 分钟", "5 分钟"],
      index: Binding(get: { delays.firstIndex(of: hide.delay) ?? 0 }, set: { hide.delay = delays[$0] }))
    Text("固定的架不会自动收起。取消拖动或对方未接收时，浮窗会保留。")
      .font(.callout).foregroundStyle(Color.secondary)
  }
}
