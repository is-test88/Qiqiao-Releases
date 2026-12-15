import Foundation
import Testing

@testable import Qiqiao

@MainActor private final class StripFixture {
  let source = Catalog()
  private let suite = "BarStripTests." + UUID().uuidString

  deinit { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

  let visible = Target(pid: 4101, name: "文稿", detail: "", appOnly: true,
    bundle: "sample.doc", launched: Date(timeIntervalSince1970: 123))
  let secret = Target(pid: 4102, name: "私密", detail: "", appOnly: true,
    bundle: "sample.secret", launched: Date(timeIntervalSince1970: 124))
  var access = DesktopAccess.controls
  var valid = true
  var scans = [[String]]()
  var activated = [UUID]()
  var pressed = [UUID]()
  var iconsPerApp = 1
  var holdScan = false
  var suspended: CheckedContinuation<Void, Never>?
  var scanCancelled: Bool?
  var scanStarted: AsyncStream<Int>.Continuation?

  func install(hidingDocument: Bool = false) {
    var hidden = ["私密 >>> SAMPLE.SECRET"]
    if hidingDocument { hidden.append("文稿 >>> sample.doc") }
    var layouts = BarProfiles()
    layouts.add(name: "工作", rules: BarRules([
      "arrOfNormalHidden": ["文稿 >>> sample.doc", "私密 >>> sample.secret"],
      "arrOfForEverHidden": hidden,
    ]))
    source.installLayouts(layouts)
  }

  func makeStrip() -> BarStrip {
    install()
    return BarStrip(source: source, services: .init(
      apps: { [self] in [secret, visible] },
      access: { [self] in access },
      scan: { [self] apps in
        scans.append(apps.map(\.bundle))
        if holdScan {
          holdScan = false
          await withCheckedContinuation {
            suspended = $0
            scanStarted?.yield(scans.count)
          }
        } else {
          scanStarted?.yield(scans.count)
        }
        // A non-cooperative AX call may still return results after cancellation.
        scanCancelled = Task.isCancelled
        return apps.flatMap { app in
          (0..<iconsPerApp).map { index in
            Target(pid: app.pid, name: app.name, detail: "图标 \(index + 1)", appOnly: false,
              bundle: app.bundle, launched: app.launched)
          }
        }
      },
      valid: { [self] row in valid && row.pid == visible.pid && row.bundle == visible.bundle },
      activate: { [self] row in activated.append(row.id); return true },
      press: { [self] row in pressed.append(row.id); return true }
    ), defaults: UserDefaults(suiteName: suite)!)
  }

  func releaseScan() {
    let continuation = suspended
    suspended = nil
    continuation?.resume()
  }
}

@MainActor @Test func barStripScansOnlyPublicOwnersAndKeepsPinnedActions() async throws {
  let fixture = StripFixture()
  let strip = fixture.makeStrip()
  defer { strip.close() }
  strip.refresh()
  await strip.wait()
  #expect(!fixture.scans.isEmpty)
  #expect(fixture.scans.allSatisfy { $0 == [fixture.visible.bundle] })
  #expect(strip.page.items.map(\.bundle) == [fixture.visible.bundle])
  let icon = try #require(strip.page.items.first)
  try #require(!icon.appOnly)
  if !strip.pinned { strip.togglePin() }
  strip.open(icon, application: false)
  await strip.wait()
  #expect(fixture.pressed == [icon.id])
  #expect(fixture.activated.isEmpty)
  #expect(strip.pinned)
  let current = try #require(strip.page.items.first)
  strip.open(current, application: true)
  await strip.wait()
  #expect(fixture.activated == [current.id])
  #expect(fixture.pressed == [icon.id])
  #expect(strip.pinned && !strip.page.items.isEmpty)
}

@MainActor @Test func barStripSandboxUsesOnlyApplicationActivation() async throws {
  let fixture = StripFixture()
  fixture.access = .sandbox
  let strip = fixture.makeStrip()
  defer { strip.close() }
  strip.refresh()
  await strip.wait()
  #expect(strip.page.items.map(\.bundle) == [fixture.visible.bundle])
  let row = try #require(strip.page.items.first)
  try #require(row.appOnly)
  strip.open(row, application: row.appOnly)
  await strip.wait()
  #expect(fixture.activated == [row.id])
  #expect(fixture.scans.isEmpty && fixture.pressed.isEmpty)
}

@MainActor @Test func barStripRejectsPreviousScanAndNewlyPrivateOwner() async throws {
  let fixture = StripFixture()
  let strip = fixture.makeStrip()
  defer { strip.close() }
  strip.refresh()
  await strip.wait()
  let old = try #require(strip.page.items.first)
  strip.refresh()
  await strip.wait()
  let fresh = try #require(strip.page.items.first)
  try #require(old.id != fresh.id && old.pid == fresh.pid)
  strip.open(old, application: false)
  await strip.wait()
  #expect(fixture.pressed.isEmpty && fixture.activated.isEmpty)
  let beforeEdit = try #require(strip.page.items.first)
  fixture.install(hidingDocument: true)
  strip.open(beforeEdit, application: true)
  await strip.wait()
  #expect(fixture.pressed.isEmpty && fixture.activated.isEmpty)
  strip.refresh()
  await strip.wait()
  #expect(strip.page.items.isEmpty)
}

@MainActor @Test(arguments: [false, true])
func barStripRejectsInvalidProcessOrRevokedIconAccess(revoked: Bool) async throws {
  let fixture = StripFixture()
  let strip = fixture.makeStrip()
  defer { strip.close() }
  strip.refresh()
  await strip.wait()
  let icon = try #require(strip.page.items.first)
  try #require(!icon.appOnly)
  if revoked { fixture.access = .needsPermission } else { fixture.valid = false }
  strip.open(icon, application: false)
  await strip.wait()
  #expect(fixture.pressed.isEmpty && fixture.activated.isEmpty)
}

@MainActor @Test func barStripCloseDiscardsLateScan() async throws {
  let fixture = StripFixture()
  fixture.holdScan = true
  let strip = fixture.makeStrip()
  defer { strip.close(); fixture.releaseScan() }
  strip.refresh()
  let deadline = ContinuousClock.now.advanced(by: .seconds(5))
  while fixture.suspended == nil && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  try #require(fixture.suspended != nil)
  strip.close()
  #expect(strip.page.items.isEmpty)
  fixture.releaseScan()
  let completion = ContinuousClock.now.advanced(by: .seconds(5))
  while fixture.scanCancelled == nil && ContinuousClock.now < completion {
    try await Task.sleep(for: .milliseconds(10))
  }
  await strip.wait()
  #expect(fixture.scanCancelled == true)
  #expect(strip.page.items.isEmpty)
  #expect(fixture.pressed.isEmpty && fixture.activated.isEmpty)
}

@MainActor @Test func barStripRevalidatesAfterSchedulingAction() async throws {
  let fixture = StripFixture()
  let strip = fixture.makeStrip()
  defer { strip.close() }
  strip.refresh()
  await strip.wait()
  let item = try #require(strip.page.items.first)
  strip.open(item, application: true)
  fixture.install(hidingDocument: true)
  await strip.wait()
  #expect(fixture.activated.isEmpty && fixture.pressed.isEmpty)
  #expect(strip.page.items.isEmpty && !strip.loading)
}

@MainActor @Test func barStripClearsBeforeReturningToManagement() async throws {
  let fixture = StripFixture()
  let strip = fixture.makeStrip()
  strip.refresh()
  await strip.wait()
  try #require(!strip.page.items.isEmpty)
  strip.togglePin()
  var cleared = false
  strip.showManagement = { [weak strip] in
    cleared = strip?.page.items.isEmpty == true && strip?.pinned == false
  }
  strip.manage()
  #expect(cleared)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func barStripLayoutEditReplacesPendingScan() async throws {
  let fixture = StripFixture()
  fixture.holdScan = true
  let (starts, signal) = AsyncStream<Int>.makeStream()
  fixture.scanStarted = signal
  var events = starts.makeAsyncIterator()
  let strip = fixture.makeStrip()
  defer { signal.finish(); strip.close(); fixture.releaseScan() }
  fixture.source.barLayoutChanged = { [weak strip] in strip?.changed() }
  strip.refresh()
  let initial = await events.next()
  try #require(initial == 1)
  try #require(fixture.suspended != nil)
  #expect(strip.page.items.first?.appOnly == true)
  fixture.install(hidingDocument: true)
  fixture.install()
  fixture.releaseScan()
  // changed() schedules a debounced refresh. Until that scan starts, wait()
  // has no current task to join, even though the layout edit is pending.
  let replacement = await events.next()
  try #require(replacement == 2)
  await strip.wait()
  #expect(fixture.scans.count == 2)
  #expect(strip.page.items.first?.appOnly == false)
}

@MainActor @Test(arguments: [true, false])
func barStripSuspendsUntilCaptureEnds(closed: Bool) async throws {
  let fixture = StripFixture()
  let strip = fixture.makeStrip()
  defer { strip.close() }
  strip.refresh()
  await strip.wait()
  let row = try #require(strip.page.items.first)
  strip.togglePin()
  strip.captureChanged(true)
  strip.changed()
  strip.refresh()
  strip.open(row, application: true)
  await strip.wait()
  #expect(strip.page.items.isEmpty && fixture.activated.isEmpty && fixture.scans.count == 1)
  if closed { strip.close() }
  strip.captureChanged(false)
  await strip.wait()
  #expect(strip.page.items.isEmpty == closed)
  #expect(fixture.scans.count == (closed ? 1 : 2))
}

@MainActor @Test func barStripPinnedActivationDuringScanStillRestoresIcon() async throws {
  let fixture = StripFixture()
  fixture.holdScan = true
  let strip = fixture.makeStrip()
  defer { strip.close(); fixture.releaseScan() }
  strip.togglePin()
  strip.refresh()
  let deadline = ContinuousClock.now.advanced(by: .seconds(4))
  while fixture.suspended == nil && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  try #require(fixture.suspended != nil)
  let fallback = try #require(strip.page.items.first)
  try #require(fallback.appOnly)
  strip.open(fallback, application: true)
  let activationDeadline = ContinuousClock.now.advanced(by: .seconds(1))
  while fixture.activated.isEmpty && ContinuousClock.now < activationDeadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  try #require(fixture.activated == [fallback.id])
  fixture.releaseScan()
  await strip.wait()
  #expect(strip.pinned && !strip.loading)
  let icon = try #require(strip.page.items.first)
  try #require(!icon.appOnly && icon.bundle == fallback.bundle)
  strip.open(icon, application: false)
  await strip.wait()
  #expect(fixture.pressed == [icon.id] && fixture.activated == [fallback.id])
}

@MainActor @Test func barStripRefreshKeepsPageAcrossTemporaryApplicationFallback() async throws {
  let fixture = StripFixture()
  fixture.iconsPerApp = 9
  let strip = fixture.makeStrip()
  defer { strip.close() }
  strip.refresh()
  await strip.wait()
  try #require(strip.page.pages == 2)
  strip.turn(1)
  let ninth = try #require(strip.page.items.first)
  try #require(strip.page.page == 1 && ninth.detail == "图标 9")
  strip.refresh()
  await strip.wait()
  #expect(strip.page.pages == 2 && strip.page.page == 1)
  #expect(strip.page.items.map(\.detail) == [ninth.detail])
  #expect(strip.page.items.first?.id != ninth.id)
}

@MainActor @Test func barStripPinnedSpacingChangesPreserveLiveTargetsAndPersist() async throws {
  let fixture = StripFixture()
  fixture.iconsPerApp = 17
  let strip = fixture.makeStrip()
  defer { strip.close() }
  let wide = CGRect(x: -1600, y: -800, width: 1440, height: 800)
  strip.reflow(in: wide)
  strip.togglePin()
  strip.refresh()
  await strip.wait()
  strip.turn(1)
  try #require(strip.page.page == 1 && strip.spacing == .standard)
  let original = strip.page.items.map(\.id)
  let standard = strip.width
  strip.setSpacing(.compact)
  #expect(strip.width < standard && strip.spacing == .compact)
  strip.setSpacing(.relaxed)
  strip.setSpacing(.relaxed)
  await strip.wait()
  #expect(strip.width > standard && strip.spacing == .relaxed)
  #expect(strip.pinned && strip.page.page == 1 && strip.page.items.map(\.id) == original)
  let icon = try #require(strip.page.items.first)
  strip.open(icon, application: false)
  await strip.wait()
  #expect(fixture.pressed == [icon.id] && fixture.scans.count == 1)
  strip.close()

  let reopened = fixture.makeStrip()
  defer { reopened.close() }
  reopened.reflow(in: wide)
  #expect(reopened.spacing == .relaxed && reopened.width > standard)
  reopened.setSpacing(.standard)
  let reset = fixture.makeStrip()
  defer { reset.close() }
  reset.reflow(in: wide)
  #expect(reset.spacing == .standard && reset.width == standard)
  #expect(fixture.scans.count == 1)
}

@MainActor @Test func barStripSpacingDuringScanPreservesPendingIconPage() async throws {
  let fixture = StripFixture()
  fixture.iconsPerApp = 17
  let strip = fixture.makeStrip()
  defer { strip.close(); fixture.releaseScan() }
  strip.reflow(in: CGRect(x: 0, y: 0, width: 1280, height: 800))
  strip.togglePin()
  strip.refresh()
  await strip.wait()
  strip.turn(1)
  let original = strip.page.items.map(\.detail)
  try #require(strip.page.page == 1 && !original.isEmpty)

  fixture.holdScan = true
  strip.refresh()
  let deadline = ContinuousClock.now.advanced(by: .seconds(4))
  while fixture.suspended == nil && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  try #require(fixture.suspended != nil && strip.page.items.first?.appOnly == true)
  strip.setSpacing(.relaxed)
  #expect(strip.pinned && strip.loading && fixture.scans.count == 2)
  fixture.releaseScan()
  await strip.wait()
  #expect(fixture.scanCancelled == false && fixture.scans.count == 2)
  #expect(strip.page.page == 1 && strip.page.items.map(\.detail) == original)
  #expect(strip.pinned && strip.spacing == .relaxed && !strip.loading)
}

@MainActor @Test func barStripNarrowReflowKeepsOriginalLeadingIconInView() async throws {
  let fixture = StripFixture()
  fixture.iconsPerApp = 41
  let strip = fixture.makeStrip()
  defer { strip.close() }
  strip.setSpacing(.relaxed)
  strip.reflow(in: CGRect(x: 0, y: 0, width: 1440, height: 900))
  strip.togglePin()
  strip.refresh()
  await strip.wait()
  for _ in 0..<4 { strip.turn(1) }
  try #require(strip.page.page == 4 && strip.capacity == 8)
  let leading = try #require(strip.page.items.first)
  let offset = strip.page.page * strip.capacity
  let narrow = CGRect(x: -420, y: -600, width: 420, height: 600)
  strip.reflow(in: narrow)
  try #require((1..<8).contains(strip.capacity))
  #expect(strip.width <= narrow.width)
  #expect(strip.page.page == offset / strip.capacity)
  #expect(strip.page.items.contains { $0.id == leading.id })
  for _ in 0..<10 {
    strip.setSpacing(.compact)
    strip.setSpacing(.relaxed)
  }
  strip.reflow(in: CGRect(x: 0, y: 0, width: 1440, height: 900))
  #expect(strip.page.page == 4 && strip.page.items.first?.id == leading.id)
  #expect(strip.pinned && fixture.scans.count == 1)
}

@MainActor @Test func barStripSearchOnlyMatchesPublicTargetsAndClearsOnClose() async throws {
  let fixture = StripFixture()
  fixture.access = .sandbox
  let strip = fixture.makeStrip()
  strip.refresh()
  await strip.wait()
  strip.query = "私密"
  #expect(strip.page.items.isEmpty)
  strip.query = "wg"
  #expect(strip.page.items.map(\.id) == [fixture.visible.id])
  strip.close()
  #expect(strip.query.isEmpty && strip.page.items.isEmpty)
}

@MainActor @Test func barStripKeyboardNavigationCrossesPagesAndInvalidatesStaleIcon() async throws {
  let fixture = StripFixture()
  fixture.iconsPerApp = 10
  let strip = fixture.makeStrip()
  strip.refresh()
  await strip.wait()
  let first = try #require(strip.highlighted)
  for _ in 0..<strip.capacity { strip.navigate(1) }
  #expect(strip.page.page == 1 && strip.highlighted?.id == strip.page.items.first?.id)
  strip.navigate(-1)
  #expect(strip.page.page == 0 && strip.highlighted?.id == strip.page.items.last?.id)
  strip.refresh()
  await strip.wait()
  #expect(strip.highlighted == nil)
  strip.navigate(1)
  #expect(strip.highlighted?.id != first.id)
  strip.close()
}
