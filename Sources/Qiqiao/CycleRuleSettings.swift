import SwiftUI

@MainActor @Observable final class CycleRuleSettings {
  private(set) var value = CycleRules()
  private(set) var damaged = false
  var editing = false

  func open(_ defaults: UserDefaults = .standard) {
    do {
      value = try CycleRules.load(defaults)
      damaged = false
    } catch {
      value = CycleRules()
      damaged = true
    }
    editing = true
  }

  func commit(_ next: CycleRules, defaults: UserDefaults = .standard) throws {
    guard !damaged else { throw CocoaError(.fileReadCorruptFile) }
    // A second settings window or an external defaults change must not be
    // silently overwritten by an older editor.
    do {
      let current = try CycleRules.load(defaults)
      guard current == value else {
        value = current
        throw CocoaError(.fileWriteFileExists)
      }
      try next.save(defaults)
      value = next
    } catch {
      if (try? CycleRules.load(defaults)) == nil { damaged = true }
      throw error
    }
  }

  func reset(_ defaults: UserDefaults = .standard) {
    guard damaged else { return }
    if (try? CycleRules.load(defaults)) == nil { CycleRules.reset(defaults) }
    open(defaults)
  }

  #if PREVIEW_FIXTURES
    func fixture(damaged: Bool) throws {
      editing = true
      self.damaged = damaged
      if damaged { return }
      try value.add(CycleRule(bundle: "example.reader", name: "阅读器"))
      try value.add(CycleRule(bundle: "", name: "", title: "草稿"))
      try value.add(CycleRule(bundle: "example.draw", name: "绘图板", pause: true))
    }
  #endif
}

struct CycleRulePage: View {
  let model: Model
  let back: () -> Void
  private var state: CycleRuleSettings { model.cycleRules }

  var body: some View {
    CycleRuleEditor(
      rules: Binding(get: { state.value }, set: { next in
        do {
          try state.commit(next)
        } catch {
          model.say("例外未保存，请检查当前规则后重试")
        }
        model.shortcut.refreshCycleRules()
      }),
      damaged: state.damaged,
      close: back,
      reset: {
        state.reset()
        model.shortcut.refreshCycleRules()
      })
  }
}
