import AppKit
import Carbon.HIToolbox

// The receiving app handles the original keystroke. Advance only the exact
// prepared occurrence and never replace a newer pasteboard generation.
@MainActor @Observable final class QueueProgress {
  private(set) var active = false
  @ObservationIgnored private var monitor: Any?
  @ObservationIgnored private var pending: Task<Void, Never>?
  @ObservationIgnored private var revision: UUID?
  @ObservationIgnored private var version = -1

  func stop() {
    pending?.cancel()
    pending = nil
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    active = false
    revision = nil
  }

  func start(_ model: Model) {
    stop()
    guard !AppEnvironment.sandboxed, AXIsProcessTrusted(), PasteTarget.sessionActive,
      !model.queue.ids.isEmpty, !model.historyStorage.restoring, !model.clipMigration.busy
    else { model.say("连续粘贴不可用，请手动确认"); return }
    monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self, weak model] event in
      guard !event.isARepeat, event.keyCode == kVK_ANSI_V,
        event.modifierFlags.intersection([.control, .option, .shift, .command]) == .command
      else { return }
      MainActor.assumeIsolated {
        guard let self, let model, self.active else { return }
        self.observed(model)
      }
    }
    guard monitor != nil else { model.say("无法观察粘贴，请手动确认"); return }
    model.collectingCopies = false
    active = true
    prepare(model)
  }

  private func prepare(_ model: Model) {
    guard let id = model.queue.ids.first,
      let item = model.history.entries.first(where: { $0.id == id }), !item.expired(at: Date()),
      !model.historyStorage.restoring, !model.clipMigration.busy, PasteTarget.sessionActive,
      let change = model.copyForPaste(item)
    else { stop(); model.say("无法准备下一条，连续粘贴已停止"); return }
    model.queue.prepare(id, change: change)
    version = change
    revision = model.queue.revision
    model.say("已准备，去目标应用按 ⌘V")
  }

  private func observed(_ model: Model) {
    guard pending == nil, revision == model.queue.revision, model.queue.prepared != nil,
      version == NSPasteboard.general.changeCount, let target = PasteTarget()
    else { stop(); model.say("未确认粘贴，队列已保留"); return }
    pending = Task { [weak self, weak model] in
      do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
      guard let self, let model, self.active else { return }
      self.pending = nil
      guard target.stillFocused, self.revision == model.queue.revision,
        self.version == NSPasteboard.general.changeCount,
        model.queue.confirm(current: self.version)
      else { self.stop(); model.say("目标或剪贴板已改变，队列已保留"); return }
      if model.queue.ids.isEmpty {
        self.stop()
        model.say("已处理最后一次 ⌘V，可撤销出队")
      } else { self.prepare(model) }
    }
  }

  func reconcile(_ model: Model) {
    if active && (model.queue.prepared == nil || model.queue.revision != revision || model.collectingCopies) {
      stop()
    }
  }
}
