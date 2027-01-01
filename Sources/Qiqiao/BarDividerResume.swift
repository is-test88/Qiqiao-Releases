import AppKit
import os

private let resumeLog = Logger(subsystem: "io.github.is-test88.Qiqiao", category: "BarResume")

// Compact mode asks the system to hide whole applications. The system can also
// undo that without being asked: our icon is missing while a display settles,
// a reply is late, or the request is refused. None of that is a user choice.
extension BarDivider {
  private var now: Duration { uptime() }

  /// The system could not keep this bar collapsed. Show the icons for now and
  /// return to the saved groups by ourselves once the bar can hold them.
  func suspend(_ message: String?) {
    if mode == .collapsed {
      resume.suspend(at: now)
      resumeLog.notice(
        "Bar expanded by the system while collapsed; returning to the groups. reason=\(message ?? "-", privacy: .public)")
    }
    if let message { keepOpen(message) } else { expand(automatic: false) }
    scheduleResume()
  }

  /// The system did not answer a visibility request, or answered with an
  /// error after accepting it.
  func activationFailed(_ message: String) {
    let shouldResume = mode == .collapsed || resume.pending
    if shouldResume {
      resume.suspend(at: now)
      resume.record(at: now, succeeded: false)
    }
    resumeLog.notice(
      "Visibility request failed; shouldResume=\(shouldResume) attempts=\(self.resume.attempts) reason=\(message, privacy: .public)")
    restoreVisibility(message)
    if shouldResume { scheduleResume() }
  }

  /// A request was refused before it changed anything.
  func visibilityRefused(_ message: String) {
    let shouldResume = mode == .collapsed || resume.pending
    if shouldResume {
      resume.suspend(at: now)
      resume.record(at: now, succeeded: false)
    }
    resumeLog.notice(
      "Visibility request refused at once; shouldResume=\(shouldResume) attempts=\(self.resume.attempts) reason=\(message, privacy: .public)")
    restoreVisibility(message)
    if shouldResume { scheduleResume() }
  }

  /// The system took the request, so the groups are hidden without a click.
  func activationHeld() {
    guard resume.pending else { return }
    resumeLog.notice("Groups hidden again without a click. attempts=\(self.resume.attempts)")
    resume.record(at: now, succeeded: true)
    resumeTask?.cancel()
    resumeTask = nil
  }

  /// The user chose an expanded bar. A pause the system caused is forgotten.
  func abandonResume() {
    resume.clear()
    resumeTask?.cancel()
    resumeTask = nil
  }

  func scheduleResume() {
    resumeTask?.cancel()
    guard let delay = resume.delay(from: now) else {
      resumeTask = nil
      return
    }
    resumeTask = Task { [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      guard let self, !Task.isCancelled else { return }
      self.resumeTask = nil
      self.tryResume()
    }
  }

  /// Called on our own timer and whenever the app rechecks the bar. An icon
  /// that is not ready, or a pointer that is holding something, only postpones
  /// the next look; it never counts as a collapse that failed.
  func tryResume() {
    guard resume.pending, !resume.inFlight else { return }
    defer { scheduleResume() }
    guard mode == .expanded else {
      abandonResume()
      return
    }
    // Like every other automatic collapse, wait for a released pointer: the
    // icon under it may be in a Command-drag and would vanish from under it.
    guard anchor?.isVisible == true, anchorBound?() == true, anchorReachable?() != false,
      !pointerHeld(), !movingStatusItem, !menuTracking, !arranging, !showingAllTemporarily,
      !InputConflict.menuBar.isRunning
    else {
      if resume.due(at: now) { resume.postpone(at: now) }
      return
    }
    guard resume.due(at: now) else { return }
    collapseIfExpanded()
  }
}
