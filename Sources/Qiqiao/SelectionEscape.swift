import AppKit
import Carbon

// Nonactivating selection panels can lose keyboard focus to another overlay.
// Reserve only unmodified Escape, and only for the duration of region selection.
@MainActor final class SelectionEscape {
  private var key: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private var cancel: (() -> Void)?
  private static var nextID: UInt32 = 0
  private var id: UInt32 = 0

  func start(_ cancel: @escaping () -> Void) {
    stop()
    self.cancel = cancel
    Self.nextID &+= 1
    id = Self.nextID
    var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let target = GetApplicationEventTarget()
    guard InstallEventHandler(target, { _, event, context in
      guard let event, let context else { return OSStatus(eventNotHandledErr) }
      var token = EventHotKeyID()
      guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
        nil, MemoryLayout<EventHotKeyID>.size, nil, &token) == noErr, token.signature == 0x51514553
      else { return OSStatus(eventNotHandledErr) }
      return MainActor.assumeIsolated {
        let owner = Unmanaged<SelectionEscape>.fromOpaque(context).takeUnretainedValue()
        guard owner.id == token.id else { return OSStatus(eventNotHandledErr) }
        owner.cancel?()
        return noErr
      }
    }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr,
      RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: 0x51514553, id: id),
        target, 0, &key) == noErr else { stop(); return }
  }

  func stop() {
    if let key { UnregisterEventHotKey(key) }
    if let handler { RemoveEventHandler(handler) }
    key = nil
    handler = nil
    cancel = nil
  }

  isolated deinit { stop() }
}
