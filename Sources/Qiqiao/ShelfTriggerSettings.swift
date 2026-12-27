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

struct ShelfTriggerOptions: View {
  @Bindable var trigger: ShelfTriggerSettings
  let manage: () -> Void

  var body: some View {
    WorkspaceGroup("拖动时唤出") {
      HStack(spacing: 26) {
        ShelfCornerScreen(corner: $trigger.corner)
        VStack(spacing: 10) {
          StudioToggleRow("摇动指针", isOn: $trigger.shake)
          if trigger.shake {
            StudioScale(name: "摇动灵敏度", labels: ["低灵敏度", "标准", "高灵敏度"], index: $trigger.sensitivity)
          }
          StudioToggleRow("按住 Shift", isOn: $trigger.shift)
        }
      }
      if NSScreen.screens.contains(where: { $0.safeAreaInsets.top > 0 }) || trigger.notch {
        StudioToggleRow("停在刘海下方", isOn: $trigger.notch)
      }
      Button("拖动时忽略的应用…") {
        manage()
      }
    }
  }
}
