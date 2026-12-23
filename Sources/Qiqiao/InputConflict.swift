import AppKit
import CryptoKit

// Match known incompatible input handlers locally without bundling product names.
// Detection only suspends our own handlers. No other application is modified.
enum InputConflict: String {
  case mouse = "WqV1yDt9w2hAelP/6nGOHBzf/Ku2AkXbigKAuiT+hHU="
  case menuBar = "mMD8UiOq/VPmhKxpLBxjdtxIvYRsueycu8apA5m1OJo="

  func matches(_ identifier: String?) -> Bool {
    guard let identifier else { return false }
    return Data(SHA256.hash(data: Data(identifier.utf8))).base64EncodedString() == rawValue
  }

  @MainActor var isRunning: Bool {
    // isTerminated may synchronously contact Launch Services on the main
    // thread. Only ask for live state once the stable identifier matches.
    NSWorkspace.shared.runningApplications.contains { matches($0.bundleIdentifier) && !$0.isTerminated }
  }

  // runningApplications emits indexed changes even for helpers without a
  // Dock icon. Keep the full live check for incomplete or unindexed events.
  static func needsRecheck(_ change: NSKeyValueObservedChange<[NSRunningApplication]>) -> Bool {
    guard let count = change.indexes?.count, count > 0 else { return true }
    func relevant(_ apps: [NSRunningApplication]?) -> Bool {
      guard let apps, apps.count == count else { return true }
      return apps.contains { needsRecheck(bundle: $0.bundleIdentifier, name: $0.localizedName) }
    }
    switch change.kind {
    case .insertion: return relevant(change.newValue)
    case .removal: return relevant(change.oldValue)
    case .replacement: return relevant(change.newValue) || relevant(change.oldValue)
    default: return true
    }
  }

  static func needsRecheck(bundle: String?, name: String?) -> Bool {
    guard let bundle, !bundle.isEmpty, !mouse.matches(bundle) else { return true }
    #if !QIQIAO_STORE
      guard let name, !name.isEmpty else { return true }
      return LogiConflictDetector.conflict(bundle: bundle, name: name) != nil
    #else
      return false
    #endif
  }
}
