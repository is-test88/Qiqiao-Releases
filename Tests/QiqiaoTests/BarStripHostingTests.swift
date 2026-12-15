import SwiftUI
import Testing

@testable import Qiqiao

@MainActor @Test func barStripLiveCardUpdatesWithoutRecreatingTheHost() async throws {
  let domain = "BarStripHostingTests." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: domain))
  defer { defaults.removePersistentDomain(forName: domain) }
  let source = Catalog()
  var layouts = BarProfiles()
  layouts.add(name: "测试", rules: BarRules(["arrOfAlwaysDisplay": (1...9).map { "工具 >>> test.\($0)" }]))
  source.installLayouts(layouts)
  let rows = (1...9).map { i in
    Target(pid: pid_t(i), name: "工具", detail: "", appOnly: true, bundle: "test.\(i)")
  }
  let strip = BarStrip(source: source, services: .init(
    apps: { rows }, access: { .sandbox }, scan: { _ in [] },
    valid: { _ in true }, activate: { _ in false }, press: { _ in false }
  ), defaults: defaults)
  strip.refresh()
  defer { strip.close() }
  let card = NSHostingView(rootView: BarStripCard(strip: strip))
  let window = Popup(contentRect: CGRect(x: 0, y: 0, width: 472, height: 124),
    styleMask: .borderless, backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  defer { window.close() }
  window.contentView = card
  try #require(strip.page.items.count == 8)
  for (setting, width) in [(BarStripSpacing.standard, 472), (.compact, 444), (.relaxed, 514), (.standard, 472)] {
    strip.setSpacing(setting)
    let expected = CGSize(width: width, height: 124)
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while card.fittingSize != expected && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
      card.layoutSubtreeIfNeeded()
    }
    #expect(card.fittingSize == expected)
    #expect(strip.page.items.count == 8)
  }
}

@MainActor @Test func collapsedStripUsesOwnerIconWhileStatusImageIsUnavailable() throws {
  _ = NSApplication.shared
  let app = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
  let start = try #require(app.processStartDate)
  func item(_ pending: Bool, _ date: Date) -> Target {
    Target(pid: app.processIdentifier, name: "很长的应用名称", detail: "", appOnly: pending,
           bundle: "com.apple.finder", launched: date)
  }
  let source = Catalog()
  var layouts = BarProfiles()
  layouts.add(name: "测试", rules: BarRules(["arrOfNormalHidden": ["测试 >>> com.apple.finder"]]))
  source.installLayouts(layouts)
  let pending = item(true, start)
  let strip = BarStrip(source: source, services: .init(
    apps: { [pending] }, access: { .sandbox }, scan: { _ in [] },
    valid: { _ in true }, activate: { _ in false }, press: { _ in false }
  ))
  guard !NSScreen.screens.isEmpty else { return }
  strip.present(reduced: true, collapsedOnly: true)
  defer { strip.close() }
  #expect(strip.icon(pending) != nil)
  #expect(strip.icon(item(false, start)) != nil)
  #expect(strip.icon(item(false, start.addingTimeInterval(1))) == nil)
  #expect(strip.height == 36)
}
