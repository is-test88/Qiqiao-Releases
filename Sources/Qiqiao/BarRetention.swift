import Foundation
import Observation

extension BarArchiveStore {
  func readLayouts() throws -> BarProfiles? {
    try load().map { try BarProfiles.restore($0) }
  }

  func writeLayouts(_ layouts: BarProfiles) throws {
    try save(layouts.archiveData())
  }
}

@MainActor @Observable final class BarRetention {
  enum Mode: Equatable { case session, automatic, failed, blocked, damaged, conflict }
  private(set) var mode = Mode.session
  private(set) var busy = false
  private(set) var error = ""
  private(set) var unsaved = false
  private(set) var temporary = false
  private(set) var replacing = false
  private let store: BarArchiveStore
  private let preferences: UserDefaults?
  private static let sessionOnly = "bar.groups.sessionOnly.v1"
  private(set) var hasArchive = false
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var pending: BarProfiles?

  init(store: BarArchiveStore? = nil, preferences: UserDefaults? = nil) {
    self.preferences = preferences ?? (store == nil ? .standard : nil)
    let namespace = Bundle.main.bundleIdentifier ?? "local.qiqiao.preview"
    self.store =
      store
      ?? BarArchiveStore(
        directory: URL.applicationSupportDirectory.appendingPathComponent(
          namespace, isDirectory: true))
  }

  // Successful saves and startup reads require no user action.
  var needsSaveAttention: Bool { mode != .automatic && !replacing }

  var blocksList: Bool {
    replacing || (!temporary && (mode == .damaged || mode == .blocked))
  }
  #if PREVIEW_FIXTURES
    func previewStorage(damaged: Bool) {
      if damaged { reportDamage() } else { mode = .automatic }
    }
  #endif
  private func reportDamage() {
    fail(.damaged, "分组存档未通过校验，已暂停写入。请检查备份。")
  }
  func continueTemporarily() { temporary = true }

  func restore(_ catalog: Catalog) {
    guard !busy else { return }
    busy = true
    replacing = true
    let revision = catalog.barLibrary.revision
    task = Task {
      defer {
        busy = false
        replacing = false
      }
      do {
        let layouts = try await store.readLayouts()
        guard revision == catalog.barLibrary.revision else { throw StoreError.changed }
        catalog.installLayouts(layouts ?? BarProfiles())
        hasArchive = layouts != nil
        // An empty installation starts saving on the first real edit. A confirmed
        // opt-out survives relaunch, even though deleting the archive leaves no file.
        mode = !hasArchive && preferences?.bool(forKey: Self.sessionOnly) == true ? .session : .automatic
        unsaved = false
        temporary = false
        error = ""
      } catch StoreError.incompatible {
        fail(.blocked, "分组由更新版本保存，请使用新版七巧打开。原档已保留。")
      } catch StoreError.key {
        fail(.blocked, "无法读取分组密钥，原档已保留。请检查本机备份或暂用新分组。")
      } catch StoreError.damaged {
        reportDamage()
      } catch StoreError.changed {
        fail(.blocked, "分组在读取期间发生变化，已暂停写入。请重新载入。")
      } catch {
        fail(.blocked, "无法读取分组，已暂停写入。请稍后重试。")
      }
    }
  }

  private func fail(_ state: Mode, _ message: String) {
    pending = nil
    mode = state
    error = message
  }
  private func conflict() {
    fail(.conflict, "存档或列表已变化，已暂停保存。请先导出需要保留的方案，再重新载入。")
  }

  func edited(_ layouts: BarProfiles) {
    guard !replacing else { return }
    if mode == .automatic { save(layouts) }
  }

  func save(_ layouts: BarProfiles) {
    guard !replacing, mode == .automatic || mode == .session || mode == .failed else { return }
    mode = .automatic
    unsaved = true
    pending = layouts
    guard !busy else { return }
    busy = true
    task = Task {
      defer { busy = false }
      while let next = pending {
        pending = nil
        do {
          try await store.writeLayouts(next)
          if !hasArchive {
            hasArchive = true
            preferences?.removeObject(forKey: Self.sessionOnly)
          }
          error = ""
        } catch StoreError.changed {
          conflict()
          return
        } catch {
          fail(.failed, "分组未保存。请检查存储权限和可用空间后重试，或先导出。")
          return
        }
      }
      unsaved = false
    }
  }

  // Keep the current working copy, but never recreate an erased file on the next edit.
  func erase() {
    guard !busy, mode == .automatic || mode == .damaged || mode == .failed else { return }
    busy = true
    replacing = true
    task = Task {
      defer {
        busy = false
        replacing = false
      }
      do {
        try await store.erase()
        preferences?.set(true, forKey: Self.sessionOnly)
        hasArchive = false
        mode = .session
        unsaved = false
        temporary = false
        error = ""
      } catch StoreError.changed {
        conflict()
      } catch {
        fail(.blocked, "未能确认删除，请重新载入检查。")
      }
    }
  }

  func drain() async {
    while busy { await task?.value }
  }
}
