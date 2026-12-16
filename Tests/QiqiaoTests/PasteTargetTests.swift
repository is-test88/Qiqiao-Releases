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

@MainActor @Test func pasteFocusRecognizesSecureAndRejectsUnreadableSubroles() throws {
  #expect(PasteTarget.readableSubrole(kAXSecureTextFieldSubrole as NSString))
  #expect(PasteTarget.readableSubrole("AXSearchField" as NSString))
  #expect(!PasteTarget.readableSubrole(NSNull()))
  for status in [AXError.attributeUnsupported, .noValue, .cannotComplete, .invalidUIElement] {
    var error = status
    let value = try #require(AXValueCreate(.axError, &error))
    #expect(PasteTarget.readableSubrole(value) == (status == .attributeUnsupported || status == .noValue))
  }
}

@Test func pickerRequiresStableWindowAndExplicitMissingFocus() {
  typealias Anchor = PasteAnchor<Int>
  func anchor(_ window: Int, role: String? = kAXWindowRole, error: AXError = .noValue,
              picker: Bool = true) -> Anchor? {
    Anchor.windowOnly(window, root: 1, role: role, missing: error, picker: picker)
  }
  #expect(anchor(2) == .window(2))
  #expect(anchor(2)?.requiresForeground == true)
  #expect(anchor(2) != anchor(3))
  #expect(anchor(1) == nil)
  #expect(anchor(2, role: kAXApplicationRole) == nil)
  #expect(anchor(2, picker: false) == nil)
  #expect(anchor(2, error: .attributeUnsupported) == .window(2))
  #expect(anchor(2, error: .attributeUnsupported, picker: false) == nil)
  for error in [AXError.cannotComplete, .invalidUIElement, .apiDisabled, .failure, .success] {
    #expect(anchor(2, error: error) == nil)
  }
}

@Test func protectedFieldsRequireAnExplicitPickerChoiceWithTheSameFocus() throws {
  typealias Anchor = PasteAnchor<Int>
  func field(_ id: Int) throws -> PasteFocus<Int> {
    try #require(PasteFocus(pid: 10, root: 1, window: 2, field: id, owner: 2,
      windowPID: 10, fieldPID: 10, windowRole: kAXWindowRole, fieldRole: kAXTextFieldRole))
  }
  let first = try field(3)
  let other = try field(4)
  let choice = try #require(Anchor.anchored(first, picker: true, protected: true))
  #expect(choice.directOnly && choice.requiresForeground)
  #expect(choice != .direct(other))
  #expect(choice != .window(2))
  #expect(Anchor.anchored(first, picker: false, protected: true) == nil)
  #expect(Anchor.anchored(first, picker: false, protected: false) == .field(first))
}
