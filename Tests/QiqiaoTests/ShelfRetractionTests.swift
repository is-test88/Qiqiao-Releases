import AppKit
import Testing

@testable import Qiqiao

@MainActor private func withHidePolicy(_ run: (ShelfAutoHide) async throws -> Void) async throws {
  let name = "local.qiqiao.hide." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  try await run(ShelfAutoHide(defaults: defaults))
}

@Test @MainActor func retractOnlyForCurrentConfirmedCopy() async throws {
  try await withHidePolicy { settings in
    settings.afterCopy = false
    let lifecycle = ShelfRetraction()
    let source = ShelfDrag.Handle()
    source.onDrag = lifecycle.drag
    var count = 0
    lifecycle.hide = { count += 1 }
    var page = ShelfDeck.Page(name: "临时样例")
    lifecycle.update(.init(page, settings))
    source.begin(1)
    source.end(1, operation: .copy)
    settings.afterCopy = true
    lifecycle.update(.init(page, settings))
    for op: NSDragOperation in [[], .move, .link, [.move, .copy]] {
      source.begin(2)
      source.end(2, operation: op)
    }
    source.begin(3)
    page.shelf.urls.append(URL(fileURLWithPath: "/synthetic"))
    lifecycle.update(.init(page, settings))
    source.end(3, operation: .copy)
    page.pinned = true
    lifecycle.update(.init(page, settings))
    source.begin(4)
    source.end(4, operation: .copy)
    page.pinned = false
    lifecycle.update(.init(page, settings))
    source.begin(5)
    lifecycle.present(temporary: false)
    source.end(5, operation: .copy)
    #expect(count == 0)
    source.begin(6)
    source.end(6, operation: .copy)
    source.end(6, operation: .copy)
    #expect(count == 1)
    source.begin(7)
    lifecycle.invalidate()
    source.end(7, operation: .copy)
    #expect(count == 1)
  }
}

@Test @MainActor func retractIdleHonorsWorkAndCancelsStaleDeadline() async throws {
  try await withHidePolicy { settings in
    settings.delay = 15
    var page = ShelfDeck.Page(name: "临时样例")
    let lifecycle = ShelfRetraction { seconds in
      #expect(seconds == 15)
      try await Task.sleep(for: .milliseconds(15))
    }
    var hidden = 0
    lifecycle.hide = { hidden += 1 }
    lifecycle.update(.init(page, settings))
    lifecycle.pointer(true)
    try await Task.sleep(for: .milliseconds(35))
    lifecycle.pointer(false)
    lifecycle.receiving(true)
    try await Task.sleep(for: .milliseconds(35))
    lifecycle.receiving(false)
    lifecycle.present(temporary: true)
    try await Task.sleep(for: .milliseconds(35))
    lifecycle.present(temporary: false)
    lifecycle.drag(true, [])
    try await Task.sleep(for: .milliseconds(35))
    lifecycle.drag(false, [])
    page.pinned = true
    lifecycle.update(.init(page, settings))
    try await Task.sleep(for: .milliseconds(35))
    page.pinned = false
    lifecycle.busy = { true }
    lifecycle.update(.init(page, settings))
    try await Task.sleep(for: .milliseconds(50))
    #expect(hidden == 0)
    lifecycle.busy = { false }
    for _ in 0..<100 where hidden == 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(hidden == 1)
    lifecycle.present(temporary: false)
    lifecycle.invalidate()
    try await Task.sleep(for: .milliseconds(35))
    #expect(hidden == 1)
  }
}
