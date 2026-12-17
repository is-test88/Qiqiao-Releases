import AppKit
import CoreGraphics
import SwiftUI

extension Wheel {
  private var factoryPreset: WheelPreset {
    var profile = WheelProfile()
    profile.tuning.keys = .mouseDefaults
    return WheelPreset(profile: profile, rules: WheelRules())
  }
  var currentPreset: WheelPreset { WheelPreset(profile: profile, rules: rules, devices: deviceProfiles) }
  var changedPreset: Bool {
    currentPreset != (savedPreset ?? factoryPreset)
  }
  var showingEditor: Bool { editingDevices || editingRules || editingPreset || buttons.editing }

  func loadPreferences(_ defaults: UserDefaults, autosave: Bool = false) {
    autosavePreset = false
    defer { autosavePreset = autosave }
    resumeDefaults = defaults
    // An explicit off survives upgrades. No preference means default-on.
    resumeOnLaunch = defaults.object(forKey: "wheel.resume.v1") == nil || defaults.bool(forKey: "wheel.resume.v1")
    let store = WheelPresetStore(defaults: defaults)
    presetStore = store
    do {
      savedPreset = try store.read()
      damagedPreset = false
      if let savedPreset { applyPreset(savedPreset) } else { tuning.keys = .mouseDefaults }
    } catch {
      stop()
      savedPreset = nil
      damagedPreset = true
    }
  }

  private func setResume(_ value: Bool) {
    resumeOnLaunch = value
    resumeDefaults?.set(value, forKey: "wheel.resume.v1")
  }

  func saveEditedPreset() {
    guard autosavePreset, trial.remaining == 0, !damagedPreset, changedPreset else { return }
    savePreferences()
  }

  func rememberEnhancement() {
    guard enabled, trial.remaining == 0, !damagedPreset else { return }
    if changedPreset { savePreferences() }
    if !changedPreset && !damagedPreset { setResume(true) }
  }

  func keepTrial() {
    guard enabled, trial.remaining > 0 else { return }
    trial.keep()
    rememberEnhancement()
  }

  func resumeIfRequested() {
    // Never prompt for access or erase a preference on a transient failure.
    guard resumeOnLaunch, !AppEnvironment.sandboxed, !damagedPreset, !changedPreset,
      AXIsProcessTrusted(), deviceProfiles.isEmpty || CGPreflightListenEventAccess() else { return }
    _ = start(trialOnly: false)
  }

  /// Resumes wheel enhancement after a conflicting mouse utility (e.g. Mos) exits,
  /// even if the user edited wheel tuning right before the conflict appeared.
  func resumeAfterConflict() {
    guard resumeOnLaunch, !AppEnvironment.sandboxed, !damagedPreset,
      AXIsProcessTrusted(), deviceProfiles.isEmpty || CGPreflightListenEventAccess() else { return }
    _ = start(trialOnly: false)
  }

  func disableEnhancement() {
    setResume(false)
    stop()
  }

  private func applyPreset(_ value: WheelPreset) {
    let previous = autosavePreset
    autosavePreset = false
    defer { autosavePreset = previous }
    stop()
    vertical = value.profile.vertical
    horizontal = value.profile.horizontal
    smoothX = value.profile.smoothX
    smoothY = value.profile.smoothY
    feel = value.profile.feel
    tuning = value.profile.tuning
    deviceProfiles = value.devices
    rules = value.rules
    ruleNames = ruleNames.filter { rules.entries[$0.key] != nil }
  }

  func savePreferences() {
    guard let presetStore, !damagedPreset, trial.remaining == 0 else { return }
    let value = currentPreset
    do {
      try presetStore.save(value)
      savedPreset = value
      presetMessage = "滚轮设置已保存到本机。"
    } catch {
      do { _ = try presetStore.read() } catch {
        stop()
        damagedPreset = true
      }
      presetMessage = "请检查应用规则和滚轮设置是否已保存。"
    }
  }

  func restorePreferences() {
    guard let savedPreset, !damagedPreset else { return }
    setResume(false)
    applyPreset(savedPreset)
    presetMessage = "已恢复上次保存的设置，鼠标增强已关闭。"
  }

  func resetPreferences() {
    guard let presetStore else { return }
    disableEnhancement()
    do {
      try presetStore.clear()
      savedPreset = nil
      damagedPreset = false
      applyPreset(factoryPreset)
      presetMessage = "已恢复默认设置，应用和设备规则已清除。"
    } catch {
      presetMessage = "鼠标增强已关闭，清除失败，请重试。"
    }
  }

  func showRules() {
    // Resolve display names only when opening the editor. Never persist names or paths.
    for app in NSWorkspace.shared.runningApplications {
      guard let id = app.bundleIdentifier?.lowercased(), rules.entries[id] != nil,
        let name = app.localizedName
      else { continue }
      ruleNames[id] = name
    }
    editingRules = true
  }
}

struct WheelSaveOverlay: View {
  let wheel: Wheel
  var body: some View {
    WheelSaveEditor(
      count: wheel.rules.entries.count, devices: wheel.deviceProfiles.count, saved: wheel.savedPreset != nil,
      dirty: wheel.changedPreset, damaged: wheel.damagedPreset, resumeOnLaunch: wheel.resumeOnLaunch && !AppEnvironment.sandboxed, message: wheel.presetMessage,
      onSave: wheel.savePreferences, onRestore: wheel.restorePreferences,
      onReset: wheel.resetPreferences, onClose: { wheel.editingPreset = false })
  }
}
