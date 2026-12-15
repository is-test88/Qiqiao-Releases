import Foundation
import Testing

@testable import Qiqiao

@Test func windowScopeSeparatesApplicationIdentityFromDocumentAndPID() {
  let first = Target(pid: 1, name: "文稿", detail: "A", appOnly: false, bundle: "demo.a")
  let second = Target(pid: 2, name: "文稿", detail: "B", appOnly: false, bundle: "demo.a")
  let reused = Target(pid: 1, name: "文稿", detail: "C", appOnly: false, bundle: "demo.b")
  let bare = Target(pid: 3, name: "文稿", detail: "", appOnly: true)
  let rows = [first, second, reused, bare]
  #expect(WindowFilter.applications(in: rows).count == 3)
  var filter = WindowFilter()
  filter.restrict(to: first)
  #expect(filter.apply(rows, screen: nil).map(\.id) == [first.id, second.id])
  filter.restrict(to: bare)
  #expect(filter.apply(rows, screen: nil).map(\.id) == [bare.id])
  filter.pid = nil
  #expect(filter.apply(rows, screen: nil).count == 4)
}

@Test func windowScopeSeparatesHiddenAppsFromMinimizedWindows() {
  let rect = CGRect(x: -20, y: 20, width: 100, height: 100)
  let hidden = Target(pid: 1, name: "隐藏", detail: "", appOnly: true, hidden: true)
  let small = Target(pid: 2, name: "最小化", detail: "", appOnly: false, minimized: true, bounds: rect)
  let both = Target(
    pid: 3, name: "两者", detail: "", appOnly: false, minimized: true, bounds: rect, hidden: true)
  let rows = [hidden, small, both]
  var filter = WindowFilter(visibility: .hidden)
  #expect(filter.apply(rows, screen: nil).map(\.pid) == [1, 3])
  filter.display = .menuBar
  #expect(filter.apply(rows, screen: rect).map(\.pid) == [3])
  filter.visibility = .visible
  filter.windowScope = .minimized
  #expect(filter.apply(rows, screen: rect).map(\.pid) == [2])
}

@Test func windowScopeOnlyExposesOwnedPagesWithPositiveOverlap() {
  let rect = CGRect(x: -100, y: 0, width: 100, height: 100)
  let row = Target(
    pid: 1, name: "文稿", detail: "", appOnly: true,
    surfaces: [
      WindowSurface(number: 1, pid: 1, bounds: rect.offsetBy(dx: 100, dy: 0)),
      WindowSurface(number: 2, pid: 1, bounds: rect.offsetBy(dx: 99, dy: 0)),
      WindowSurface(number: 3, pid: 2, bounds: rect),
    ])
  var filter = WindowFilter(display: .menuBar)
  filter.screenOnly = true
  #expect(filter.display == .menuBar)
  #expect(filter.apply([row], screen: rect).first?.surfaces.map(\.number) == [2])
  #expect(filter.apply([row], screen: nil).isEmpty)
  filter.screenOnly = false
  #expect(filter.display == .all)
  #expect(filter.apply([row], screen: nil).first?.surfaces.count == 3)
  filter.screenOnly = true
  #expect(filter.display == .pointer)
}

@Test func windowScopeRequiresPositiveEvidenceForEachSelectedState() {
  let normal = Target(pid: 1, name: "示例", detail: "A", appOnly: false, fullScreen: false)
  let full = Target(pid: 1, name: "示例", detail: "B", appOnly: false, fullScreen: true)
  let mini = Target(pid: 1, name: "示例", detail: "C", appOnly: false, minimized: true, fullScreen: false)
  let app = Target(pid: 2, name: "应用", detail: "D", appOnly: true)
  let unknown = Target(pid: 3, name: "文稿", detail: "E", appOnly: false, minimizedKnown: false)
  let partial = Target(pid: 4, name: "文稿", detail: "F", appOnly: false, minimizedKnown: false, fullScreen: false)
  let rows = [normal, full, mini, app, unknown, partial]
  let expected: [WindowScope: String] = [
    .all: "ABCDEF", .regular: "A", .fullScreen: "B", .minimized: "C",
    .excludeMinimized: "AB", .excludeFullScreen: "ACF",
  ]
  for scope in WindowScope.allCases {
    let matches = WindowFilter(windowScope: scope).apply(rows, screen: nil)
    #expect(matches.map(\.detail).joined() == expected[scope])
  }
}
