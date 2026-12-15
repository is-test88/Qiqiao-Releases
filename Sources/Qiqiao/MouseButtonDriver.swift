import CoreGraphics
import Foundation

// Keep both accepted and passed-through downs. A second down must not turn a
// native drag into a shortcut just because a modifier was released meanwhile.
@MainActor final class MouseButtonPairing {
  private var decisions: [Int: Bool] = [:]
  private var perform: (@MainActor (Int) -> Bool)?
  private var interrupted: (@MainActor () -> Void)?

  init(perform: @escaping @MainActor (Int) -> Bool, interrupted: @escaping @MainActor () -> Void) {
    self.perform = perform
    self.interrupted = interrupted
  }

  func stop() {
    decisions.removeAll()
    perform = nil
    interrupted = nil
  }

  func consume(
    _ type: CGEventType, button: Int64, flags: CGEventFlags, pid: Int64, tag: Int64,
    subtype: Int64 = 0
  ) -> Bool {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      let notify = interrupted
      stop()
      notify?()
      return false
    }
    // Quartz hardware mouse events have no posting process or user data.
    // Ignore tablet events and never let a posted up finish a physical press.
    guard let perform, pid == 0, tag == 0, subtype == 0, (2...31).contains(button) else {
      return false
    }
    let key = Int(button)
    switch type {
    case .otherMouseDown:
      if let prior = decisions[key] { return prior }
      let modifiers: CGEventFlags = [
        .maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn,
        .maskHelp, .maskNumericPad, .maskAlphaShift,
      ]
      decisions[key] = false
      let handled = flags.intersection(modifiers).isEmpty && perform(key)
      // The action itself can stop this session.
      guard self.perform != nil, decisions[key] != nil else { return false }
      decisions[key] = handled
      return handled
    case .otherMouseDragged: return decisions[key] == true
    case .otherMouseUp: return decisions.removeValue(forKey: key) == true
    default: return false
    }
  }
}

@MainActor final class MouseButtonDriver {
  private var port: CFMachPort?
  private var source: CFRunLoopSource?
  private var session: MouseButtonPairing?

  isolated deinit { stop() }

  func start(
    perform: @escaping @MainActor (Int) -> Bool,
    interrupted: @escaping @MainActor () -> Void
  ) -> Bool {
    guard port == nil else { return false }
    let pairing = MouseButtonPairing(perform: perform) { [weak self] in
      self?.stop()
      interrupted()
    }
    let mask: CGEventMask = (1 << CGEventType.otherMouseDown.rawValue)
      | (1 << CGEventType.otherMouseDragged.rawValue) | (1 << CGEventType.otherMouseUp.rawValue)
    guard let tap = CGEvent.tapCreate(
      tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .defaultTap,
      eventsOfInterest: mask,
      callback: { _, type, event, context in
        guard let context else { return Unmanaged.passUnretained(event) }
        let consumed = MainActor.assumeIsolated {
          let pairing = Unmanaged<MouseButtonPairing>.fromOpaque(context).takeUnretainedValue()
          if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            return pairing.consume(type, button: 0, flags: [], pid: 0, tag: 0)
          }
          return pairing.consume(
            type, button: event.getIntegerValueField(.mouseEventButtonNumber), flags: event.flags,
            pid: event.getIntegerValueField(.eventSourceUnixProcessID),
            tag: event.getIntegerValueField(.eventSourceUserData),
            subtype: event.getIntegerValueField(.mouseEventSubtype))
        }
        return consumed ? nil : Unmanaged.passUnretained(event)
      }, userInfo: Unmanaged.passUnretained(pairing).toOpaque())
    else { return false }
    guard let runSource = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
      CFMachPortInvalidate(tap)
      return false
    }
    session = pairing
    source = runSource
    port = tap
    CFRunLoopAddSource(CFRunLoopGetMain(), runSource, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    guard CGEvent.tapIsEnabled(tap: tap) else {
      stop()
      return false
    }
    return true
  }

  func stop() {
    session?.stop()
    if let port {
      CGEvent.tapEnable(tap: port, enable: false)
      CFMachPortInvalidate(port)
    }
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    source = nil
    port = nil
    session = nil
  }
}
