import ApplicationServices
import Foundation
import Testing
@testable import Qiqiao

@MainActor @Test func windowScanDropsTitlesIfAccessChangesDuringScan() {
  let catalog = Catalog()
  let window = Target(pid: -1, name: "A", detail: "private", appOnly: false)
  let launch = Date(timeIntervalSince1970: 100)
  let app = Target(pid: -2, name: "B", detail: "", appOnly: true, launched: launch)
  var calls = 0
  for access in [DesktopAccess.controls, .needsPermission, .sandbox] {
    catalog.finishWindowScan([window], authorization: access) {
      calls += 1
      return [app]
    }
    #expect(!catalog.loading)
    #expect(catalog.rows.count == 1)
    if access == .controls {
      #expect(catalog.rows.first?.id == window.id)
      #expect(calls == 0)
    } else {
      #expect(!catalog.trusted)
      #expect(catalog.rows.first?.pid == app.pid)
      #expect(catalog.rows.first?.launched == launch)
      #expect(catalog.rows.first?.appOnly == true)
      #expect(catalog.rows.first?.detail != window.detail)
    }
  }
  #expect(calls == 2)
}

@Test func mixedScanKeepsApplicationPreviewsWithoutInventingHandles() {
  let screen = CGRect(x: -800, y: 0, width: 800, height: 600)
  let left = WindowSurface(number: 2, pid: 12, bounds: screen)
  let right = WindowSurface(number: 3, pid: 12, bounds: screen.offsetBy(dx: 800, dy: 0))
  let unrelated = WindowSurface(number: 4, pid: 14, bounds: screen)
  let window = Target(pid: 14, name: "B", detail: "Doc", appOnly: false, bounds: screen)
  let app = Target(pid: 12, name: "A", detail: "", appOnly: true, launched: Date())
  let result = WindowSurface.attach([right, unrelated, left], to: [window, app])
  #expect(result.map(\.id) == [window.id, app.id])
  #expect(result[0].surfaces.isEmpty && result[0].detail == "Doc" && !result[0].appOnly)
  #expect(result[1].surfaces == [right, left] && result[1].appOnly)
  #expect(result[1].launched == app.launched && result[1].canPreview(page: 1))
  let filtered = WindowFilter(screenOnly: true).apply(result, screen: screen)
  #expect(filtered.map(\.id) == [window.id, app.id])
  #expect(filtered.last?.surfaces == [left])
  #expect(!WindowScope.regular.allows(result[1]))
  #expect(WindowSurface.attach([left, left], to: result)[1].surfaces.isEmpty)
  #expect(WindowSurface.attach([], to: result)[1].surfaces.isEmpty)
}

@MainActor @Test func clearingWhilePreparingApplicationFallbackCannotRestoreResults() async {
  let catalog = Catalog()
  let app = Target(pid: -1, name: "fixture", detail: "", appOnly: true)
  catalog.filters.desktopScope = .onScreen
  catalog.finishWindowScan([], authorization: .sandbox) { [app] }
  #expect(catalog.loading)
  catalog.clear()
  await Task.yield()
  #expect(!catalog.loading && catalog.rows.isEmpty)
}

@Test func windowListOnlyRetriesTransientReadOnce() {
  var calls = 0
  let recovered: [Int]? = WindowList.read {
    calls += 1
    return calls == 1 ? (.cannotComplete, [9]) : (.success, [1, 2])
  }
  #expect(recovered == [1, 2] && calls == 2)
  for error in [AXError.cannotComplete, .invalidUIElement, .apiDisabled, .attributeUnsupported, .noValue] {
    calls = 0
    let result: [Int]? = WindowList.read {
      calls += 1
      return (error, [9])
    }
    #expect(result == nil)
    #expect(calls == (error == .cannotComplete ? 2 : 1))
  }
}

@Test func windowListCancellationPreventsResampling() async {
  let task = Task {
    var calls = 0
    let rows: [Int]? = WindowList.read {
      calls += 1
      withUnsafeCurrentTask { $0?.cancel() }
      return (.cannotComplete, nil)
    }
    return rows == nil && calls == 1
  }
  #expect(await task.value)
}

@Test func cycleSnapshotPreservesOrderAndRejectsUnrelatedWindows() {
  let frame = CGRect(x: 50, y: 40, width: 190, height: 110)
  func item(_ number: UInt32, _ pid: pid_t, layer: Int = 0) -> [String: Any] {
    [kCGWindowOwnerPID as String: pid, kCGWindowNumber as String: number,
     kCGWindowLayer as String: layer, kCGWindowBounds as String: frame.dictionaryRepresentation]
  }
  let snapshot = [item(3, 4), item(2, 4, layer: 1), item(5, 2), item(1, 4)]
  let windows = WindowSurface.visible(owners: [4], snapshot: snapshot)
  #expect(windows.map(\.number) == [3, 1])
  #expect(windows.allSatisfy { $0.pid == 4 && $0.bounds == frame })
  #expect(WindowSurface.visible(owners: [4], snapshot: []).isEmpty)
}
