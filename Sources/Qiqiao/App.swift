import SwiftUI
import UserNotifications

final class Popup: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { styleMask.contains(.titled) || super.canBecomeMain }
  var workspaceCaptureKey: ((NSEvent) -> Bool)?
  var navigateResults: ((Int) -> Void)?
  var stripCommand: ((String) -> Bool)?
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, workspaceCaptureKey?(event) == true { return }
    if event.type == .keyDown, event.keyCode == 53,
      (contentView is RegionView || navigateResults != nil),
      (firstResponder as? NSTextView)?.hasMarkedText() != true, let dismissAction {
      dismissAction()
      return
    }
    if event.type == .keyDown, let navigateResults, event.keyCode == 125 || event.keyCode == 126,
      event.modifierFlags.intersection([.option, .command, .control, .shift]).isEmpty,
      (firstResponder as? NSTextView)?.hasMarkedText() != true {
      navigateResults(event.keyCode == 125 ? 1 : -1)
      return
    }
    super.sendEvent(event)
  }
  weak var clipCommands: ClipCommandBridge.Endpoint?
  var pasteFiles: (() -> Bool)?
  var closePreview: (() -> Bool)?
  var dismissAction: (() -> Void)?
  override func cancelOperation(_ sender: Any?) {
    if closePreview?() != true { dismissAction?() }
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if workspaceCaptureKey?(event) == true { return true }
    if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
      let key = event.charactersIgnoringModifiers
    {
      if stripCommand?(key) == true { return true }
      if key == "q" {
        NSApp.terminate(nil)
        return true
      }
      if key == "m", styleMask.contains(.miniaturizable) {
        performMiniaturize(nil)
        return true
      }
      if key == "w" {
        if styleMask.contains(.closable) { performClose(nil) } else { dismissAction?() }
        return true
      }
      if let editor = firstResponder as? NSTextView {
        switch key {
        case "a": editor.selectAll(nil)
        case "v": editor.paste(nil)
        case "c": editor.copy(nil)
        case "x": editor.cut(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
      }
      if key == "v", pasteFiles?() == true { return true }
    }
    if isKeyWindow, clipCommands?.route(event, in: self) == true { return true }
    return super.performKeyEquivalent(with: event)
  }
}
enum WorkspaceSheetAction: Equatable {
  /// Independent floating tool (clipboard picker, bar strip, search strip, status-menu screenshot, image editor).
  case floatingTool
  /// Entry point that navigates or opens the main workspace panel.
  case workspacePanel
}

enum WorkspaceSheetDecision: Equatable {
  /// Proceed normally with the requested action.
  case proceed
  /// User is actively interacting with a foreground sheet inside Qiqiao; ignore the trigger.
  case ignoreForForegroundSheet
  /// A sheet is already open on the workspace panel; bring it to front instead of silently dropping or mutating tabs.
  case revealExistingSheet
}

enum WorkspaceSheetPolicy {
  static func decide(action: WorkspaceSheetAction, appActive: Bool, hasSheet: Bool) -> WorkspaceSheetDecision {
    guard hasSheet else { return .proceed }
    switch action {
    case .floatingTool:
      return appActive ? .ignoreForForegroundSheet : .proceed
    case .workspacePanel:
      return .revealExistingSheet
    }
  }
}

@MainActor final class Host: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private let banner = WakeBanner()
  let floats = FloatingShelves()
  private let dragMonitor = ShelfDragMonitor()
  func openShelf(_ id: UUID) {
    if model.acceptsShelfFiles, model.changeShelf(model.deck.selected, { try $0.select(id) }) {
      model.select(.shelf)
    } else { model.say("请先完成当前操作") }
    show()
  }
  let model: Model
  init(model: Model = Model()) {
    self.model = model
    super.init()
  }
  let switcher = WindowCycle()
  let clipPicker = ClipPicker()
  private var toolNotice: ShotResultPanel { model.toolNotice }
  private let menuShot = MenuShot()
  var status: NSStatusItem?
  private let wakeIndicator = WakeIndicator()
  // Menu commands, global capture and desktop changes don't need a settings
  // window. Read the existing panel for those checks and build it only when used.
  private var workspacePanel: Popup?
  private var workspaceVisible: Bool { workspacePanel?.isVisible == true }
  var panel: Popup {
    if let workspacePanel { return workspacePanel }
    let window = Popup(
      contentRect: NSRect(origin: .zero, size: WorkspaceWindow.initial), styleMask: WorkspaceWindow.style,
      backing: .buffered, defer: true)
    workspacePanel = window
    configureWorkspace(window)
    return window
  }

  private func configureWorkspace(_ window: Popup) {
    window.backgroundColor = .clear
    window.isOpaque = false
    window.hasShadow = true
    window.isReleasedWhenClosed = false
    window.hidesOnDeactivate = false
    window.delegate = self
    window.closePreview = { [weak self] in
      guard let self else { return false }
      if model.reading.active {
        model.reading.close()
        return true
      }
      guard model.clipPreview != nil else { return false }
      model.clipPreview = nil
      return true
    }
    window.dismissAction = { [weak self] in self?.dismiss() }
    // A shared Carbon registration is not the only path. A focused field
    // or SwiftUI control may receive the physical key directly.
    window.workspaceCaptureKey = { [weak self] event in
      guard let self, panel.isKeyWindow, panel.attachedSheet == nil,
            model.shortcut.matchesAreaKey(event) else { return false }
      if !event.isARepeat { model.shortcut.invoke?(.area) }
      return true
    }
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") { return }
    #endif
    window.pasteFiles = { [weak self] in
      guard let self, !model.configuring, model.tab == .shelf, !model.settings, model.query.isEmpty else {
        return false
      }
      model.pasteFiles()
      return true
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(recheckBarAccess), name: NSWindow.didBecomeKeyNotification, object: window)
  }

  private var backgroundWorkspace: Bool {
    workspaceVisible && (!panel.isKeyWindow || !panel.isOnActiveSpace)
  }
  private var onClipboard: Bool {
    model.tab == .paste && !model.configuring && !model.settings && model.query.isEmpty
  }
  private var showingHistory: Bool {
    onClipboard && !model.editingClipPrivacy && !model.clipMigration.active
      && panel.clipCommands?.window === panel && panel.clipCommands?.perform != nil
      && (panel.firstResponder as? NSTextView)?.hasMarkedText() != true
  }

  private func advanceCycle(_ step: Int, binding: CycleBinding?) {
    guard !model.busy, model.editing == nil, NSApp.modalWindow == nil else { return }
    dragMonitor.cancel()
    switcher.advance(step, model: model, binding: binding)
  }

  private var readyForImages = false
  private var launchImage: URL?
  private var barDisplayRecovery: Task<Void, Never>?

  // A batch sheet has a different parent from the workspace. Treat both as
  // the active task for navigation, global actions and quit confirmation.
  private var sheetOwner: NSWindow? {
    if let panel = model.shotBatch?.windows.panel, panel.attachedSheet != nil { return panel }
    return workspacePanel?.attachedSheet == nil ? nil : workspacePanel
  }

  private func sheetDecision(for action: WorkspaceSheetAction) -> WorkspaceSheetDecision {
    WorkspaceSheetPolicy.decide(action: action, appActive: NSApp.isActive, hasSheet: sheetOwner != nil)
  }

  private func revealActiveSheetIfPresent() -> Bool {
    guard let owner = sheetOwner else { return false }
    if owner === workspacePanel { show() } else { owner.makeKeyAndOrderFront(nil) }
    owner.attachedSheet?.makeKeyAndOrderFront(nil)
    return true
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    guard urls.count == 1, let file = urls.first, file.isFileURL else {
      toolNotice.notice("请一次打开一张本地图片")
      return
    }
    if readyForImages {
      _ = openImage(file)
    } else if launchImage == nil {
      launchImage = file
    } else {
      toolNotice.notice("请先完成当前图片的标注")
    }
  }

  @discardableResult fileprivate func openImage(_ file: URL) -> Bool {
    guard !model.busy, !model.revealEditor(), sheetDecision(for: .floatingTool) == .proceed,
      !model.clipMigration.busy, !model.cycleProfile.busy, NSApp.modalWindow == nil
    else {
      toolNotice.notice("请先完成当前操作，再打开图片")
      return false
    }
    model.importImage(clipboard: false, file: file) { [weak self] in self?.toolNotice.notice($0) }
    return true
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    #if !PREVIEW_FIXTURES
      StudioAppearance.apply(StudioAppearance(rawValue: UserDefaults.standard.string(forKey: StudioAppearance.key) ?? "") ?? .light)
      HistoryLifetime.install(.load(.standard))
    #endif
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.dropFirst().first == "--history-resource-study" {
        Task { await HistoryResourceStudy.run(host: self) }
        return
      }
      if CommandLine.arguments.contains("--bar-roundtrip") {
        Task { await BarArchiveStudy.run() }
        return
      }
      if CommandLine.arguments.contains("--cycle-desktop-study") {
        do {
          try CycleProfileStudy.desktopRoundTrip()
          exit(0)
        } catch {
          print("cycle desktop probe failed")
          exit(20)
        }
      }
      if CommandLine.arguments.contains("--wheel-devices-study") {
        do {
          try WheelDeviceStudy.run()
          exit(0)
        } catch {
          print("wheel-devices probe failed")
          exit(19)
        }
      }
      if CommandLine.arguments.contains("--wheel-roundtrip") {
        do {
          try WheelRoundTrip.run()
          exit(0)
        } catch {
          print("wheel roundtrip failed", error)
          exit(19)
        }
      }
      let transfer = CommandLine.arguments.contains("--transfer-study")
      if transfer || CommandLine.arguments.contains("--local-actions") {
        Task {
          do {
            if transfer { try await TransferStudy.run() } else { try await LocalActionStudy.run() }
            exit(0)
          } catch {
            print("local study failed", error)
            exit(9)
          }
        }
        return
      }
      if CommandLine.arguments.contains("--search-study")
        || CommandLine.arguments.contains("--board-editor")
        || CommandLine.arguments.contains("--board-list")
        || (CommandLine.arguments.contains("--snapshot")
          && (CommandLine.arguments.contains("--paste-search")
            || CommandLine.arguments.contains("--paste-draft")))
      {
        model.select(.paste)
        if CommandLine.arguments.contains("--draft-image") {
          guard
            let photo = Art.photoImage,
            let data = NSBitmapImageRep(cgImage: photo).representation(using: .png, properties: [:])
          else { exit(15) }
          _ = model.history.add(
            Clip(
              parts: [[NSPasteboard.PasteboardType.png.rawValue: data]], title: "设计图",
              source: "示例文稿", size: data.count))
        } else if CommandLine.arguments.contains("--paste-draft") {
          let title =
            CommandLine.arguments.contains("--draft-color")
            ? "#F47735BF"
            : CommandLine.arguments.contains("--draft-long")
              ? (1...20).map { "第\($0) 条设计建议" }.joined(separator: "\n")
              : "设计讨论纪要\n周五前确认七巧的交互细节。"
          _ = model.history.add(
            Clip(
              parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(title.utf8)]],
              title: title, source: "示例文稿", size: title.utf8.count))
          // Seed once. Rebuilding the workspace must not replace the edited copy.
          if let clip = model.history.entries.first { model.clipEditor = ClipEditor(copy: clip) }
        }
      }
    #endif
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot")
        && (CommandLine.arguments.contains("--board-list")
          || CommandLine.arguments.contains("--board-editor"))
      {
        model.history.boards = [
          ClipBoard(name: "设计灵感", tint: .purple), ClipBoard(name: "常用文案", tint: .mint),
        ]
      }
    #endif
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") {
        panel.appearance = NSAppearance(named: CommandLine.arguments.contains("--clay-dark") ? .darkAqua : .aqua)
      }
    #endif
    #if PREVIEW_FIXTURES
      let view = installPanelContent()
      if CommandLine.arguments.contains("--snapshot") {
        if CommandLine.arguments.contains("--workspace-startup"), panel.frame.size != WorkspaceWindow.initial { exit(90) }
        if CommandLine.arguments.contains("--workspace-minimum") {
          panel.setContentSize(WorkspaceWindow.minimum)
        }
      }
    #endif
    model.hide = { [weak self] in self?.dismiss() }
    model.pins.cleanupFailed = { [weak self] in self?.warnPinCleanup() }
    model.pins.restoreFailed = { [weak self] in
      self?.toolNotice.notice("部分贴图未能恢复或保存，原缓存已保留。检查空间和权限后，可在菜单中重试。")
    }
    model.hideForShot = { [weak self] keepWorkspace in
      self?.clipPicker.dismiss()
      self?.toolNotice.prepareForCapture()
      self?.model.pasteTarget = nil
      guard let self, workspaceVisible, !panel.isMiniaturized else { return }
      if keepWorkspace {
        // A nonactivating selection panel becomes key for Esc and annotation.
        // Preserve only the appearance the workspace had before that handoff.
        model.preserveWorkspaceAppearance = panel.isKeyWindow
        return
      }
      model.restoreAfterShot = { [weak self] in
        guard let self, !panel.isVisible, model.whenReady == nil else { return }
        panel.orderFront(nil)
      }
      panel.orderOut(nil)
    }
    model.reveal = { [weak self] in self?.show() }
    model.clipMCP.onRequest = { [weak self] in
      guard let self, let request = self.model.clipMCP.request else { return }
      guard !self.model.busy, self.model.editing == nil, NSApp.modalWindow == nil,
        self.sheetOwner == nil, !self.model.clipMigration.active,
        !self.workspaceVisible || self.model.clipMCP.active
          || (self.backgroundWorkspace && self.showingHistory && self.model.clipPreview == nil)
      else {
        self.model.clipMCP.answer(request.id, allow: false)
        return
      }
      self.model.select(.paste)
      self.model.clipMCP.open(self.model)
      self.show()
    }
    model.toggleBarStrip = { [weak self] in self?.toggleBarStrip(collapsedOnly: self?.model.presentsBarStrip == true) }
    model.recoverBar = { [weak self] in self?.recoverMenuBar() }
    model.barStrip.showManagement = { [weak self] in self?.showBarArrangement() }
    model.divider.alignBoundary = { [weak self] in self?.alignBoundary() }
    model.divider.visibilityRules = { [weak self] in self?.model.catalog.barLibrary.layouts.selected?.rules }
    model.catalog.barLayoutChanged = { [weak self] in
      self?.model.barStrip.changed()
      // Direct edits apply visibility immediately. Other changes (e.g. a
      // restored profile) may still need to refresh the active selection.
      Task { @MainActor [weak self] in
        guard let self, !model.divider.arranging else { return }
        model.divider.refreshVisibility()
      }
    }
    switcher.workspaceTarget = { [weak self] in
      guard let panel = self?.workspacePanel, panel.isVisible || panel.isMiniaturized else { return nil }
      return Target(pid: getpid(), name: "七巧", detail: "七巧设置", appOnly: true,
        bundle: Bundle.main.bundleIdentifier ?? "", minimized: panel.isMiniaturized)
    }
    model.shortcut.cycleSuspended = { [weak self] in self?.switcher.suspend() }
    model.shortcut.bindingsChanged = { [weak self] groups in self?.switcher.configureBindings(groups) }
    model.shortcut.cycle = { [weak self] step in self?.advanceCycle(step, binding: nil) }
    model.shortcut.bindingCycle = { [weak self] binding, step in self?.advanceCycle(step, binding: binding) }
    model.shortcut.invoke = { [weak self] action in
      guard let self else { return }
      switch action {
      case .area, .shotWindow, .shotWindows, .shotScreen, .shotLong, .shotQR, .ocr, .color, .panel:
        if model.revealEditor() { return }
      default: break
      }
      if action == .area {
        if model.busy || NSApp.modalWindow != nil {
          toolNotice.notice("请先完成当前操作再截图")
          return
        }
      }
      guard !model.busy, model.editing == nil, NSApp.modalWindow == nil else { return }
      // A visible workspace may not be key yet (launch, Dock or focus transfer).
      // Only the in-panel command needs to get out of the capture.
      let keepWorkspace = !model.invokingFromPreferences
      switcher.cancel()
      if action != .pasteList && action != .pasteStack && action != .advanceStack { clipPicker.dismiss() }
      switch action {
      case .advanceStack, .pasteStack, .pasteList:
        openClipboard(action)
      case .shotWindow: model.capture(.window, keepWorkspace: keepWorkspace)
      case .shotWindows: model.capture(.windows, keepWorkspace: keepWorkspace)
      case .shotScreen: model.capture(.screen, keepWorkspace: keepWorkspace)
      case .shotLong: model.longCapture(keepWorkspace: keepWorkspace)
      case .shotQR: model.capture(.qr, keepWorkspace: keepWorkspace)
      case .panel: togglePanel()
      case .area: model.capture(.area, keepWorkspace: keepWorkspace)
      case .ocr: model.capture(.text, keepWorkspace: keepWorkspace)
      case .color: model.sample(keepWorkspace: keepWorkspace)
      case .findBar: searchStrip()
      case .bar: toggleBarPresentation()
      case .paste:
        if revealActiveSheetIfPresent() { return }
        if onClipboard {
          // Re-selecting this page would reset its privacy editor and preview.
          if !panel.isVisible || panel.isMiniaturized || backgroundWorkspace {
            show()
          } else if showingHistory {
            if panel.isOnActiveSpace && panel.isKeyWindow { dismiss() } else { show() }
          }
        } else {
          model.select(.paste)
          show()
        }
      case .shelf: floats.present(model.deck.selected, host: self)
      case .newShelf: newFloatingShelf(clipboard: false)
      case .clipboardShelf: newFloatingShelf(clipboard: true)
      case .toggleAwake: togglePower()
      case .awake: showControls(.awake)
      case .mouse: showControls(.mouse)
      case .windows:
        dragMonitor.cancel()
        switcher.advance(1, model: model, search: true)
      }
    }
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--search-study") {
        panel.center()
        panel.orderFrontRegardless()
        Task { await SearchStudy.shared.run(model: model, view: view) }
        return
      }
      if let i = CommandLine.arguments.firstIndex(of: "--snapshot"),
        CommandLine.arguments.count > i + 1
      {
        // Match a clean launch without opening real preferences or installing a tap.
        model.wheel.tuning.keys = .mouseDefaults
        if CommandLine.arguments.contains("--startup-options") || CommandLine.arguments.contains("--startup-custom") {
          model.openStartup()
        }
        if CommandLine.arguments.contains("--update-options") { model.openUpdate() }
        if CommandLine.arguments.contains("--preferences")
          || CommandLine.arguments.contains("--privacy")
          || CommandLine.arguments.contains("--shortcuts")
        {
          model.settings = true
        }
        if (CommandLine.arguments.contains("--shortcuts")
          || CommandLine.arguments.contains("--module-preferences")) {
          model.shortcut.sampleBindings()
        }
        if CommandLine.arguments.contains("--shortcut-conflict") { model.shortcut.sampleConflict() }
        if CommandLine.arguments.contains("--capture-panel") { model.select(.capture) }
        if CommandLine.arguments.contains("--shot-feedback") { model.editingFeedback = true }
        if CommandLine.arguments.contains("--capture-options") {
          model.shotOptions = ShotOptions(preset: .hd, delay: 5, shadow: true)
        }
        if CommandLine.arguments.contains("--mouse") { model.select(.mouse) }
        if CommandLine.arguments.contains("--wheel-ready") && CommandLine.arguments.contains("--module-preferences") {
          model.wheel.smoothY = true
          model.wheel.savedPreset = model.wheel.currentPreset
        }
        if CommandLine.arguments.contains("--mouse-buttons") {
          model.wheel.buttons.set(.shortcut(.copy), button: 2, app: nil)
          model.wheel.buttons.set(.system, button: 2, app: "com.apple.finder")
          model.wheel.buttons.editing = true
        }
        if CommandLine.arguments.contains("--wheel-devices") {
          let sample = WheelDevice(connection: 1, vendor: 1, product: 2, transport: "USB", name: "工作室鼠标")
          model.wheel.replaceDevices([sample])
          if let key = sample.key { model.wheel.deviceProfiles[key] = WheelProfile(smoothY: true) }
          model.wheel.editingDevices = true
        }
        if CommandLine.arguments.contains("--wheel-save") {
          model.wheel.editingPreset = true
          if CommandLine.arguments.contains("--wheel-damaged") {
            model.wheel.damagedPreset = true
          } else {
            model.wheel.rules["com.apple.finder"] = .system
            model.wheel.smoothY = true
          }
        }
        if CommandLine.arguments.contains("--wheel-rules") {
          model.wheel.editingRules = true
          if CommandLine.arguments.contains("--wheel-custom") {
            model.wheel.rules.allowlist = true
            model.wheel.ruleNames["com.apple.finder"] = "访达"
            var value = WheelProfile(smoothY: true, feel: .gentle)
            value.tuning.keys[.accelerate] = .option
            model.wheel.rules["com.apple.finder"] = .custom(value)
          }
        }
        if CommandLine.arguments.contains("--paste")
          || CommandLine.arguments.contains("--paste-queue")
          || CommandLine.arguments.contains("--paste-draft")
          || CommandLine.arguments.contains("--paste-search")
        {
          model.select(.paste)
          model.editingClipPrivacy = CommandLine.arguments.contains("--clip-exclusions")
        }
        if CommandLine.arguments.contains("--awake")
          || CommandLine.arguments.contains("--awake-launch")
        {
          model.tab = .awake
        }
        if CommandLine.arguments.contains("--awake-running") {
          model.tab = .awake
          model.power.protect = false
          let minutes = CommandLine.arguments.contains("--module-preferences") ? 15 : 1
          guard model.power.start(minutes: minutes, display: false) else { exit(6) }
        }
        if CommandLine.arguments.contains("--windows") { model.tab = .windows }
        if CommandLine.arguments.contains("--cycle-profile") || CommandLine.arguments.contains("--cycle-import") {
          model.tab = .windows
          do { try model.cycleProfile.fixture(importing: CommandLine.arguments.contains("--cycle-import")) }
          catch { exit(25) }
        }
        if CommandLine.arguments.contains("--cycle-rules") {
          do { try model.cycleRules.fixture(damaged: CommandLine.arguments.contains("--rules-damaged")) }
          catch { exit(25) }
        }
        if CommandLine.arguments.contains("--bar") { model.tab = .bar }
        var expectedBarRows: [Target.ID]?
        let previewConflict = CommandLine.arguments.contains("--fixtures")
          && CommandLine.arguments.contains("--storage-conflict")
          && (model.settings || model.tab == .shelf)
        if CommandLine.arguments.contains("--fixtures") {
          if previewConflict {
            model.historyStorage.previewConflict(true)
            model.shelfStorage.previewConflict(true)
            if model.settings {
              let text = "本次记录"
              model.history = History(entries: [Clip(
                parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]],
                title: text, source: "示例文稿", size: text.utf8.count)])
            }
          }
          if CommandLine.arguments.contains("--action-settings") {
            model.tab = .shelf
            model.shelfPreferences = .actions
          } else if CommandLine.arguments.contains("--watch-settings") {
            model.tab = .shelf
            model.shelfPreferences = .watch
            let paused = CommandLine.arguments.contains("--watch-paused")
            if paused || CommandLine.arguments.contains("--watch-enabled") {
              model.folderWatch.preview(page: model.deck.selected, paused: paused)
            }
          } else if CommandLine.arguments.contains("--trigger-settings") {
            if CommandLine.arguments.contains("--retract-settings") {
              model.shelfPreferences = .autoHide
            } else if CommandLine.arguments.contains("--trigger-exclusions") {
              model.shelfPreferences = .exclusions
            } else { model.shelfPreferences = .triggers }
          } else if CommandLine.arguments.contains("--reading-actions") {
            model.reading.show([
              .init(name: "开场.png", value: ImageReading(text: "设计评审", codes: ["样例甲", "样例乙"])),
              .init(name: "空白页.jpg", value: ImageReading()),
              .init(name: "日程.png", value: ImageReading(text: "周四下午三点")),
            ])
          } else if CommandLine.arguments.contains("--shelf-reading") {
            model.reading.show([
              .init(name: "会议记录.png", value: ImageReading(text: "产品设计评审\n周四下午三点 · Meeting Room A")),
              .init(name: "空白页.jpg", value: ImageReading()),
            ])
          } else if CommandLine.arguments.contains("--capture-qr") {
            model.select(.capture)
            model.reading.show([
              .init(
                name: "框选区域",
                value: ImageReading(codes: ["https://example.invalid/qiqiao?sample=1"]))
            ])
          } else if CommandLine.arguments.contains("--shelf-pdf")
            || CommandLine.arguments.contains("--shelf-collage")
          {
            let files = ["封面.png", "内容与插图.jpg", "尾页.heic"].map {
              URL(fileURLWithPath: "/tmp/" + $0)
            }
            model.imageJob.begin(
              files, shelf: model.shelf,
              output: CommandLine.arguments.contains("--shelf-pdf") ? .pdf : .collage)
          } else if CommandLine.arguments.contains("--shelf-images") {
            let files = (1...3).map { URL(fileURLWithPath: "/tmp/七巧示例-\($0).png") }
            model.imageJob.begin(files, shelf: model.shelf)
            model.imageJob.limit = "1920"
            model.imageJob.options.format = .jpeg
          } else if CommandLine.arguments.contains("--shelf-names") {
            let names = ["品牌组/交付/设计评审.pdf", "产品组/交付/设计评审.pdf",
                         "归档/设计评审.pdf", "附件/配色方案.png"]
            model.shelf = Shelf(urls: names.map { URL(fileURLWithPath: "/tmp/" + $0, isDirectory: false) })
          } else if CommandLine.arguments.contains("--shelf-deck") {
            try? model.deck.create()
            try? model.deck.edit(name: "设计素材与项目交付文稿", pinned: true, list: true, color: 4)
            model.shelf = Shelf(urls: (1...6).map { URL(fileURLWithPath: "/tmp/七巧示例-\($0).pdf") })
          } else if CommandLine.arguments.contains("--shelf-interrupted") {
            model.shelfIntakeIssue = "休眠中断了接收，本批未加入，请重新添加"
          } else if CommandLine.arguments.contains("--promise-wait") {
            model.shelf = Shelf(urls: [URL(fileURLWithPath: "/tmp/项目计划.pdf")])
            if CommandLine.arguments.contains("--promise-other") {
              let origin = model.deck.selected
              try? model.deck.create()
              try? model.deck.edit(name: "正在整理的设计稿", pinned: false, list: true, color: 4)
              model.contentPage = model.deck.selected
              try? model.deck.select(origin)
            } else {
              model.contentPage = model.deck.selected
            }
            model.promiseProgress = 1
          } else if CommandLine.arguments.contains("--shelf-content") {
            guard let photo = Art.photoImage,
              let data = NSBitmapImageRep(cgImage: photo).representation(using: .png, properties: [:]),
              let link = URL(string: "https://example.com/design")
            else { exit(15) }
            let items: [ShelfContent] = [.text("周四下午三点 · 设计评审"), .link(link), .png(data)]
            for item in items {
              guard let file = try? ShelfAccess.materialize(item) else { exit(15) }
              model.shelf.urls.append(file.url)
              model.shelf.accesses[file.url] = file.access
            }
          } else if CommandLine.arguments.contains("--shelf-files")
            || CommandLine.arguments.contains("--shelf-list")
          {
            model.shelf = Shelf(urls: (1...9).map { URL(fileURLWithPath: "/tmp/七巧示例-\($0).pdf") })
          } else if model.tab == .paste && CommandLine.arguments.contains("--paste-empty") {
            model.history = History()
          } else if model.tab == .paste {
            let preview = CommandLine.arguments.contains("--clip-preview")
            var titles = preview ? [String(repeating: "七巧 · 设计笔记\n用方向键选择记录，按空格预览。\n关闭预览后，回到刚才选择的位置。\n\n", count: 12)]
              : ["七巧使用说明", "https://example.com", "#F47735BF"]
            if CommandLine.arguments.contains("--paste-search"),
              !CommandLine.arguments.contains("--search-empty") {
              titles.append("设计讨论纪要")
            }
            if !preview, model.tab == .paste,
              self.panel.frame.width == WorkspaceWindow.initial.width {
              titles.insert("周五 14:00 · 设计评审", at: 0)
            }
            if CommandLine.arguments.contains("--clip-end") {
              guard let photo = Art.photoImage,
                let data = NSBitmapImageRep(cgImage: photo).representation(using: .png, properties: [:])
              else { exit(15) }
              _ = model.history.add(Clip(parts: [[NSPasteboard.PasteboardType.png.rawValue: data]],
                title: "设计图", source: "示例文稿", size: data.count))
              titles = (1...11).map { "设计笔记 · \($0)" }
            }
            for title in titles {
              let part: Clip.Part
              if title == "#F47735BF" {
                guard let color = Clip.nativeColorPart(Data([0xF4, 0x77, 0x35, 0xBF])) else { exit(15) }
                part = color
              } else {
                part = [NSPasteboard.PasteboardType.string.rawValue: Data(title.utf8)]
              }
              _ = model.history.add(
                Clip(parts: [part], title: title, source: "示例文稿",
                  size: part.values.reduce(0) { $0 + $1.count }))
            }
            if preview, let item = model.history.entries.first { model.clipPreview = ClipVersion(item) }
            if CommandLine.arguments.contains("--paste-queue") {
              for index in [0, 1, 0, 2, 1] { model.queue.enqueue(model.history.entries[index].id) }
              if CommandLine.arguments.contains("--queue-reverse") {
                let revision = model.queue.revision
                guard model.queue.flip(expected: revision) else { exit(25) }
              }
            }
            if let board = model.history.boards.first, let clip = model.history.entries.first {
              model.history.file(clip, in: board.id)
            }
            if CommandLine.arguments.contains("--clip-mcp") || CommandLine.arguments.contains("--clip-request") {
              model.clipMCP.sample(model, reviewing: CommandLine.arguments.contains("--clip-request"))
            }
            if CommandLine.arguments.contains("--clip-export") || CommandLine.arguments.contains("--clip-import") {
              do {
                try model.clipMigration.sample(
                  model, importing: CommandLine.arguments.contains("--clip-import"),
                  withFiles: CommandLine.arguments.contains("--clip-restore")
                    || CommandLine.arguments.contains("--clip-attachments"))
              } catch { exit(15) }
            }
          } else {
            model.catalog.access = .controls
            if CommandLine.arguments.contains("--bar-private") { model.divider.previewPrivateDivider(temporaryPreview: CommandLine.arguments.contains("--bar-temporary")) }
            if CommandLine.arguments.contains("--bar-search-check") {
              let apps = ["日历", "设计工具", "提醒事项"].enumerated().map { i, name in
                Target(pid: getpid(), name: name, detail: "", appOnly: true,
                  bundle: ["calendar", "design", "reminders"][i])
              }
              model.catalog.applyRules(BarRules(["arrOfNormalHidden": ["日历 >>> calendar"],
                "arrOfAlwaysDisplay": ["设计工具 >>> design"], "arrOfForEverHidden": ["设计工具 >>> quiet"]]))
              model.catalog.refreshBar(apps: { apps }, authorization: { .sandbox }) { _ in [] }
            } else if CommandLine.arguments.contains("--bar-recent") {
              let apps = ["日历", "设计工具", "备忘录"].enumerated().map { i, name in
                Target(pid: getpid(), name: name, detail: "", appOnly: true, bundle: "demo.\(i)")
              }
              let c = model.catalog
              c.applyRules(BarRules(["arrOfAlwaysDisplay": apps.map { $0.name + " >>> " + $0.bundle }]))
              c.refreshBar(apps: { apps }, authorization: { .sandbox }) { _ in [] }
              c.rememberBar(apps[1], query: "sjgj", section: .always, revision: c.recentRevision)
            } else if CommandLine.arguments.contains("--bar-profile") {
              let rules = BarRules([
                "arrOfAlwaysDisplay": ["日历 >>> calendar", "设计工具 >>> demo"],
                "arrOfForEverHidden": ["专注 >>> quiet"],
              ])
              model.catalog.barLibrary.change { _ = $0.add(name: "工作", rules: rules) }
              model.catalog.applyRules(rules)
              let profiles = ["日历", "设计工具"].enumerated().map { i, name in
                Target(pid: getpid(), name: name, detail: "", appOnly: true, bundle: i == 0 ? "calendar" : "demo")
              }
              model.catalog.refreshBar(apps: { profiles }, authorization: { .sandbox }) { _ in [] }
              if CommandLine.arguments.contains("--bar-collect") {
                let c = model.catalog
                let sample = ["日历", "设计工具", "速记", "音乐", "词典", "阅读器", "时钟"].enumerated().map { i, name in
                  Target(pid: getpid(), name: name, detail: "", appOnly: true,
                    bundle: i == 0 ? "calendar" : i == 1 ? "demo" : "demo.app.\(i)")
                }
                c.refreshBar(apps: { sample }, authorization: { .sandbox }) { _ in [] }
                c.access = .controls
                c.rows = sample.map {
                  Target(pid: $0.pid, name: $0.name, detail: "测试图标", appOnly: false, bundle: $0.bundle)
                }
                c.collectionPlan = BarCollectPlan(c)
                guard c.collectionPlan != nil else { exit(27) }
              }
              if CommandLine.arguments.contains("--bar-recovery") { model.divider.previewRecovery() }
              if CommandLine.arguments.contains("--bar-saved") {
                model.catalog.barStorage.previewStorage(damaged: CommandLine.arguments.contains("--bar-damaged"))
              }
            } else if CommandLine.arguments.contains("--bar-missing") {
              let apps = [
                Target(pid: getpid(), name: "示例应用", detail: "", appOnly: true, bundle: "demo")
              ]
              model.catalog.applyRules(
                BarRules([
                  "arrOfNormalHidden": ["设计工具 >>> demo", "日历 >>> calendar"],
                  "arrOfForEverHidden": ["专注 >>> quiet"],
                ]))
              model.catalog.refreshBar(
                apps: { apps }, authorization: { .controls }, retryDelay: .zero
              ) { _ in [] }
            } else if CommandLine.arguments.contains("--restricted") || CommandLine.arguments.contains("--needs-access") {
              let access: DesktopAccess = CommandLine.arguments.contains("--needs-access") ? .needsPermission : .sandbox
              if model.tab == .bar {
                model.catalog.refreshBar(apps: { [] }, authorization: { access }) { _ in [] }
              } else {
                model.catalog.access = access
                model.catalog.rows = [
                  Target(
                    pid: getpid(), name: "示例应用", detail: "2 个可见窗口", appOnly: true,
                    surfaces: [1, 2].map {
                      WindowSurface(
                        number: $0, pid: getpid(),
                        bounds: CGRect(x: 0, y: 0, width: 640, height: 480))
                    })
                ]
              }
              if CommandLine.arguments.contains("--windows-hidden") {
                model.catalog.rows = [
                  Target(
                    pid: getpid(), name: "示例应用", detail: "未检测到可见窗口", appOnly: true, hidden: true)
                ]
                model.catalog.filters.visibility = .hidden
              }
              if CommandLine.arguments.contains("--preview-error"),
                let row = model.catalog.rows.first
              {
                model.catalog.preview.show(row, page: 1) { throw PreviewError.changed }
              } else if CommandLine.arguments.contains("--preview-capture-error"),
                let row = model.catalog.rows.first
              {
                model.catalog.preview.show(row, page: 1) { throw PreviewError.captureFailed }
              }
            } else {
              let sample = ["设计文稿", "讨论记录", "项目进度"].map {
                Target(pid: getpid(), name: "示例应用", detail: $0, appOnly: false, bundle: "sample")
              }
              if model.tab == .bar && CommandLine.arguments.contains("--bar") {
                // The list and section counts must come from the same catalog mode.
                let owner = Target(pid: getpid(), name: "示例应用", detail: "", appOnly: true, bundle: "sample")
                expectedBarRows = sample.map(\.id)
                model.catalog.refreshBar(apps: { [owner] }, authorization: { .controls }) { _ in sample }
              } else {
                model.catalog.rows = sample
              }
              if model.tab == .windows {
                model.catalog.access = CommandLine.arguments.contains("--cycle-fallback") ? .sandbox : .controls
                model.catalog.rows[0].fullScreen = true
                model.catalog.rows[1].minimized = true
                model.catalog.rows[2].fullScreen = false
                if CommandLine.arguments.contains("--target-long") {
                  for index in model.catalog.rows.indices {
                    model.catalog.rows[index].detail =
                      "颜色与间距规范 · " + String(repeating: "工作区窗口列表与长标题验证 ", count: 5)
                      + "第 \(index + 1) 稿.pdf"
                  }
                }
                if CommandLine.arguments.contains("--window-tabs") {
                  model.catalog.tabs.sample(model.catalog.rows[0], longTitle: CommandLine.arguments.contains("--target-long"))
                } else if CommandLine.arguments.contains("--preview-error") {
                  model.catalog.preview.show(model.catalog.rows[0]) { throw PreviewError.changed }
                }
                if CommandLine.arguments.contains("--windows-desktop") {
                  model.catalog.access = .sandbox
                  model.catalog.filters.desktopScope = .offScreen
                  model.catalog.rows = ["笔记", "阅读器", "日历"].enumerated().map { index, name in
                    Target(pid: getpid(), name: name, detail: "1 个窗口均在屏外",
                      appOnly: true, bundle: "sample." + String(index), hidden: index == 1,
                      placement: index == 2 ? .onScreen : .offScreen)
                  }
                }
                if CommandLine.arguments.contains("--windows-full") { model.catalog.filters.windowScope = .fullScreen }
                if CommandLine.arguments.contains("--windows-mini") { model.catalog.filters.windowScope = .minimized }
              }
            }
          }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--module-preferences"),
          CommandLine.arguments.indices.contains(i + 1),
          let module = Module(rawValue: CommandLine.arguments[i + 1] == "截图取色" ? "截图" : CommandLine.arguments[i + 1]) {
          model.configure(module)
        }
        if CommandLine.arguments.contains("--feature-results") { model.query = "长图" }
        if CommandLine.arguments.contains("--feature-missing") { model.query = "未匹配的任务" }
        if CommandLine.arguments.contains("--feature-images") {
          model.select(.shelf)
          model.shelf = Shelf(urls: ["封面.png", "第二页.png"].map { URL(fileURLWithPath: "/tmp/" + $0) })
        }
        if CommandLine.arguments.contains("--quick-power") { model.configure(.awake) }
        if CommandLine.arguments.contains("--quick-wheel") { model.configure(.mouse) }
        let snapshotView: NSView
        let editorReading = EditorReading()
        let editorActivity = EditorActivity()
        let maskStudy = CommandLine.arguments.contains("--editor-redactions")
        let maskBoard = maskStudy ? NSPasteboard.withUniqueName() : nil
        let colorBoard =
          CommandLine.arguments.contains("--editor-color")
          ? NSPasteboard.withUniqueName() : nil
        let pinStudy = CommandLine.arguments.contains("--editor-pin")
        // These fixtures represent standalone cards or overlays. The workspace
        // title-bar safe area would introduce 28 extra points on macOS 27.
        let overlays = ["--feature-browser", "--shelf-trash-review", "--shelf-expanded", "--bar-strip",
                        "--window-group", "--region-adjust", "--long-paused", "--long-active",
                        "--floating-shelf", "--export-options"]
        if overlays.contains(where: CommandLine.arguments.contains) {
          panel.styleMask = [.borderless, .nonactivatingPanel]
        }
        if CommandLine.arguments.contains("--feature-browser") {
          let card = NSHostingView(rootView: FeatureBrowser(model: model, items: Feature.directory, open: { _ in })
            .padding(14).frame(width: 436, height: 370).background(Color.studioCanvas))
          panel.contentView = card
          panel.setContentSize(card.fittingSize)
          panel.center()
          panel.orderFrontRegardless()
          snapshotView = card
        } else if CommandLine.arguments.contains("--shelf-trash-review") {
          let files = ["设计稿/封面.png", "归档/封面.png", "草稿/项目提案.pdf"].map {
            URL(fileURLWithPath: "/示例/七巧工作坊/" + $0, isDirectory: false)
          }
          let card = NSHostingView(rootView: ShelfTrashView(urls: files, cancel: {}, confirm: {}))
          panel.contentView = card
          panel.setContentSize(card.fittingSize)
          panel.center()
          panel.orderFrontRegardless()
          snapshotView = card
        } else if CommandLine.arguments.contains("--shelf-expanded") {
          let size = ShelfPopup.size(for: model.shelf.urls.count)
          let card = NSHostingView(rootView: ShelfPopup(model: model, id: model.deck.selected, manage: {}, close: {})
            .frame(width: size.width, height: size.height).padding(24)
            .background(LinearGradient(colors: [.indigo, .cyan, .white, .orange, .pink],
              startPoint: .topLeading, endPoint: .bottomTrailing)))
          panel.contentView = card
          panel.setContentSize(NSSize(width: size.width + 48, height: size.height + 48))
          panel.center()
          panel.orderFrontRegardless()
          FileHandle.standardOutput.write(Data("fixture-window=\(panel.windowNumber)\n".utf8))
          snapshotView = card
        } else if CommandLine.arguments.contains("--wake-times") {
          let times = NSView(frame: NSRect(x: 0, y: 0, width: 328, height: 148))
          let grid = WakeMenuTimes { _ in }
          grid.setFrameOrigin(NSPoint(x: 0, y: 36))
          times.addSubview(grid)
          times.addSubview(WakeDisplayChoice(lit: false, running: false) { _ in true })
          times.wantsLayer = true
          times.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
          let size = times.frame.size
          panel.contentView = times
          panel.setContentSize(size)
          times.layoutSubtreeIfNeeded()
          panel.center()
          panel.orderFrontRegardless()
          snapshotView = times
        } else if CommandLine.arguments.contains("--bar-strip") {
          let strip = model.barStrip
          if CommandLine.arguments.contains("--strip-compact") { strip.setSpacing(.compact) }
          else if CommandLine.arguments.contains("--strip-relaxed") { strip.setSpacing(.relaxed) }
          strip.preview(apps: CommandLine.arguments.contains("--strip-app"), collapsed: CommandLine.arguments.contains("--strip-collapsed"))
          let backdrop = CommandLine.arguments.contains("--strip-backdrop")
          let card = NSHostingView(rootView: BarStripCard(strip: strip)
            .padding(backdrop ? 24 : 0)
            .background {
              if backdrop {
                LinearGradient(colors: [.indigo, .cyan, .white, .orange, .pink],
                  startPoint: .leading, endPoint: .trailing)
              }
            })
          panel.contentView = card
          panel.setContentSize(NSSize(width: strip.width + (backdrop ? 48 : 0),
                                      height: strip.height + (backdrop ? 48 : 0)))
          panel.center()
          panel.orderFrontRegardless()
          if backdrop {
            // cacheDisplay omits the system glass pass. Allow a window-only capture.
            FileHandle.standardOutput.write(Data("fixture-window=\(panel.windowNumber)\n".utf8))
          }
          snapshotView = card
        } else if CommandLine.arguments.contains("--editor") || colorBoard != nil || pinStudy
          || CommandLine.arguments.contains("--editor-reading") || maskStudy
        {
          let render = ImageRenderer(
            content: VStack(alignment: .leading, spacing: 24) {
              Text("项目周报").font(.system(size: 36, weight: .bold))
              Divider()
              Text("设计评审").font(.system(size: 26))
              Text("Friday  14:30").font(.system(size: 24))
            }.padding(48).frame(width: 640, height: 360).foregroundStyle(Color.ink).background(
              .white))
          render.scale = 2
          guard let sample = maskStudy ? EditorRedactionStudy.image() : render.cgImage else { exit(5) }
          let editor = NSHostingView(
            rootView: Editor(
              image: sample, pins: model.pins, reading: editorReading, quick: model.quickDestination, activity: editorActivity,
              colorPreview: colorBoard.map { (CGPoint(x: 0.9, y: 0.9), $0) },
              copyBoard: { maskBoard ?? .general },
              selection: EditorSelection(area: nil, shadow: false, request: { _, reply in
                let bounds = CGRect(x: 0, y: 0, width: sample.width, height: sample.height)
                let display = ShotDisplay(id: 0, frame: bounds, quartz: bounds, scale: 1)
                do { reply(.success((sample, try ShotArea(bounds, on: display)))) }
                catch { reply(.failure(error)) }
              }, accepted: { _ in }), done: { _, _ in }))
          panel.contentView = editor
          panel.setContentSize(maskStudy && CommandLine.arguments.contains("--workspace-minimum")
            ? NSSize(width: 740, height: 360) : NSSize(width: 900, height: 620))
          panel.center()
          panel.orderFrontRegardless()
          snapshotView = editor
        } else if CommandLine.arguments.contains("--window-group") {
          let sample = WindowShotStudy.preview()
          // AppKit resizes a new content view to the current window immediately.
          let canvasSize = sample.frame.size
          panel.contentView = sample
          panel.setContentSize(canvasSize)
          panel.center()
          panel.orderFrontRegardless()
          snapshotView = sample
        } else if CommandLine.arguments.contains("--picker-rail"), CommandLine.arguments.contains("--fixtures") {
          panel.styleMask = [.borderless]
          let reading = CommandLine.arguments.contains("--picker-reading")
          let session = PickerSession(model: model, target: nil, copy: { _, _ in nil }, close: {})
          let board = ClipBoard(name: "项目资料", tint: .mint)
          model.history.boards = [board, ClipBoard(name: "常用回复", tint: .blue)]
          let titles = ["周末拍摄路线和沿途停靠地点安排", "集合地点", "资料索引", "设计参考"]
          for (index, text) in ["从北岸出发，经过松林，日落时到达码头。", "周六 16:30 在北岸码头集合。", "https://example.org/design", "#237B71"].enumerated() {
            let bytes = Data(text.utf8)
            let clip = Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: bytes]], title: text,
              source: "示例文稿", size: bytes.count)
            _ = model.history.add(clip)
            if index != 1 { model.history.entries[0].nickname = titles[index] }
          }
          if let clip = model.history.entries.last { model.history.file(clip, in: board.id) }
          if CommandLine.arguments.contains("--picker-queue") {
            if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--queue-boards=") }),
              let count = Int(arg.dropFirst("--queue-boards=".count)), (2...5).contains(count)
            {
              let boards: [(String, ClipBoard.Tint)] = [
                ("前端组件库设计规范与评审资料", .mint), ("季度客户回访常用回复话术模板", .blue),
                ("跨部门项目里程碑与交付清单汇总", .orange), ("市场活动视觉素材与配色参考板", .purple),
                ("年度法务合规条款与标准合同片段", .pink)
              ]
              model.history.boards = boards.prefix(count).map { ClipBoard(name: $0.0, tint: $0.1) }
              if let item = model.history.entries.first, let last = model.history.boards.last {
                model.history.file(item, in: last.id)
              }
            }
            for item in model.history.entries { model.queue.enqueue(item.id) }
            session.setQueueMode(true)
            if CommandLine.arguments.contains("--queue-selected") { session.scope(model.history.boards.last?.id) }
            let card = NSHostingView(rootView: PickerList(session: session))
            card.sizingOptions = []
            panel.contentView = card
            panel.setContentSize(NSSize(width: 780, height: 214 + PickerQueue.extraHeight))
            panel.center()
            panel.orderFrontRegardless()
            snapshotView = card
          } else {
            let host = NSHostingView(rootView: VStack(spacing: 8) {
              if reading { PickerReading(session: session).frame(width: 700) }
              PickerList(session: session).frame(height: 214)
            })
            host.sizingOptions = []
            panel.contentView = host
            let compact = CommandLine.arguments.contains("--picker-compact")
            panel.setContentSize(NSSize(width: compact ? 680 : 1120, height: reading ? 620 : 214))
            panel.center()
            panel.orderFrontRegardless()
            snapshotView = host
            let filing = CommandLine.arguments.contains("--picker-filing")
            if reading || filing {
              Task {
                await session.refresh(session.request)
                guard session.rows.count >= 4 else { exit(205) }
                session.select(session.rows[3], previewing: reading)
                if filing { session.chooseDestination() }
              }
            }
          }
        } else if CommandLine.arguments.contains("--region-adjust") {
          let sample = NSView(frame: CGRect(origin: .zero, size: WorkspaceWindow.initial))
          sample.wantsLayer = true
          sample.layer?.backgroundColor =
            NSColor(calibratedRed: 1, green: 0.89, blue: 0.77, alpha: 1).cgColor
          let title = NSTextField(labelWithString: "周五 · 设计评审")
          title.font = .systemFont(ofSize: 32, weight: .bold)
          title.textColor = .brown
          title.sizeToFit()
          title.setFrameOrigin(CGPoint(x: 300, y: 360))
          sample.addSubview(title)
          let region = RegionView(frame: sample.bounds)
          region.editingEnabled = true
          region.action = { _, _ in }
          region.minimum = 0.5
          region.pixelScale = 2
          region.rect = CGRect(x: 224.5, y: 192, width: 600.5, height: 288)
          region.previous = region.rect
          region.windowPicker = {}
          sample.addSubview(region)
          panel.contentMinSize = .zero
          panel.minSize = .zero
          panel.contentView = sample
          region.subviews.compactMap { $0 as? NSStackView }.first?.arrangedSubviews
            .compactMap { $0 as? NSButton }.first { $0.tag == RegionAction.box.rawValue }?.performClick(nil)
          panel.setContentSize(sample.frame.size)
          panel.center()
          panel.orderFrontRegardless()
          snapshotView = sample
        } else if CommandLine.arguments.contains("--long-paused") || CommandLine.arguments.contains("--long-active") {
          guard let screen = NSScreen.main,
            let controls = try? LongCapture(model: model, screen: screen)
              .alignmentPreview(active: CommandLine.arguments.contains("--long-active"))
          else { exit(5) }
          panel.contentView = controls
          panel.setContentSize(NSSize(width: 500, height: 56))
          panel.center()
          panel.orderFrontRegardless()
          snapshotView = controls
        } else if CommandLine.arguments.contains("--floating-shelf") {
          let hover = ShelfHover()
          hover.active = CommandLine.arguments.contains("--shelf-hover")
          if CommandLine.arguments.contains("--action-hover") {
            hover.armed = true
            hover.action = model.shelfActions.favorites.first
          }
          let card = NSHostingView(rootView: FloatingShelfCard(model: model, id: model.deck.selected,
            hover: hover, expand: {}, hide: {})
            .padding(24)
            .background(LinearGradient(colors: [.indigo, .cyan, .white, .orange, .pink],
              startPoint: .topLeading, endPoint: .bottomTrailing)))
          panel.contentView = card
          panel.setContentSize(NSSize(width: ShelfPlacement.size.width + 48, height: ShelfPlacement.size.height + 48))
          panel.center()
          panel.orderFrontRegardless()
          FileHandle.standardOutput.write(Data("fixture-window=\(panel.windowNumber)\n".utf8))
          snapshotView = card
        } else if CommandLine.arguments.contains("--export-options") {
          let controls = NSHostingView(
            rootView: EditorExportControls(
              options: .constant(ShelfImages(format: .jpeg, quality: 85))
            ).frame(width: 474, height: 236))
          panel.contentView = controls
          panel.setContentSize(NSSize(width: 474, height: 236))
          panel.center()
          panel.orderFrontRegardless()
          snapshotView = controls
        } else if let mode = CommandLine.arguments.first(where: {
          ["--cycle", "--cycle-cards", "--cycle-group", "--cycle-night", "--cycle-search", "--cycle-empty", "--cycle-apps", "--cycle-icons", "--cycle-titles"].contains($0)
        }) {
          snapshotView = switcher.fixture(mode)
        } else {
          panel.center()
          panel.orderFrontRegardless()
          snapshotView = view.superview ?? view
        }
        Task {
          var view = snapshotView
          if CommandLine.arguments.contains("--bar-drag") {
            guard AppEnvironment.sandboxed, self.model.configuring, self.model.tab == .bar,
              await BarArrangement.exerciseDrag(self.panel, model: self.model) else { exit(187) }
          }
          if CommandLine.arguments.contains("--strip-backdrop") || CommandLine.arguments.contains("--shelf-expanded") { try? await Task.sleep(for: .seconds(3)) }
          try? await Task.sleep(for: .milliseconds(450))
          if let expectedBarRows {
            let catalog = self.model.catalog
            guard catalog.listedBarRows.map(\.id) == expectedBarRows,
              catalog.filtered("").map(\.id) == expectedBarRows else { exit(188) }
          }
          if self.model.configuring && CommandLine.arguments.contains("--shortcuts") {
            await self.openShortcutFixture()
          }
          if CommandLine.arguments.contains("--editor-reselect") {
            guard let key = CGEvent(keyboardEventSource: nil, virtualKey: 15, keyDown: true)
            else { exit(23) }
            key.flags = [.maskCommand, .maskShift]
            guard let event = NSEvent(cgEvent: key), self.panel.performKeyEquivalent(with: event)
            else { exit(24) }
            try? await Task.sleep(for: .milliseconds(300))
          }
          if let maskBoard {
            await EditorRedactionStudy.check(editorActivity, in: self.panel)
            guard maskBoard.pasteboardItems?.isEmpty != false else { exit(35) }
            maskBoard.releaseGlobally()
          }
          if CommandLine.arguments.contains("--editor-tool") {
            guard
              let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: self.panel.windowNumber, context: nil, characters: "8",
                charactersIgnoringModifiers: "8", isARepeat: false, keyCode: 28),
              self.panel.performKeyEquivalent(with: event)
            else { exit(14) }
            try? await Task.sleep(for: .milliseconds(300))
          }
          if CommandLine.arguments.contains("--editor-opacity") {
            guard
              let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: self.panel.windowNumber, context: nil, characters: "]",
                charactersIgnoringModifiers: "]", isARepeat: false, keyCode: 30),
              self.panel.performKeyEquivalent(with: event)
            else { exit(16) }
            try? await Task.sleep(for: .milliseconds(300))
          }
          if CommandLine.arguments.contains("--editor-reading") {
            guard
              let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: self.panel.windowNumber, context: nil, characters: "o",
                charactersIgnoringModifiers: "o", isARepeat: false, keyCode: 31),
              self.panel.performKeyEquivalent(with: event), editorReading.active
            else { exit(6) }
            await editorReading.task?.value
            guard editorReading.text.contains("Friday") else { exit(7) }
            try? await Task.sleep(for: .milliseconds(300))
          }
          if pinStudy {
            guard
              let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: self.panel.windowNumber, context: nil, characters: "t",
                charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17),
              self.panel.performKeyEquivalent(with: event)
            else { exit(10) }
            for _ in 0..<100 where self.model.pins.count == 0 {
              try? await Task.sleep(for: .milliseconds(30))
            }
            guard self.model.pins.count == 1,
              let pin = NSApp.windows.first(where: { $0.delegate === self.model.pins }),
              pin.level == .floating, let content = pin.contentView
            else { exit(11) }
            guard pin.contentMinSize == CGSize(width: 420, height: 145) else { exit(13) }
            pin.setContentSize(pin.contentMinSize)
            try? await Task.sleep(for: .milliseconds(300))
            view = content
          }
          if let colorBoard {
            let result = colorBoard.string(forType: .string)
            colorBoard.releaseGlobally()
            guard result == "#FFFFFF" else { exit(8) }
          }
          view.layoutSubtreeIfNeeded()
          let visibleCards = self.panel.frame.width == WorkspaceWindow.initial.width ? 4 : 3
          if CommandLine.arguments.contains("--fixtures"),
            CommandLine.arguments.contains("--paste")
              || CommandLine.arguments.contains("--paste-queue"),
            !CommandLine.arguments.contains("--paste-batch"),
            !CommandLine.arguments.contains("--clip-exclusions"),
            !CommandLine.arguments.contains("--clip-preview"),
            !ClipDropTarget.verifyTargets(in: view,
              expected: self.model.clipMigration.active || self.model.clipMCP.active ? [] : Set(self.model.history.entries.suffix(visibleCards).map(\.id)),
              expectedDestinations: self.model.clipMigration.active || self.model.clipMCP.active ? 0 : 1)
          {
            exit(17)
          }
          guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(2) }
          view.cacheDisplay(in: view.bounds, to: image)
          guard let png = image.representation(using: .png, properties: [:]) else { exit(3) }
          do { try png.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) } catch {
            exit(4)
          }
          if CommandLine.arguments.contains("--shelf-recovery-check") {
            await self.verifyShelfRecovery()
          }
          if CommandLine.arguments.contains("--awake-timing-check") { await self.verifyAwakeTiming() }
          if CommandLine.arguments.contains("--bar-search-check") || CommandLine.arguments.contains("--bar-strip-check") {
            await self.verifyBarAlternatives()
          }
          if CommandLine.arguments.contains("--shelf-content"),
            self.panel.frame.size == WorkspaceWindow.minimum, !CommandLine.arguments.contains("--clay-dark") {
            await self.verifyShelfReadingSelection()
          }
          if CommandLine.arguments.contains("--reading-actions") { await self.verifyReadingControls() }
          if CommandLine.arguments.contains("--workspace-export-check") { await self.verifyImageControls() }
          if CommandLine.arguments.contains("--workspace-stop-check") { await self.verifySidebarStop() }
          if CommandLine.arguments.contains("--picker-drag"), CommandLine.arguments.contains("--picker-compact") {
            await self.verifyPickerDrag()
          }
          if CommandLine.arguments.contains("--clip-card-check") { await self.verifyClipCards() }
          if previewConflict {
            if CommandLine.arguments.contains("--preferences"),
              self.panel.frame.size == WorkspaceWindow.minimum {
              await self.verifyHistoryBackup()
            }
            // Discard only the in-memory fixture before the unsaved-data check on quit.
            self.model.historyStorage.previewConflict(false)
            self.model.shelfStorage.previewConflict(false)
          }
          if CommandLine.arguments.contains("--editor-returns") { await self.verifyEditorReturns() }
          if CommandLine.arguments.contains("--workspace-roundtrip") { await self.verifyWorkspaceWindow() }
          if CommandLine.arguments.contains("--draft-roundtrip") { await self.verifyDraftRoundTrip() }
          if CommandLine.arguments.contains("--workspace-focus") {
            await self.verifyWorkspaceFocus()
          }
          if pinStudy {
            view.window?.cancelOperation(nil)
            guard self.model.pins.count == 0 else { exit(12) }
          }
          NSApp.terminate(nil)
        }
        return
      }
    #endif
    Task.detached(priority: .utility) { ShelfScratch.cleanExpired(); ShelfPromiseDirectory.cleanExpired() }
    model.catalog.barStorage.restore(model.catalog)
    model.wheel.loadPreferences(.standard, autosave: true)
    model.wheel.buttons.load(.standard)
    model.wheel.resumeIfRequested()
    model.shortcut.mouseConflict = { [weak model] chord in
      guard let model else { return true }
      return chord.overlapsMouseRules(model.wheel.buttons.rules)
    }
    model.wheel.buttons.conflict = { [weak model] key in
      model?.shortcut.overlapsMouse(key) ?? true
    }
    for event in [
      NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
      NSWorkspace.sessionDidResignActiveNotification,
      NSWorkspace.activeSpaceDidChangeNotification,
    ] {
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(clearDesktopContent(_:)), name: event, object: nil)
    }
    EditorPreview.shared.start()
    model.floatShelf = { [weak self] id in
      guard let self else { return }
      self.floats.present(id, host: self)
    }
    model.pruneShelves = { [weak self] in
      guard let self else { return }
      self.floats.retain(Set(self.model.deck.pages.map(\.id)))
      self.floats.refresh(self.model)
    }
    model.shelfAutoHide.changed = { [weak self] in
      guard let self else { return }
      self.floats.refresh(self.model)
    }
    model.shelfTriggers.changed = { [weak self] in
      guard let self else { return }
      self.dragMonitor.configure(self)
    }
    dragMonitor.configure(self)
    NSApp.servicesProvider = self
    NotificationCenter.default.addObserver(
      self, selector: #selector(clockChanged), name: .NSSystemClockDidChange, object: nil)
    model.restoreLibraries()
    ShelfIntentBridge.host = self
    model.shortcut.restore(firstLaunchDefaults: true)
    menuShot.start(ready: { [weak self] statusMenu in
      guard let self else { return false }
      let allowedBySheet = statusMenu
        ? self.sheetDecision(for: .floatingTool) == .proceed
        : sheetOwner == nil
      return (statusMenu || (workspaceVisible && NSApp.isActive)) && allowedBySheet
        && !model.busy && model.editing == nil && NSApp.modalWindow == nil
        && model.shortcut.bindings[.area] != nil
    }, deliver: { [weak self] still in
      self?.model.capture(.area, keepWorkspace: true, menuStill: still)
    })
    if model.shortcut.cycleRulesDamaged {
      model.say("切换规则无法读取，所有切换组合已暂停。请检查窗口切换中的切换例外")
    } else if model.shortcut.bindingsDamaged {
      model.say("额外切换组合无法读取，已保留原设置。请检查全局快捷键")
    } else if !model.shortcut.conflicts.isEmpty || model.shortcut.hasCycleConflict {
      model.say("部分快捷键冲突，请到设置检查")
    }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.autosaveName = "Item-0"
    status = item
    model.divider.changed = { [weak self] in
      self?.refreshPowerStatus()
    }
    model.divider.didCollapse = nil
    #if !QIQIAO_STORE
    // Store grouping affects Qiqiao's own strip. Do not register readers
    // or repair callbacks for the system menu bar in that build.
    // A routine reveal only reads the order; a repair follows the next collapse.
    model.divider.revealedPlacements = { [weak self] screen, display, rules in
      await self?.model.revealedPlacements(rules: rules, screen: screen, display: display)
    }
    model.divider.repairOrder = { [weak self] in
      self?.model.arrangeStatusItems(trigger: .orderRepair)
    }
    model.divider.canRepairOrder = { [weak self] in
      guard let self else { return false }
      return !self.model.busy && self.model.editing == nil && self.model.scrolling == nil
        && BarBoundary.idle && AXIsProcessTrusted() && CGPreflightPostEventAccess()
    }
    #endif
    model.divider.anchor = item
    model.divider.replaceAnchor = { [weak self] replacement in
      guard let self else { return }
      status?.button?.subviews.compactMap { $0 as? StatusDrop }.forEach { $0.removeFromSuperview() }
      status = replacement
      replacement.button?.alignment = .center
      replacement.button?.imagePosition = .imageOnly
      bindStatusButton()
    }
    model.divider.repairAnchor = { [weak self] in self?.repairStatus() }
    model.divider.anchorBound = { [weak self] in
      guard let self, let button = status?.button else { return false }
      return button.target === self && button.action == #selector(toggle) && button.isEnabled
    }
    model.divider.anchorReachable = { [weak self] in self?.statusReachable ?? false }
    model.divider.nextSection = { [weak self] in self?.openBarSection(nil) }
    model.divider.notice = { [weak self] message in self?.model.say(message) }
    NotificationCenter.default.addObserver(
      self, selector: #selector(restoreBar),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(restoreBar), name: NSWorkspace.didWakeNotification, object: nil)
    for event in [NSWorkspace.didTerminateApplicationNotification,
                  NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.screensDidWakeNotification] {
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(boundaryChanged(_:)), name: event, object: nil)
    }
    model.power.changed = { [weak self] in self?.refreshPowerStatus() }
    bindStatusButton()
    Task { [weak self] in
      await self?.model.catalog.barStorage.drain()
      guard let self else { return }
      // Let MenuBarAgent attach the control before applying saved visibility.
      if model.divider.compact && model.divider.applicationMode {
        for _ in 0..<10 where !self.statusReachable {
          guard model.divider.mode == .off, model.divider.applicationMode else { return }
          do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
        }
        guard self.statusReachable else { return }
      }
      model.divider.restoreAtLaunch()
      #if PREVIEW_FIXTURES
        BarLiveCheck.start(model: model)
      #endif
    }
    #if !QIQIAO_STORE
      #if !PREVIEW_FIXTURES
        LogiButtonCoordinator.shared.bindAppHooks(
          quickAction: { [weak self] action in self?.model.shortcut.invoke?(action) },
          notice: { [weak self] text in self?.toolNotice.notice(text) }
        )
      #endif
    #endif
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(changedApp(_:)),
      name: NSWorkspace.didActivateApplicationNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(appStarted(_:)), name: NSWorkspace.didLaunchApplicationNotification,
      object: nil)
    // Menu-only apps can enter and leave runningApplications without the
    // launch/terminate notifications sent for regular applications.
    barAppObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.old, .new]) { [weak self] _, change in
      let checkInput = InputConflict.needsRecheck(change)
      Task { @MainActor [weak self] in
        guard let self else { return }
        // Input utilities often have no Dock icon and no regular launch notification.
        let wheel = model.wheel
        if wheel.waitingForMouseTool || wheel.waitingButtonsForMouseTool
          || (checkInput && (wheel.enabled || wheel.buttons.enabled)) {
          wheel.reconcileMouseTool()
        }
        #if !QIQIAO_STORE
          #if !PREVIEW_FIXTURES
            let logi = LogiButtonCoordinator.shared
            if checkInput || !logi.interceptorActive { logi.reconcile() }
          #endif
        #endif
        // LSUIElement launches need to update the allowlist even with settings closed.
        guard (workspaceVisible && model.tab == .bar && model.observingCatalog)
          || (model.divider.compact && model.divider.applicationMode && model.divider.mode != .off)
        else {
          barAccessories = nil
          return
        }
        let accessories = Set(NSWorkspace.shared.runningApplications.compactMap { app in
          app.activationPolicy == .accessory && !app.isTerminated ? app.processIdentifier : nil
        })
        guard accessories != barAccessories else { return }
        barAccessories = accessories
        if workspaceVisible && model.tab == .bar && model.observingCatalog {
          refreshCatalog()
        } else {
          model.divider.refreshVisibility()
        }
      }
    }
    for name in [
      NSWorkspace.didWakeNotification, NSWorkspace.didLaunchApplicationNotification,
      NSWorkspace.didTerminateApplicationNotification,
      NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
    ] {
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(refreshCatalog), name: name, object: nil)
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(refreshCatalog),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = banner }
    model.launch.apply(to: model.power)
    readyForImages = true
    if let file = launchImage {
      launchImage = nil
      openImage(file)
    } else {
      #if !PREVIEW_FIXTURES
        FirstUse.shared.onStart = { [weak self] in self?.openStatusSettings() }
        FirstUse.shared.onExplore = { [weak self] in
          guard let self, !isTerminating, !model.busy, model.editing == nil,
            NSApp.modalWindow == nil, !revealActiveSheetIfPresent() else { return }
          model.select(.shelf)
          show()
        }
        FirstUse.shared.offer()
        Task { [weak self] in await self?.model.pins.restoreSavedPins() }
      #endif
      // AppKit may attach the button window one run loop after registration.
      startupCheck = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
        guard let self, !workspaceVisible, !FirstUse.shared.isVisible else { return }
        repairStatus()
        if !statusReachable && !model.busy && model.editing == nil {
          model.openStartup()
          model.say("菜单栏入口暂不可见，已打开设置")
          show()
        }
      }
    }
    model.updater.onNewVersion = { [weak self] version in
      guard let self, !self.model.busy, self.model.editing == nil, self.toolNotice.window == nil else { return false }
      self.toolNotice.updateNotice(version) { [weak self] in
        self?.showUpdateSettings()
      }
      return true
    }
    model.updater.startBackgroundScheduler()
  }
  private var barAppObservation: NSKeyValueObservation?
  private var barAccessories: Set<pid_t>?
  private var pendingRefresh: Task<Void, Never>?
  @objc func clearDesktopContent(_ notification: Notification) {
    visibleOrderCheck?.cancel()
    model.divider.cancelArrangement()
    if notification.name != NSWorkspace.activeSpaceDidChangeNotification { model.clipExchange.stop() }
    clipPicker.dismiss()
    toolNotice.close()
    model.shotResult.close()
    model.wheel.foregroundChanged()
    if notification.name == NSWorkspace.activeSpaceDidChangeNotification {
      if workspaceVisible && model.browsingCatalog && model.tab == .windows && model.catalog.filters.desktopScope != .all {
        model.catalog.refresh(bar: false)
      }
      if !model.barStrip.pinned { model.barStrip.close() }
      model.divider.recheck()
      model.divider.refreshVisibility()
    } else {
      model.divider.desktopSuspended(notification)
    }
    if notification.name != NSWorkspace.activeSpaceDidChangeNotification {
      model.restoreAfterShot = nil
      model.shotBatch?.suspend()
      // Conceal the workspace on sleep or a user switch without resetting drafts.
      if let panel = workspacePanel, panel.isVisible && !panel.isMiniaturized {
        panel.orderOut(nil)
      }
    #if !QIQIAO_STORE
      model.cloudSharing.suspend()
    #endif
      model.wheel.suspendForSessionChange()
      switcher.suspend()
      model.barStrip.close()
      model.cycleProfile.close()
      model.clipMigration.reset()
      model.clipMCP.invalidate()
      model.folderWatch.suspend()
      let reason = notification.name == NSWorkspace.sessionDidResignActiveNotification
        ? "已切换用户，这批文件未加入，请重新添加"
        : "休眠中断了接收，本批未加入，请重新添加"
      model.interruptShelfIntake(reason)
      model.shareReceipts.removeAll()
      model.shelfActionRunner.suspend()
      dragMonitor.cancel()
      floats.retain([])
    }
    model.shotTask?.cancel()
    model.lastShot = nil
    model.cancelPendingPaste()
    clearPreview()
    if notification.name != NSWorkspace.activeSpaceDidChangeNotification { model.reading.close() }
  }
  @objc func clearPreview() {
    switcher.cancel()
    model.catalog.preview.clear()
    model.catalog.tabs.clear()
  }
  @objc private func recheckBarAccess() {
    guard model.tab == .bar, model.catalog.isBar, panel.isVisible else { return }
    model.catalog.refreshBarAccessIfNeeded()
  }

  private var visibleOrderCheck: Task<Void, Never>?
  private func scheduleVisibleOrderCheck() {
    visibleOrderCheck?.cancel()
    visibleOrderCheck = nil
  }

  @objc func refreshCatalog() {
    model.divider.refreshVisibility()
    model.barStrip.changed()
    model.divider.recheck()
    clearPreview()
    pendingRefresh?.cancel()
    guard workspaceVisible, model.observingCatalog else { return }
    pendingRefresh = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled, let self, self.panel.isVisible,
        self.model.observingCatalog
      else { return }
      self.model.catalog.refresh(bar: self.model.tab == .bar)
    }
  }
  @objc func changedApp(_ notification: Notification) {
    model.wheel.foregroundChanged()
    model.divider.foregroundChanged()
    let id = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
      .bundleIdentifier
    model.recordingForegroundChanged(id)
  }
  @objc func clockChanged() {
    model.expireHistory()
    model.power.clockChanged()
  }
  private var startupCheck: Task<Void, Never>?
  private func bindStatusButton() {
    guard let button = status?.button else { return }
    if !button.subviews.contains(where: { $0 is StatusDrop }) {
      let receiver = StatusDrop(frame: button.bounds)
      receiver.host = self
      receiver.autoresizingMask = [.width, .height]
      receiver.registerForDraggedTypes(ShelfContentBoard.types)
      button.addSubview(receiver)
    }
    button.isEnabled = true
    button.target = self
    button.action = #selector(toggle)
    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    refreshPowerStatus()
  }
  private func repairStatus() {
    guard let status else { return }
    if !status.isVisible { status.isVisible = true }
    bindStatusButton()
  }
  private var statusReachable: Bool {
    guard let status, status.isVisible, let button = status.button, button.target === self,
      button.action == #selector(toggle), let window = button.window, let screen = window.screen
    else { return false }
    return StatusEntry.fits(window.frame, screen: screen.frame,
      left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea)
  }
  private func refreshPowerStatus() {
    guard let button = status?.button else { return }
    let power = model.power
    var state = "七巧"
    if power.active {
      state += power.display ? "\n保持屏幕常亮" : "\n保持系统唤醒"
      state += "\n" + power.sessionSummary
    } else if let reason = power.lastReason {
      state += "\n" + reason
    }
    button.image = PowerStatusIcon.bird(label: state, collapsed: model.divider.mode == .collapsed)
    wakeIndicator.update(on: button, active: power.active, colored: model.colorPowerIcon)
    button.title = button.image == nil ? (power.active ? "醒" : "巧") : ""
    button.contentTintColor = nil
    let action = model.statusClick
    if action == .divider && model.presentsBarStrip {
      state += "\n单击显示或关闭下方浮条"
    } else if action == .divider && model.divider.mode == .off {
      state += "\n单击设置图标分组"
    } else if action == .divider && model.divider.compact {
      state += model.divider.mode == .collapsed ? "\n单击展开收起组" : "\n单击收起图标"
    } else { state += "\n单击" + action.title }
    if model.divider.mode != .off {
      if !model.divider.compact || action != .divider { state += model.divider.mode == .collapsed ? "\n普通区已收起" : "\n普通区已展开" }
      if model.divider.privateMode == .collapsed { state += "\n最左区已收起" }
      state += "\n" + model.divider.optionHint
      if model.divider.showingAllTemporarily { state += "\n临时显示全部中" }
    }
    if model.divider.mode != .off { state += "\n⇧ 点击翻组" }
    button.toolTip = state + "\n右键选择唤醒时长或打开七巧设置"
    for receiver in button.subviews.compactMap({ $0 as? StatusDrop }) {
      receiver.toolTip = (button.toolTip ?? state) + "\n拖入文件加入当前架，⇧ 拖入新建架，⌥ 拖入单张图片进行标注"
    }
    button.setAccessibilityLabel(button.toolTip)
  }
  private func newFloatingShelf(clipboard: Bool) {
    guard model.acceptsShelfFiles else { toolNotice.notice("请先完成当前操作"); return }
    guard !model.shelfArchiveBlocked else { toolNotice.notice(ShelfIntakeError.archive.rawValue); return }
    if clipboard {
      let accepted = model.acceptShelfBoard(.general, to: .new, activate: false, floatOnSuccess: true) {
        [weak self] text in self?.toolNotice.notice(text)
      }
      if !accepted { toolNotice.notice(model.note) }
    } else {
      let origin = model.deck.selected
      var created: UUID?
      if model.changeShelf(origin, { next in
        try next.create()
        created = next.selected
        try next.select(origin)
      }), let created {
        floats.present(created, host: self)
      } else { toolNotice.notice(model.note) }
    }
  }

  func openClipboard(_ action: QuickAction) {
    // Allow global clipboard shortcuts from other apps even when a background settings sheet
    // is open on the workspace panel; only defer during active migration or a foreground sheet.
    guard !model.clipMigration.busy, sheetDecision(for: .floatingTool) == .proceed else { return }
    let advance = action == .advanceStack
    if advance && (model.historyStorage.restoring || !PasteTarget.sessionActive) { return }
    let queue = action != .pasteList
    let preferences = model.invokingFromPreferences
    if !advance && !preferences && clipPicker.toggleOff(queue: queue) { return }
    model.expireHistory()
    model.pasteTask?.cancel()
    let copyOnly = queue || preferences || UserDefaults.standard.bool(forKey: HistoryLifetime.copyKey)
    let target = copyOnly ? nil : capturePasteTarget(.picker)
    if !clipPicker.switchMode(queue: queue, target: target, focus: !advance) {
      clipPicker.present(model, target: target, queue: queue) { [weak self] in
        guard let self else { return }
        if self.revealActiveSheetIfPresent() { return }
        self.model.configure(.paste)
        self.show()
      }
    }
    if advance { clipPicker.advance() }
  }

  func showControls(_ module: Module) {
    guard !model.busy, model.editing == nil, NSApp.modalWindow == nil else { return }
    if revealActiveSheetIfPresent() { return }
    if model.tab != module || !model.configuring || !model.query.isEmpty { model.configure(module) }
    show()
  }

  private func togglePower() {
    if !model.togglePower() { showControls(.awake) }
  }
  private func scheduleCompactDisplayRecovery() {
    barDisplayRecovery?.cancel()
    // If our status item is already reachable right away, reapply immediately to minimize flash.
    if model.divider.compact && statusReachable
      && model.divider.mode != .off && !model.divider.showingAllTemporarily
      && (model.divider.mode == .collapsed || model.divider.hidingPrivate)
    {
      model.divider.recheck()
      model.divider.refreshVisibility(force: true)
    }
    barDisplayRecovery = Task { [weak self] in
      // Wait briefly for display geometry / ControlCenter to settle; only force-reapply again
      // if statusReachable wasn't ready initially or if excluded icons are actually exposed on screen.
      do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
      guard let self, !Task.isCancelled else { return }
      let waitedForReachable = !self.statusReachable
      // About three seconds. A display that is being restored, for example when
      // a remote desktop session ends, can take longer than one second to attach
      // our icon again, and nothing can be collapsed until it is back.
      for _ in 0..<34 where !self.statusReachable {
        guard !Task.isCancelled else { return }
        self.repairStatus()
        do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
      }
      guard !Task.isCancelled, self.model.divider.compact else { return }
      if self.statusReachable {
        self.model.divider.recheck()
        let shouldHide = self.model.divider.mode != .off && !self.model.divider.showingAllTemporarily
          && (self.model.divider.mode == .collapsed || self.model.divider.hidingPrivate)
        if shouldHide && (waitedForReachable || self.model.divider.hasExposedHiddenItems) {
          self.model.divider.refreshVisibility(force: true)
        }
        // Secondary settle check: only intervene if ControlCenter re-exposed any hidden icons,
        // avoiding any unnecessary second flash when hiding already held.
        for delay in [250, 600] {
          do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
          guard !Task.isCancelled, self.model.divider.compact, self.statusReachable,
            self.model.divider.mode != .off, !self.model.divider.showingAllTemporarily,
            self.model.divider.mode == .collapsed || self.model.divider.hidingPrivate
          else { return }
          if self.model.divider.hasExposedHiddenItems {
            self.model.divider.refreshVisibility(force: true)
          }
        }
      } else if !self.model.divider.showingAllTemporarily {
        // Qiqiao's own status icon stayed unreachable after settling. Show the
        // icons for now; the divider returns to the groups once the icon is back.
        self.model.divider.suspend(nil)
      }
    }
  }

  @objc func restoreBar() {
    model.wheel.displaysChanged()
    if workspaceVisible { recoverWorkspaceFrame() }
    model.barStrip.close()
    dragMonitor.cancel()
    floats.recover()
    if let batch = model.shotBatch, batch.windows.panel != nil {
      if batch.phase == .reviewing, let window = batch.windows.panel,
         let frame = WorkspaceWindow.recoveredFrame(window.frame, visibleFrames: NSScreen.screens.map(\.visibleFrame)) {
        window.setFrame(frame, display: true)
      } else if !batch.delivering { batch.showCounter() }
    }
    model.shotTask?.cancel()
    model.lastShot = nil
    model.expireHistory()
    model.power.reconcile()
    repairStatus()
    // A screen configuration notification can arrive while display geometry is still settling.
    // On macOS 27 compact mode, wait for the status item to settle and force-reapply visibility
    // rather than immediately expanding all managed icons.
    if model.divider.compact {
      if statusReachable {
        model.divider.recheck()
      }
      scheduleCompactDisplayRecovery()
    } else if model.divider.showingAllTemporarily {
      model.divider.recheck()
    } else {
      model.divider.expand(automatic: false)
    }
  }
  @objc private func boundaryChanged(_ notification: Notification) {
    if model.wheel.waitingForMouseTool || model.wheel.waitingButtonsForMouseTool {
      model.wheel.reconcileMouseTool()
    }
    #if !QIQIAO_STORE
      #if !PREVIEW_FIXTURES
        LogiButtonCoordinator.shared.reconcile(
          restart: notification.name != NSWorkspace.didTerminateApplicationNotification)
      #endif
    #endif
    if model.divider.compact && model.divider.applicationMode && model.divider.mode != .off {
      if notification.name == NSWorkspace.screensDidWakeNotification
        || notification.name == NSWorkspace.sessionDidBecomeActiveNotification
      {
        scheduleCompactDisplayRecovery()
      } else {
        model.divider.refreshVisibility()
      }
    }
  }

  private func alignBoundary() {
    model.arrangeStatusItems(trigger: .routineReveal)
  }
  @objc func appStarted(_ n: Notification) {
    if InputConflict.menuBar.matches((n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier), model.divider.mode != .off
    {
      model.divider.stop()
      model.say("其他菜单栏工具已启动，已取消分隔")
    }
    if InputConflict.mouse.matches((n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier), model.wheel.enabled || model.wheel.buttons.enabled
    {
      model.wheel.yieldToMouseTool()
      model.say("其他鼠标增强工具已启动，已恢复系统鼠标操作")
    }
  }
  func restorePanelLayout(in available: CGSize, attaching host: NSHostingView<Panel>) {
    let size = WorkspaceWindow.launchSize(available: available, preferred: model.launch.preferredWorkspaceSize)
      ?? WorkspaceWindow.minimum
    host.sizingOptions = []
    host.safeAreaRegions = []
    panel.styleMask = WorkspaceWindow.style
    panel.level = .normal
    panel.collectionBehavior = [.moveToActiveSpace, .managed, .participatesInCycle]
    panel.isMovableByWindowBackground = false
    panel.title = "七巧"
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.titlebarSeparatorStyle = .none
    panel.contentMinSize = WorkspaceWindow.minimum
    panel.setContentSize(size)
    panel.center()
  }

  func windowDidEndLiveResize(_ notification: Notification) {
    // Don't let startup fitting, display changes, zoom or a temporary panel resize
    // overwrite a deliberately chosen size.
    guard notification.object as? NSWindow === panel,
      !panel.styleMask.contains(.fullScreen), !panel.isMiniaturized else { return }
    model.launch.rememberWorkspaceSize(panel.frame.size)
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard let panel = workspacePanel, sender === panel else { return true }
    if panel.attachedSheet == nil && !model.clipMigration.busy && !model.cycleProfile.busy {
      dismiss()
      // Only a deliberate close ends the view lifetime. Overlay transitions,
      // screen lock and hiding for a capture must preserve in-progress drafts.
      if !model.busy, !panel.isVisible, !panel.styleMask.contains(.fullScreen),
        panel.contentView is NSHostingView<Panel> {
        workspaceDetached = true
        panel.contentView = nil
      }
    }
    return false
  }

  private func togglePanel() {
    if workspaceVisible && panel.isOnActiveSpace && panel.isKeyWindow { dismiss(); return }
    openWorkspace()
  }
  private var workspaceDetached = false
  private func showUpdateSettings() {
    guard !model.busy, model.editing == nil else { return }
    if revealActiveSheetIfPresent() { return }
    model.openUpdate()
    show()
  }

  private func openWorkspace() {
    if !workspaceDetached, !(panel.contentView is NSHostingView<Panel>),
      !model.busy, model.editing == nil {
      model.configure(model.launch.lastModule)
    }
    show()
  }
  var capturePasteTarget: (PasteTarget.Source) -> PasteTarget? = { PasteTarget(source: $0) }

  private func recoverWorkspaceFrame() {
    guard !panel.isMiniaturized, !panel.inLiveResize,
      !panel.styleMask.contains(.fullScreen),
      let recovered = WorkspaceWindow.recoveredFrame(
        panel.frame, visibleFrames: NSScreen.screens.map(\.visibleFrame))
    else { return }
    panel.setFrame(recovered, display: true)
  }

  @discardableResult private func installPanelContent(restoring: Bool = false) -> NSHostingView<Panel> {
    let view = NSHostingView(rootView: Panel(model: model, workspace: panel))
    let available = restoring ? (panel.screen ?? NSScreen.main)?.visibleFrame.size : nil
    restorePanelLayout(in: available ?? CGSize(width: 1440, height: 900), attaching: view)
    panel.contentView = view

    return view
  }

  private func exposeWorkspace(_ visible: Bool) {
    // Keep background tools menu-only, but let a real workspace participate
    // in the Dock and Command-Tab until the user closes it.
    guard NSApp.delegate === self, !isTerminating else { return }
    let policy: NSApplication.ActivationPolicy = visible ? .regular : .accessory
    if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    workspacePanel?.hidesOnDeactivate = false
  }

  func show() {
    clipPicker.dismiss()
    if !model.barStrip.pinned { model.barStrip.close() }
    startupCheck?.cancel()
    model.expireHistory()
    switcher.cancel()
    guard !model.busy else { return }
    if model.revealEditor() { return }
    model.pasteTask?.cancel()
    // Changing style or deminiaturizing can make this window key before we sample the caller.
    if !panel.isVisible || panel.isMiniaturized || backgroundWorkspace {
      model.pasteTarget = model.modulePreferences || model.settings || UserDefaults.standard.bool(forKey: HistoryLifetime.copyKey) ? nil : capturePasteTarget(.strict)
    }
    if workspaceDetached {
      // Keep the existing screen, frame and current module across explicit closes.
      let view = NSHostingView(rootView: Panel(model: model, workspace: panel))
      view.sizingOptions = []
      view.safeAreaRegions = []
      panel.contentView = view
      workspaceDetached = false
    } else if !(panel.contentView is NSHostingView<Panel>) {
      installPanelContent(restoring: true)
    }
    if panel.isMiniaturized { panel.deminiaturize(nil) }
    recoverWorkspaceFrame()
    model.loadBarArrangement()
    if !panel.isVisible && model.query.isEmpty {
      // Do not open an input method indicator over the brand on first show.
      panel.initialFirstResponder = panel.contentView
      panel.makeFirstResponder(nil)
    }
    exposeWorkspace(true)
    NSApp.activate()
    panel.makeKeyAndOrderFront(nil)
  }
  func dismiss() {
    model.cycleProfile.close()
    model.wheel.trial.cancel()
    if model.wheel.buttons.editing, let panel = workspacePanel, let sheet = panel.attachedSheet {
      panel.endSheet(sheet, returnCode: .cancel)
    }
    model.divider.editingPrivate = false
    model.wheel.buttons.editing = false
    model.wheel.closeDevices()
    model.wheel.editingPreset = false
    if model.wheel.editingRules {
      model.wheel.editingRules = false
      if let panel = workspacePanel, let sheet = panel.attachedSheet { panel.endSheet(sheet, returnCode: .cancel) }
    }
    if model.clipMCP.active { model.clipMCP.leave() }
    if model.clipMigration.active { model.clipMigration.reset() }
    workspacePanel?.orderOut(nil)
    exposeWorkspace(false)
    model.reading.close()
    if !model.shotFeedback.asking { model.editingFeedback = false }
    model.pasteTarget = nil
    model.query = ""
    model.catalog.clear()
    if !model.settings && !model.modulePreferences &&
      (model.tab == .paste || model.tab == .windows || model.tab == .bar) {
      model.configure(model.tab)
    }
  }
  func windowDidResignKey(_ notification: Notification) {
    model.wheel.trial.cancel()
    model.pasteTarget = nil
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if (panel.isVisible || panel.isMiniaturized || model.busy || model.editing != nil) {
      if !model.busy, !model.revealEditor() {
        if panel.isMiniaturized { panel.deminiaturize(nil) }
        panel.makeKeyAndOrderFront(nil)
      }
      return false
    }
    recoverMenuBar()
    if model.busy {
      model.whenReady = { [weak self] in self?.reopenPanel() }
    } else {
      reopenPanel()
    }
    return true
  }
  private func recoverMenuBar() {
    model.divider.cancelArrangement()
    // Reopening Qiqiao is how the user asks for every icon to stay on screen.
    model.divider.abandonResume()
    repairStatus()
    model.divider.keepOpen(model.divider.compact ? "已显示全部图标" : "分隔符保持展开，按住 ⌘ 可调整图标位置")
  }
  private func reopenPanel() {
    if model.editing == nil, NSApp.modalWindow == nil, panel.attachedSheet == nil {
      if model.divider.mode != .off { model.configure(.bar) }
      else { model.openStartup() }
    }
    show()
  }
  var isTerminating: Bool { model.terminationPending }
  var presentQuitAlert: (NSAlert) -> NSApplication.ModalResponse = { alert in
    // A selection panel is above ordinary modal windows.
    if NSApp.windows.contains(where: { $0.isVisible && $0.contentView is RegionView }) {
      alert.window.level = .screenSaver
    }
    return alert.runModal()
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    prepareForTermination { sender.reply(toApplicationShouldTerminate: $0) }
  }

  func prepareForTermination(_ reply: @escaping @MainActor (Bool) -> Void) -> NSApplication.TerminateReply {
    if let modal = NSApp.modalWindow {
      modal.makeKeyAndOrderFront(nil)
      model.updater.disarmPendingInstall()
      return .terminateCancel
    }
    if revealActiveSheetIfPresent() {
      model.updater.disarmPendingInstall()
      return .terminateCancel
    }
    if let editor = model.editing as? EditorWindow, editor.activity.progress != nil {
      model.revealEditor()
      return .terminateCancel
    }
    if model.clipMigration.busy {
      model.say("请等待剪贴板迁移完成再退出")
      return .terminateCancel
    }
    if model.cycleProfile.busy {
      model.say("请等待切换设置文件处理完成再退出")
      return .terminateCancel
    }
    if model.clipEditor?.hasChanges == true {
      let alert = NSAlert()
      alert.messageText = "剪贴板还有未完成的编辑"
      alert.informativeText = "退出会丢弃本次编辑，原记录和已导出的文件不受影响。"
      alert.addButton(withTitle: "继续编辑")
      alert.addButton(withTitle: "放弃并退出")
      guard presentQuitAlert(alert) == .alertSecondButtonReturn else {
        model.updater.disarmPendingInstall()
        model.select(.paste)
        show()
        return .terminateCancel
      }
    }
    // Modal alerts run their own event loops. Record exactly which shots
    // the user is allowing us to discard, including closed temporary pages.
    let confirmed = pendingShots
    guard confirmDiscardingShots() else {
      model.updater.disarmPendingInstall()
      return .terminateCancel
    }
    let stores = [model.historyStorage, model.shelfStorage]
    let bar = model.catalog.barStorage
    func needsDrain() -> Bool {
      model.contentTask != nil || model.imageJob.running || model.shelfActionRunner.busy
        || ShotFileHandoff.pending || bar.busy || stores.contains(where: { $0.busy })
    }
    // Quiesce new inputs without destroying the watcher, its scheduled resume,
    // or an in-flight folder stream on a veto.
    model.terminationPending = true
    let warned = model.unsavedStores
    let asynchronous = needsDrain()
    if !asynchronous {
      guard canQuit() else { cancelTermination(); return .terminateCancel }
      // A receiver can claim a file while the save warning is on screen.
      if !needsDrain() && pendingShots.covered(by: confirmed) { return .terminateNow }
    }
    Task {
      if asynchronous, !warned.isEmpty, !canQuit() {
        cancelTermination()
        reply(false)
        return
      }
      model.cancelPromises()
      model.shelfActionRunner.cancelCloudWait()
      await model.contentTask?.value
      await model.imageJob.task?.value
      await model.shelfActionRunner.wait()
      for store in stores { await store.drain() }
      await bar.drain()
      await ShotFileHandoff.drain()
      // A save can fail and a new screenshot can arrive during the flush.
      // Consent for older data does not cover either change.
      guard model.unsavedStores.isSubset(of: warned) || canQuit(),
        pendingShots.covered(by: confirmed) || confirmDiscardingShots()
      else {
        cancelTermination()
        reply(false)
        return
      }
      await ShotFileHandoff.drain()
      reply(true)
    }
    return .terminateLater
  }

  private struct PendingShots {
    let files: Set<URL>
    let draft: UUID?
    let batch: ObjectIdentifier?
    let delivering: Bool

    func covered(by previous: Self) -> Bool {
      !delivering && files.isSubset(of: previous.files)
        && (draft == nil || draft == previous.draft) && (batch == nil || batch == previous.batch)
    }
  }

  private var pendingShots: PendingShots {
    let batch = model.shotBatch
    let files = model.deck.temporaryShotURLs.union(batch?.files.map(\.url) ?? [])
    return PendingShots(files: files, draft: batch?.draftID,
      batch: batch.flatMap { $0.hasWork ? ObjectIdentifier($0) : nil }, delivering: batch?.delivering == true)
  }

  private func cancelTermination() {
    model.updater.disarmPendingInstall()
    model.terminationPending = false
  }
  private func confirmDiscardingShots() -> Bool {
    let batch = model.shotBatch
    if batch?.hasWork == true || batch?.delivering == true || model.deck.hasTemporaryShots {
      let alert = NSAlert()
      if batch?.delivering == true {
        alert.messageText = "正在交付截图，请完成后再退出"
        alert.addButton(withTitle: "返回")
        _ = presentQuitAlert(alert)
        batch?.showReview()
        return false
      }
      alert.messageText = "退出会清除临时截图"
      alert.informativeText = "暂存架和最近关闭的架子中可能有未保存的截图。请先保存需要的图片。已导出的文件不会受影响。"
      if batch?.phase == .selecting {
        alert.informativeText = "本张截图还在框选或标注中。退出会放弃本张和本次运行的临时截图，已导出的文件不受影响。"
      } else if batch?.phase == .editing {
        alert.informativeText = "正在编辑的截图尚未收下。退出会放弃本张编辑和本次运行的临时截图，已导出的文件不受影响。"
      }
      alert.addButton(withTitle: "返回查看")
      alert.addButton(withTitle: "仍然退出").hasDestructiveAction = true
      if presentQuitAlert(alert) != .alertSecondButtonReturn {
        if batch?.phase == .selecting || batch?.phase == .storing { return false }
        if batch?.phase == .editing { model.revealEditor() }
        else if batch?.hasWork == true { model.openShotBatch() }
        else { model.select(.shelf); show() }
        return false
      }
    }
    return true
  }
  func canQuit() -> Bool {
    guard model.needsSaveWarning else { return true }
    let alert = NSAlert()
    alert.messageText = "有内容未能保存"
    alert.informativeText = "仍然退出会丢失未保存的更改。之前的存档可能仍包含你移除的资料。"
    alert.addButton(withTitle: "返回重试")
    alert.addButton(withTitle: "仍然退出")
    return presentQuitAlert(alert) == .alertSecondButtonReturn
  }
  func applicationWillTerminate(_ notification: Notification) {
    clipPicker.dismiss()
    toolNotice.close()
    model.shotResult.close()
    model.clipExchange.stop()
    ShelfIntentBridge.host = nil
    startupCheck?.cancel()
    model.restoreAfterShot = nil
    model.whenReady = nil
    model.barStrip.close()
    EditorPreview.shared.close()
    dragMonitor.stop()
    floats.retain([])
    #if !QIQIAO_STORE
      #if !PREVIEW_FIXTURES
        LogiButtonCoordinator.shared.shutdown()
      #endif
    #endif
    model.stop()
    ShelfScratch.cleanSession()
    ShelfPromiseDirectory.cleanSession()
    model.updater.executeArmedInstallIfNeeded()
  }
  private func openBarSection(_ destination: BarSection?) {
    guard !model.busy, model.editing == nil, NSApp.modalWindow == nil else { return }
    if revealActiveSheetIfPresent() { return }
    let c = model.catalog
    if model.tab != .bar || !model.browsingCatalog { model.select(.bar) }
    show()
    c.navigateBar(to: destination) { [weak self] in
      self?.model.say(destination == nil ? "没有其他非空公开分组" : "此分组暂无应用")
    }
  }

  private func showBarArrangement() {
    guard !model.busy, model.editing == nil, NSApp.modalWindow == nil else { return }
    if revealActiveSheetIfPresent() { return }
    model.configure(.bar)
    show()
  }

  private func toggleBarPresentation() {
    if model.presentsBarStrip { toggleBarStrip(collapsedOnly: true) }
    else if model.divider.mode != .off { model.divider.toggle() }
    else { toggleBarStrip() }
  }

  private func toggleBarStrip(collapsedOnly: Bool = false) {
    let strip = model.barStrip
    if strip.visible { strip.close(); return }
    guard !model.busy, model.editing == nil, NSApp.modalWindow == nil,
      sheetDecision(for: .floatingTool) == .proceed else { return }
    guard strip.allowed else { showBarArrangement(); return }
    strip.present(reduced: model.reduced, collapsedOnly: collapsedOnly,
      anchor: collapsedOnly ? status?.button?.window?.frame : nil)
  }

  private func searchStrip() {
    guard !model.busy, model.editing == nil, NSApp.modalWindow == nil,
      sheetDecision(for: .floatingTool) == .proceed else { return }
    guard model.barStrip.allowed else { findBar(); return }
    if model.barStrip.collapsedOnly { model.barStrip.close() }
    model.barStrip.beginSearch(reduced: model.reduced)
  }

  private func findBar() {
    guard !model.busy, model.editing == nil, NSApp.modalWindow == nil else { return }
    if revealActiveSheetIfPresent() { return }
    model.select(.bar)
    show()
    model.catalog.barSearchFocus = UUID()
  }
  private enum MenuCommand: String {
    case duration = "自定义时长…"
    case stop = "停止保持唤醒"
    case update = "软件更新…"
    case quit = "退出七巧"
    case open = "七巧设置…"
  }

  @discardableResult private func addCommand(_ command: MenuCommand, to menu: NSMenu,
    icon: String? = nil, shortcut: QuickAction? = nil) -> NSMenuItem {
    let item = menu.addItem(withTitle: command.rawValue, action: #selector(performMenu(_:)), keyEquivalent: "")
    item.identifier = NSUserInterfaceItemIdentifier(command.rawValue)
    item.target = self
    if let icon { item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
    if let shortcut, let chord = model.shortcut.bindings[shortcut] {
      item.keyEquivalent = chord.letter.lowercased()
      var mask: NSEvent.ModifierFlags = []
      if chord.modifier.contains("⌘") { mask.insert(.command) }
      if chord.modifier.contains("⌥") { mask.insert(.option) }
      if chord.modifier.contains("⇧") { mask.insert(.shift) }
      if chord.modifier.contains("⌃") { mask.insert(.control) }
      item.keyEquivalentModifierMask = mask
    }
    return item
  }

  func statusMenu() -> NSMenu {
    let menu = NSMenu()
    let session = model.power.sessionID
    let stop: (() -> Void)?
    if model.power.active {
      let item = addCommand(.stop, to: menu, icon: "stop.circle", shortcut: .toggleAwake)
      item.representedObject = session
      item.title += "（" + model.power.sessionSummary + "）"
      stop = { [weak self, item] in self?.performMenu(item) }
    } else {
      menu.addItem(.sectionHeader(title: "保持电脑唤醒"))
      stop = nil
    }
    let quickTimes = NSMenuItem()
    quickTimes.view = WakeMenuTimes(current: model.power.selectedMinutes, end: model.power.end, stop: stop) { [weak self] minutes in
      self?.startMenuTimer(minutes, session: session)
    }
    menu.addItem(quickTimes)
    let screen = NSMenuItem()
    let power = model.power
    screen.view = WakeDisplayChoice(lit: power.active ? power.display : power.keepDisplay,
                                    running: power.active) { [weak self] lit in
      guard let self else { return false }
      guard power.sessionID == session else {
        self.toolNotice.notice("计时已更改，请重新选择", shareable: true)
        return false
      }
      guard power.setDisplay(lit) else {
        self.toolNotice.notice("未能切换屏幕状态，已保留原设置", shareable: true)
        return false
      }
      return true
    }
    menu.addItem(screen)
    addCommand(.duration, to: menu, icon: "clock", shortcut: .awake)
    if let batch = model.shotBatch {
      menu.addItem(.separator())
      let item = menu.addItem(withTitle: "连续截图（已收 \(batch.count) 张）",
        action: #selector(showShotBatch), keyEquivalent: "")
      item.target = self
    }
    if model.pins.count > 0 || model.pins.restoreOnLaunch || model.pins.canReopen
      || model.pins.cleanupPending || model.pins.restorePending {
      menu.addItem(.separator())
      if model.pins.restorePending {
        let retry = menu.addItem(withTitle: "重试贴图恢复与保存",
          action: #selector(retryPinRestoration), keyEquivalent: "")
        retry.target = self
      }
      if model.pins.cleanupPending {
        let retry = menu.addItem(withTitle: "重试清理贴图恢复数据",
          action: #selector(retryPinCleanup), keyEquivalent: "")
        retry.target = self
      }
      if model.pins.canReopen {
        let recover = menu.addItem(withTitle: "恢复刚关闭的贴图",
          action: #selector(reopenLastPin), keyEquivalent: "")
        recover.target = self
      }
      if model.pins.clickThroughCount > 0 {
        let recover = menu.addItem(
          withTitle: "找回穿透贴图（\(model.pins.clickThroughCount) 张）",
          action: #selector(recoverClickThroughPins), keyEquivalent: "")
        recover.target = self
      }
      if model.pins.count > 0 {
        let toggle = menu.addItem(
          withTitle: model.pins.hiddenAll ? "恢复全部贴图（\(model.pins.count) 张）" : "隐藏全部贴图（\(model.pins.count) 张）",
          action: #selector(toggleAllPins), keyEquivalent: "")
        toggle.target = self
      }
      if model.pins.count > 0 || model.pins.canReopen || model.pins.restorePending {
        let closeAll = menu.addItem(withTitle: "删除全部贴图…", action: #selector(closeAllPins), keyEquivalent: "")
        closeAll.target = self
      }
      let persist = menu.addItem(
        withTitle: "重启后恢复贴图", action: #selector(togglePinPersistence), keyEquivalent: "")
      persist.target = self
      persist.state = model.pins.restoreOnLaunch ? .on : .off
    }
    menu.addItem(.separator())
    if model.updater.hasAvailableUpdate, let candidate = model.updater.actionableCandidate {
      let item = addCommand(.update, to: menu, icon: "arrow.down.circle")
      item.title = "有新版本 \(candidate.displayVersion)…"
    }
    addCommand(.open, to: menu, icon: "gearshape").keyEquivalent = ","
    addCommand(.quit, to: menu, icon: "power")
    return menu
  }

  enum StatusAction { case menu, setup, expand, nextGroup, wake, divider, panel, area, windows, mouse, paste, shelf }
  static func statusAction(type: NSEvent.EventType?, flags: NSEvent.ModifierFlags,
                           divider: Bool, clickForPower: Bool, clickForBar: Bool) -> StatusAction {
    statusAction(type: type, flags: flags, divider: divider,
      click: clickForPower ? .wake : clickForBar ? .divider : .panel)
  }

  static func statusAction(type: NSEvent.EventType?, flags: NSEvent.ModifierFlags,
                           divider: Bool, click: StatusClick) -> StatusAction {
    guard type == .leftMouseUp else { return type == .rightMouseUp ? .menu : .panel }
    if flags.contains(.control) { return .menu }
    if divider && flags.contains(.option) { return .expand }
    if flags.contains(.shift) { return .nextGroup }
    if click != .wake && click != .divider &&
        !flags.intersection([.command, .option, .help, .function, .numericPad]).isEmpty { return .panel }
    switch click {
    case .panel: return .panel
    case .menu: return .menu
    case .wake: return .wake
    case .divider: return divider ? .divider : flags.intersection([.command, .option]).isEmpty ? .setup : .panel
    case .area: return .area
    case .windows: return .windows
    case .mouse: return .mouse
    case .paste: return .paste
    case .shelf: return .shelf
    }
  }

  @objc private func recoverClickThroughPins() {
    model.pins.restoreClickThroughAll()
    model.say("已恢复全部穿透贴图")
  }
  @objc private func toggleAllPins() {
    model.pins.toggleHideAll()
  }
  @objc private func closeAllPins() {
    let alert = NSAlert()
    alert.messageText = "彻底删除全部贴图？"
    alert.informativeText = "包括隐藏、最近关闭和未能恢复的贴图缓存。删除后无法恢复，已另存的图片文件不受影响。"
    alert.addButton(withTitle: "取消")
    alert.addButton(withTitle: "彻底删除").hasDestructiveAction = true
    if alert.runModal() == .alertSecondButtonReturn { model.pins.closeAll() }
  }
  @objc private func showShotBatch() { model.openShotBatch() }
  @objc private func retryPinRestoration() {
    Task { await model.pins.restoreSavedPins() }
  }
  private func warnPinCleanup() {
    toolNotice.notice("已停止恢复待删除的贴图。本机文件未清理，请检查目录权限后重试。")
  }
  @objc private func retryPinCleanup() {
    if model.pins.retryCleanup() { toolNotice.notice("已清理贴图恢复数据") }
    else { warnPinCleanup() }
  }
  @objc private func reopenLastPin() {
    if !model.pins.reopenLast() { toolNotice.notice("未能恢复贴图，请稍后重试") }
    else if model.pins.hiddenAll { toolNotice.notice(model.pins.pinMessage) }
  }
  @objc private func togglePinPersistence() {
    model.pins.restoreOnLaunch.toggle()
    if model.pins.cleanupPending { warnPinCleanup(); return }
    model.say(model.pins.restoreOnLaunch ? "已开启重启恢复贴图" : "已关闭重启恢复，并清理恢复数据")
  }
  @objc func toggle() {
    barDisplayRecovery?.cancel()
    switcher.cancel()
    let event = NSApp.currentEvent
    // MenuBarAgent can deliver an accessibility press without a mouse-up event.
    // Only resolve non-destructive menu and visibility actions in that case.
    let action: StatusAction
    if model.divider.compact, event?.type != .leftMouseUp, event?.type != .rightMouseUp,
      model.statusClick == .menu || model.statusClick == .divider {
      action = model.statusClick == .menu ? .menu : (model.presentsBarStrip || model.divider.mode != .off ? .divider : .setup)
    } else {
      action = Self.statusAction(type: event?.type, flags: event?.modifierFlags ?? [],
        divider: model.divider.mode != .off, click: model.statusClick)
      if action == .setup && model.presentsBarStrip { toggleBarPresentation(); return }
    }
    switch action {
    case .setup: showBarArrangement()
    case .menu:
      guard let button = status?.button, let window = button.window else { return }
      let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
      let barBottom = window.screen.map { $0.frame.maxY - max($0.safeAreaInsets.top, NSStatusBar.system.thickness) }
      // AppKit draws the rounded menu edge about 5 pt above its popup point.
      let anchor = NSPoint(x: frame.minX, y: min(frame.minY, barBottom ?? frame.minY) - 13)
      let menu = statusMenu()
      menuShot.trackStatusMenu(menu) {
        menu.popUp(positioning: nil, at: anchor, in: nil)
      }
    case .expand: model.divider.optionClick(flags: event?.modifierFlags ?? [])
    case .nextGroup: openBarSection(nil)
    case .wake: togglePower()
    case .divider: toggleBarPresentation()
    case .area: model.capture(.area)
    case .windows: model.capture(.windows)
    case .mouse: showControls(.mouse)
    case .paste: model.shortcut.invoke?(.pasteList)
    case .shelf: floats.present(model.deck.selected, host: self)
    case .panel: togglePanel()
    }
  }
  private func startMenuTimer(_ minutes: Int, session: UUID) {
    guard model.power.sessionID == session, Power.presetMinutes.contains(minutes) else {
      toolNotice.notice("计时已更改，请重新选择", shareable: true)
      return
    }
    if !model.power.start(minutes: minutes, display: model.power.keepDisplay) {
      toolNotice.notice("请检查电量保护或系统唤醒限制", shareable: true)
    }
  }

  @objc func performMenu(_ item: NSMenuItem) {
    guard let command = item.identifier.flatMap({ MenuCommand(rawValue: $0.rawValue) }) else { return }
    switch command {
    case .duration: showControls(.awake)
    case .stop:
      // A menu can outlive the session it was opened for.
      guard item.representedObject as? UUID == model.power.sessionID else {
        toolNotice.notice("计时已更改，请重新选择", shareable: true)
        return
      }
      if model.power.active { model.power.stop() }
    case .quit: NSApp.terminate(nil)
    case .update:
      showUpdateSettings()
    case .open:
      // Menu tracking can restore the previous app after our action returns.
      // Wait for the normal event loop before promoting the workspace to the Dock.
      RunLoop.main.perform(inModes: [.default]) { [weak self] in
        MainActor.assumeIsolated { self?.openStatusSettings() }
      }
    }
  }

  func openStatusSettings() {
    guard !isTerminating, !model.busy, model.editing == nil, NSApp.modalWindow == nil else { return }
    if revealActiveSheetIfPresent() { return }
    let previous = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let started = ProcessInfo.processInfo.systemUptime
    showBarArrangement()
    guard panel.isVisible, NSApp.delegate === self else { return }
    if !NSApp.isActive { panel.orderFrontRegardless() }
    // Dock registration is asynchronous. Retry once only if the user has not
    // interacted since choosing Settings and the original app is still frontmost.
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(400)) { [weak self] in
      guard let self, !self.isTerminating, self.panel.isVisible,
        !self.panel.isMiniaturized, self.panel.isOnActiveSpace, self.panel.attachedSheet == nil,
        NSApp.modalWindow == nil, !self.model.busy, self.model.editing == nil,
        self.model.configuring, self.model.tab == .bar,
        let previous, previous != getpid(), NSWorkspace.shared.frontmostApplication?.processIdentifier == previous
      else { return }
      let elapsed = ProcessInfo.processInfo.systemUptime - started
      guard elapsed < 1, [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        .allSatisfy({ CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) > elapsed })
      else { return }
      // A second cooperative activate() can be ignored for the same reason as
      // the first. Reopen the existing instance through Launch Services instead.
      let config = NSWorkspace.OpenConfiguration()
      config.activates = true
      config.createsNewApplicationInstance = false
      config.promptsUserIfNeeded = false
      NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in }
    }
  }
}
@main enum QiqiaoApp {
  // Never relaunch the SwiftPM test runner or a host embedding the library.
  static var workerExecutable: URL? {
    guard Bundle.main.bundleURL.pathExtension == "app",
      let executable = Bundle.main.executableURL, executable.lastPathComponent == "Qiqiao"
    else { return nil }
    return executable
  }

  @MainActor static func main() {
    #if VAULT_PROBE
      Task { await VaultProbe.run() }
      dispatchMain()
    #else
      let args = Array(CommandLine.arguments.dropFirst())
      if args.first == "--sheet-reader" { Clip.sheetWorker(args) }
      if args.first == "--history-image-reader" { ClipImageReader.serve(args) }
      if args.first == "--capture-heic" { CaptureHEIC.serve(args) }
      if args.contains("--mcp-stdio") {
        guard args == ["--mcp-stdio"] else { exit(64) }
        do {
          try ClipMCPServer.relay(directory: FileManager.default.temporaryDirectory)
          exit(0)
        } catch { exit(69) }
      }
      #if PREVIEW_FIXTURES
        if args == ["--shelf-trash-study"] {
          do { try ShelfTrashStudy.run(); exit(0) } catch {
            FileHandle.standardError.write(Data("shelf-trash probe failed\n".utf8))
            exit(71)
          }
        }
        if args == ["--mcp-study"] {
          do { try ClipMCP.study(); exit(0) } catch {
            FileHandle.standardError.write(Data("clip-mcp probe failed\n".utf8))
            exit(70)
          }
        }
      #endif
      let app = NSApplication.shared
      let host = Host()
      app.delegate = host
      app.setActivationPolicy(.accessory)
      withExtendedLifetime(host) { app.run() }
    #endif
  }
}

// A transparent destination over the status item forwards normal clicks to the button.
@MainActor final class StatusDrop: NSView {
  weak var host: Host?
  override func hitTest(_ point: NSPoint) -> NSView? {
    if NSApp.currentEvent?.type == .leftMouseDown || NSApp.currentEvent?.type == .rightMouseDown {
      return nil
    }
    return super.hitTest(point)
  }
  private var target: ShelfTarget?
  private var sequence = -1
  private var version = -1
  private var boardName: NSPasteboard.Name?
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    target = nil
    guard let host, host.model.acceptsShelfFiles, sender.draggingSourceOperationMask.contains(.copy),
      ShelfContentBoard.canRead(sender.draggingPasteboard)
    else { return [] }
    sequence = sender.draggingSequenceNumber
    boardName = sender.draggingPasteboard.name
    version = sender.draggingPasteboard.changeCount
    target = NSEvent.modifierFlags.contains(.shift) ? .new : .page(host.model.deck.selected)
    return .copy
  }
  override func draggingExited(_ sender: NSDraggingInfo?) { target = nil }
  override func draggingEnded(_ sender: NSDraggingInfo) { target = nil }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    ShelfDrag.Handle.markInternalDrop(sender)
    defer { target = nil }
    guard let host, let target, sender.draggingSourceOperationMask.contains(.copy),
      sender.draggingSequenceNumber == sequence, sender.draggingPasteboard.name == boardName,
      sender.draggingPasteboard.changeCount == version
    else { return false }
    self.target = nil
    if NSEvent.modifierFlags.contains(.option),
      sender.draggingPasteboard.pasteboardItems?.count == 1,
      let raw = sender.draggingPasteboard.string(forType: .fileURL),
      let file = URL(string: raw), file.isFileURL,
      ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "webp"].contains(file.pathExtension.lowercased()),
      sender.draggingPasteboard.changeCount == version {
      return host.openImage(file)
    }
    let accepted = host.model.acceptShelfDrop(sender, to: target, activate: true)
    host.show()
    return accepted
  }
}
