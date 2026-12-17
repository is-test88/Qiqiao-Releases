import Foundation

@MainActor final class WheelPresetStore {
  // Keep a stable key so older builds see and protect newer formats.
  static let key = "wheel.preset"

  private enum Failure: LocalizedError {
    case unexpectedType, invalidPreset, write, clear

    var errorDescription: String? {
      switch self {
      case .unexpectedType: "无法读取已存的滚轮预设，原数据已保留"
      case .invalidPreset: "预设无法完整保存，请检查滚轮设置"
      case .write: "请检查滚轮设置是否已保存"
      case .clear: "请检查滚轮设置是否已清除"
      }
    }
  }

  private let defaults: UserDefaults

  init(defaults: UserDefaults) {
    self.defaults = defaults
  }

  func read() throws -> WheelPreset? {
    guard let value = defaults.object(forKey: Self.key) else { return nil }
    guard let data = value as? Data else { throw Failure.unexpectedType }
    return try WheelPreset.decode(data)
  }

  func save(_ preset: WheelPreset) throws {
    // Check the current value on every save, including saves without a prior read.
    _ = try read()
    let data = try preset.encoded()
    guard try WheelPreset.decode(data) == preset else { throw Failure.invalidPreset }
    defaults.set(data, forKey: Self.key)
    guard defaults.object(forKey: Self.key) as? Data == data else { throw Failure.write }
  }

  func clear() throws {
    defaults.removeObject(forKey: Self.key)
    guard defaults.object(forKey: Self.key) == nil else { throw Failure.clear }
  }
}
