import SwiftUI

@MainActor @Observable final class ShelfTriggerSettings {
  private enum Key: String {
    case notch = "shelf.trigger.notch.v1"
    case shift = "shelf.trigger.shift.v1"
    case shake = "shelf.trigger.shake.v1"
    case sensitivity = "shelf.trigger.sensitivity.v1"
    case corner = "shelf.trigger.corner.v1"
  }

  private let defaults: UserDefaults
  @ObservationIgnored var changed: () -> Void = {}

  let exclusions: ShelfExclusions
  var notch: Bool {
    didSet { if notch != oldValue { save(notch, for: .notch) } }
  }
  var shift: Bool {
    didSet { if shift != oldValue { save(shift, for: .shift) } }
  }
  var shake: Bool {
    didSet { if shake != oldValue { save(shake, for: .shake) } }
  }

  private var level: Int
  var sensitivity: Int {
    get { level }
    set {
      let value = (0...2).contains(newValue) ? newValue : 1
      guard level != value else { return }
      level = value
      save(value, for: .sensitivity)
    }
  }

  private var location: Int
  var corner: Int {
    get { location }
    set {
      let value = (0...4).contains(newValue) ? newValue : 0
      guard location != value else { return }
      location = value
      save(value, for: .corner)
    }
  }

  var enabled: Bool { !exclusions.invalid && (shift || shake || corner != 0 || notch) }

  func permitsSource(_ identifier: @autoclosure () -> String?) -> Bool {
    enabled && (exclusions.identifiers.isEmpty || exclusions.allows(identifier()))
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    // UserDefaults.bool/integer coerce strings and numbers. A malformed setting must not
    // silently enable a trigger that was off by default.
    func flag(_ key: Key) -> Bool {
      guard let number = defaults.object(forKey: key.rawValue) as? NSNumber,
        CFGetTypeID(number) == CFBooleanGetTypeID()
      else { return false }
      return number.boolValue
    }
    func choice(_ key: Key, in range: ClosedRange<Int>, fallback: Int) -> Int {
      guard let number = defaults.object(forKey: key.rawValue) as? NSNumber,
        CFGetTypeID(number) != CFBooleanGetTypeID(),
        let value = number as? Int, range.contains(value)
      else { return fallback }
      return value
    }
    exclusions = ShelfExclusions(defaults: defaults)
    notch = flag(.notch)
    shift = flag(.shift)
    // An absent preference uses the standard gesture. Explicit opt-outs and malformed values stay off.
    shake = defaults.object(forKey: Key.shake.rawValue) == nil || flag(.shake)
    level = choice(.sensitivity, in: 0...2, fallback: 1)
    location = choice(.corner, in: 0...4, fallback: 0)
    exclusions.changed = { [weak self] in self?.changed() }
  }

  private func save(_ value: Any, for key: Key) {
    defaults.set(value, forKey: key.rawValue)
    changed()
  }
}

struct ShelfTriggerEditor: View {
  @Bindable var settings: ShelfTriggerSettings
  let manage: () -> Void
  let finish: () -> Void

  var body: some View {
    WorkspacePage {
      WorkspaceGroup("拖动时唤出") {
        StudioRow("按住 Shift") { Toggle("按住 Shift", isOn: $settings.shift).labelsHidden() }
        Divider()
        StudioRow("来回摇动指针") { Toggle("来回摇动指针", isOn: $settings.shake).labelsHidden() }
        if settings.shake {
          StudioRow("摇动灵敏度") {
            Picker("摇动灵敏度", selection: $settings.sensitivity) {
              Text("稳重").tag(0)
              Text("标准").tag(1)
              Text("灵敏").tag(2)
            }.pickerStyle(.segmented).labelsHidden()
          }
        }
        Divider()
        StudioRow("拖到屏幕角落") {
          Picker("触发角", selection: $settings.corner) {
            ForEach(0..<5) { Text(["关闭", "左上角", "右上角", "左下角", "右下角"][$0]).tag($0) }
          }.labelsHidden()
        }
        Divider()
        StudioRow("停在刘海下方", "仅适用于有刘海的屏幕。") {
          Toggle("停在刘海下方", isOn: $settings.notch).labelsHidden()
        }
      }.toggleStyle(.switch)
      StudioRow("忽略应用", settings.exclusions.invalid ? "列表损坏，已暂停自动唤出。" : nil) {
        Button(settings.exclusions.invalid ? "修复列表…" : "管理…", action: manage)
        Button("完成", action: finish).buttonStyle(.borderedProminent)
      }
    }
  }
}
