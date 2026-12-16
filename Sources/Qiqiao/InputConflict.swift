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
    NSWorkspace.shared.runningApplications.contains { !$0.isTerminated && matches($0.bundleIdentifier) }
  }
}
