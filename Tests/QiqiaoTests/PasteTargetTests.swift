import AppKit
import Testing

@testable import Qiqiao

@Test func onlyPasteIntoOriginalTarget() {
  let guardrail = PasteCheck(pid: 16, change: 32)
  #expect(guardrail.allowed(front: 16, current: 32, focused: true, modifiers: []))
  #expect(!guardrail.allowed(front: 17, current: 32, focused: true, modifiers: []))
  #expect(!guardrail.allowed(front: 16, current: 33, focused: true, modifiers: []))
  #expect(!guardrail.allowed(front: 16, current: 32, focused: false, modifiers: []))
  #expect(!guardrail.allowed(front: 16, current: 32, focused: true, modifiers: .shift))
}
@Test @MainActor func pauseRequiresRecording() {
  let model = Model()
  model.pauseRecording(minutes: 15)
  #expect(model.resumeTime == nil)
  model.recording = true
  model.pauseRecording(minutes: 15)
  #expect(!model.recording && model.resumeTime != nil)
  model.record(false)
  #expect(model.resumeTime == nil)
}

@Test func pasteFocusRejectsAliasesMixedWindowsAndForeignOwners() throws {
  func sample(window: Int = 2, field: Int = 3, owner: Int? = 2, windowPID: pid_t = 7,
              fieldPID: pid_t = 7, role: String? = kAXWindowRole,
              fieldRole: String? = kAXTextAreaRole) -> PasteFocus<Int>? {
    PasteFocus(pid: 7, root: 1, window: window, field: field, owner: owner,
      windowPID: windowPID, fieldPID: fieldPID, windowRole: role, fieldRole: fieldRole)
  }
  let original = try #require(sample())
  #expect(sample() == original)
  #expect(sample(field: 4) != original)
  #expect(sample(window: 5, owner: 5) != original)
  #expect(sample(window: 1, owner: 1) == nil)
  #expect(sample(field: 1) == nil)
  #expect(sample(field: 2) == nil)
  #expect(sample(owner: 5) == nil)
  #expect(sample(owner: nil) == nil)
  #expect(sample(windowPID: 8) == nil)
  #expect(sample(fieldPID: 8) == nil)
  #expect(sample(role: kAXApplicationRole) == nil)
  #expect(sample(fieldRole: kAXApplicationRole) == nil)
  #expect(sample(fieldRole: nil) == nil)
}

@MainActor @Test func pasteFocusRejectsSecureAndUnreadableSubroles() throws {
  #expect(!PasteTarget.permitsSubrole(kAXSecureTextFieldSubrole as NSString))
  #expect(PasteTarget.permitsSubrole("AXSearchField" as NSString))
  #expect(!PasteTarget.permitsSubrole(NSNull()))
  for status in [AXError.attributeUnsupported, .noValue, .cannotComplete, .invalidUIElement] {
    var error = status
    let value = try #require(AXValueCreate(.axError, &error))
    #expect(PasteTarget.permitsSubrole(value) == (status == .attributeUnsupported || status == .noValue))
  }
}
