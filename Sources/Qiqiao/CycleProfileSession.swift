import AppKit
import Observation
import UniformTypeIdentifiers

@MainActor @Observable final class CycleProfileSession {
  private let defaults: UserDefaults
  private let changed: () -> Void
  private(set) var value = CycleProfile()
  private(set) var pending: CycleProfile?
  private var previous: CycleProfile?
  private(set) var resetting = false
  private(set) var damaged = false
  private(set) var busy = false
  private(set) var error = ""
  private(set) var message = ""
  private(set) var editing = false
  private var generation = UUID()
  var undoAvailable: Bool { previous != nil && !damaged && !busy && pending == nil }

  init(defaults: UserDefaults = .standard, changed: @escaping () -> Void) {
    self.defaults = defaults
    self.changed = changed
  }

  func open() {
    guard !busy else { return }
    cancel()
    editing = true
    do {
      let current = try CycleProfile.read(defaults)
      if current != value { previous = nil }
      value = current
      damaged = false
    } catch {
      damaged = true
      previous = nil
      self.error = "设置无法读取，已保留原数据。请检查切换例外或用原版本恢复"
    }
  }

  func close() {
    editing = false
    generation = UUID()
    cancel()
  }

  func cancel() {
    pending = nil
    resetting = false
    message = ""
    error = ""
  }

  func select(_ appearance: CycleAppearance) {
    guard !busy, !damaged, pending == nil else { return }
    var next = value
    next.appearance = appearance
    commit(next, notice: "下次切换时生效")
  }

  func stage(_ next: CycleProfile) {
    guard !busy, !damaged, pending == nil else { return }
    cancel()
    guard next != value else {
      message = "与当前设置相同，无需更改"
      return
    }
    pending = next
  }

  func requestReset() {
    guard pending == nil else { return }
    stage(CycleProfile())
    resetting = pending != nil
  }

  func confirm() {
    guard !busy, !damaged, let next = pending else { return }
    commit(next, notice: resetting ? "已恢复切换默认设置" : "已导入切换设置")
  }

  func undo() {
    guard undoAvailable, let previous else { return }
    commit(previous, notice: "已撤销上次更改", undo: true)
  }

  private func commit(_ next: CycleProfile, notice: String, undo: Bool = false) {
    cancel()
    guard next != value else { return }
    do {
      try next.apply(replacing: value, to: defaults)
      previous = undo ? nil : value
      value = next
      message = notice
      changed()
    } catch CycleProfile.Failure.rollback {
      open()
      previous = nil
      self.error = "保存失败，无法确认已恢复。请检查切换设置和例外"
      changed()
    } catch {
      open()
      if !damaged { self.error = "设置已变化或保存失败，请核对后重试" }
    }
  }

  func chooseFile() {
    guard editing, !busy, !damaged, pending == nil else { return }
    let token = generation
    cancel()
    busy = true
    let picker = NSOpenPanel()
    picker.allowedContentTypes = [.json]
    picker.resolvesAliases = false
    picker.message = "请选择七巧导出的切换设置原文件。核对并确认后才会替换。"
    guard picker.runModal() == .OK, let url = picker.url, token == generation else {
      busy = false
      return
    }
    Task {
      let result = await Task.detached { Result { try CycleProfileFile.read(url) } }.value
      busy = false
      guard token == generation, editing else { return }
      do { stage(try result.get()) } catch { self.error = "无法导入，请选择七巧导出的本地 JSON 原文件（最多 256 KB）" }
    }
  }

  func exportFile() {
    guard editing, !busy, !damaged, pending == nil else { return }
    cancel()
    let token = generation
    let snapshot = value
    busy = true
    let picker = NSSavePanel()
    picker.allowedContentTypes = [.json]
    picker.nameFieldStringValue = "七巧窗口切换.json"
    picker.message = "导出明文设置，含例外应用名称、标识和标题关键词。分享前请检查。"
    guard picker.runModal() == .OK, let url = picker.url, token == generation else {
      busy = false
      return
    }
    do {
      guard try CycleProfile.read(defaults) == snapshot else { throw CocoaError(.fileWriteUnknown) }
      let target = try CycleProfileFile.destination(url)
      Task {
        let result = await Task.detached {
          Result { try CycleProfileFile.write(snapshot, to: target) }
        }.value
        busy = false
        guard token == generation, editing else { return }
        do {
          try result.get()
          message = "已导出明文设置，分享前请检查"
        } catch { self.error = "无法确认导出，请检查目标并另存为新文件" }
      }
    } catch {
      busy = false
      open()
      if !damaged { self.error = "设置或目标已变化，请检查后另存为新文件" }
    }
  }

  #if PREVIEW_FIXTURES
    func fixture(importing: Bool) throws {
      editing = true
      value = CycleProfile()
      value.appearance.delay = .short
      try value.rules.add(CycleRule(bundle: "example.reader", name: "阅读器"))
      if importing {
        var next = CycleProfile()
        next.appearance.theme = .night
        next.appearance.windowScope = .excludeFullScreen
        next.appearance.delay = .normal
        next.order = .newest
        try next.rules.add(CycleRule(bundle: "", name: "", title: "草稿"))
        try next.rules.add(CycleRule(bundle: "example.draw", name: "绘图板", pause: true))
        stage(next)
      }
    }
  #endif
}
