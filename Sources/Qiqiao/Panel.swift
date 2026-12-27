import SwiftUI
import UniformTypeIdentifiers

struct Panel: View {
  @Bindable var model: Model
  // A nonactivating panel can own the field editor even when NSApp.keyWindow
  // is nil. Never select text in a different floating tool or attached sheet.
  weak var workspace: NSWindow?
  private var fieldEditor: NSTextView? { workspace?.firstResponder as? NSTextView }
  @State private var windowSettingsOrigin = false
  @State private var browsingFeatures = false
  @State private var browsingAll = false
  @State private var shelfSelection = Set<URL>()
  @State private var searchShelf: ShelfMenuRequest?
  @State private var featureSelection: String?
  @State private var visit: FeatureVisit?
  @State private var restoringFeature: String?
  @State private var retryImages: ShelfMenuRequest?
  @State private var feedbackOpen = false
  @State private var pickingForDraft: UUID?
  @State private var bindingsFromModule = false
  @State private var shortcutFocus: ShortcutRowID?
  @Environment(\.accessibilityReduceMotion) var reduce
  #if PREVIEW_FIXTURES
    @State private var editingShortcuts =
      CommandLine.arguments.contains("--snapshot") && CommandLine.arguments.contains("--shortcuts")
        && !CommandLine.arguments.contains("--module-preferences")
  #else
    @State private var editingShortcuts = false
  #endif
  #if PREVIEW_FIXTURES
    @State private var privacyOpen =
      CommandLine.arguments.contains("--snapshot") && CommandLine.arguments.contains("--privacy")
  #else
    @State private var privacyOpen = false
  #endif
  @State private var shelfEditor: UUID?
  private var editingShelf: Bool {
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot"), CommandLine.arguments.contains("--shelf-editor") {
        return true
      }
    #endif
    return shelfEditor == model.deck.selected
  }
  @State private var targeted = false
  #if PREVIEW_FIXTURES
    @State private var filter =
      CommandLine.arguments.contains("--snapshot")
        && CommandLine.arguments.contains("--paste-search") ? "sjtl" : ""
  #else
    @State private var filter = ""
  #endif
  @State private var page: ClipPage?
  @State private var waitingFor: ClipRequest?
  @State private var historySearchFocus: UUID?
  @State private var clockRevision = 0
  @State private var criteria = ClipFilter()
  @State private var removal = ClipRemoval()
  @FocusState private var historyFocused: Bool
  @Environment(\.appearsActive) private var windowActive
  @State private var wheelAuthorized = false
  @FocusState private var functionFocused: Bool
  @State private var cards: Bool = {
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") {
        return !CommandLine.arguments.contains("--clip-list")
      }
    #endif
    return ClipNavigation.cards()
  }()
  @State private var quickNumbers: Bool = {
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") {
        return CommandLine.arguments.contains("--clip-quick")
      }
    #endif
    return ClipPanelKey.quickEnabled()
  }()
  @State private var initialBatch = ClipBatch()
  @State private var selecting = false
  @State private var selectedClip: UUID?
  @State private var selectedRow = 0
  @State private var confirmClear = false
  @State private var usage: ClipUsage?
  var quiet: Bool { reduce || model.reduced }
  private func selectModule(_ tab: Module) {
    if selecting { selecting = false } else { filter = "" }
    model.configure(tab)
    #if PREVIEW_FIXTURES
      // Rendering navigation samples must not change the next launch.
    #else
      model.launch.lastModule = tab
    #endif
  }

  private func openBindings(_ row: ShortcutRowID? = nil) {
    model.query = ""
    model.pasteTarget = nil
    model.editingStartup = false
    model.editingUpdate = false
    privacyOpen = false
    bindingsFromModule = !model.settings
    shortcutFocus = row
    editingShortcuts = true
    model.settings = true
  }

  private func leaveBindings() {
    editingShortcuts = false
    if bindingsFromModule { model.settings = false }
    bindingsFromModule = false
    shortcutFocus = nil
    // Back and Esc should return to the question that opened this editor.
    // The user may have just reassigned the key, so resolve its result again.
    if let visit, visit.item.route == .shortcuts, !visit.query.isEmpty {
      restoreSearch(visit)
    }
  }

  // Nested editors own their close action, including cancel and pending changes.
  private var editorTitle: String? {
    guard !model.configuring, !model.settings, model.query.isEmpty else { return nil }
    if model.reading.active { return "识别结果" }
    if model.tab == .shelf && model.imageJob.active { return "图片工具" }
    switch model.tab {
    case .windows:
      if model.cycleProfile.editing { return "窗口切换设置" }
      if model.cycleRules.editing { return "窗口切换例外" }
      if model.catalog.tabs.target != nil { return "窗口标签页" }
      if model.catalog.preview.target != nil { return "窗口预览" }
    case .shelf:
      if let page = model.shelfPreferences {
        switch page {
        case .actions: return "暂存架快捷操作"
        case .watch: return "自动接收文件"
        case .exclusions: return "忽略应用"
        case .autoHide: return "暂存架收起方式"
        case .triggers: return "暂存架唤出方式"
        }
      }
      if editingShelf { return "编辑暂存架" }
    case .paste:
      if model.editingClipPrivacy { return "剪贴板忽略应用" }
      if model.clipEditor != nil { return "编辑剪贴板" }
      if model.clipPreview != nil { return "剪贴板预览" }
      if model.clipMigration.active { return "迁移剪贴板历史" }
      if model.clipMCP.active { return "本地客户端" }
    default: break
    }
    return nil
  }

  private var workspaceTitle: String {
    if !model.query.isEmpty { return "查找功能" }
    if !model.settings {
      if model.tab == .capture && model.editingFeedback { return "截图完成反馈" }
      if let editorTitle { return editorTitle }
      return model.configuring || model.tab == .mouse ? model.tab.rawValue : model.tab.management
    }
    if privacyOpen { return "隐私与数据" }
    if editingShortcuts { return "全局快捷键" }
    return "七巧设置"
  }

  private func toggleSettings() {
    model.query = ""
    model.pasteTarget = nil
    editingShortcuts = false
    privacyOpen = false
    model.editingStartup = false
    model.editingUpdate = !model.settings && model.updater.hasAvailableUpdate
    model.settings.toggle()
  }

  private var workspaceHistory: Bool {
    !model.configuring && model.tab == .paste && !model.settings && model.query.isEmpty && !model.reading.active
      && !model.historyStorage.restoring && !model.clipMCP.active && !model.clipMigration.active
      && !model.editingClipPrivacy && model.clipEditor == nil
      && model.clipPreview == nil && !selecting
  }

  private var showsShelfControls: Bool {
    !model.configuring && model.tab == .shelf && !model.settings && model.query.isEmpty && !model.reading.active
      && !model.imageJob.active && !editingShelf && model.shelfPreferences == nil
  }

  private var shelfToolbar: some View {
    HStack(spacing: 12) {
      Text("当前架").font(.callout)
      ShelfPageMenu(model: model, editing: $shelfEditor)
        .disabled(model.shelfStorage.restoring || model.busy)
      Spacer()
      action("粘贴", "doc.on.clipboard") { model.pasteFiles() }
        .panelHint("从剪贴板加入文件、文字、图片或链接 ⌘V")
        .disabled(!model.acceptsShelfFiles || model.promiseProgress != nil || model.shelfArchiveBlocked)
      action("添加文件…", "plus", primary: true) { model.pick() }
        .panelHint("选择文件或文件夹加入当前暂存架")
        .disabled(!model.acceptsShelfFiles || model.promiseProgress != nil || model.shelfArchiveBlocked)
    }
  }

  private var shelfWarning: String? {
    guard showsShelfControls else { return nil }
    if model.shelfArchiveBlocked {
      guard !model.shelf.urls.isEmpty, model.note.isEmpty || model.note == ShelfIntakeError.archive.rawValue
        || model.note == model.shelfStorage.error else { return nil }
      return "存档不可用，暂时无法添加"
    }
    guard let issue = model.shelfIntakeIssue,
      model.note.isEmpty || model.note == issue else { return nil }
    return issue
  }

  private func shelfWarningRow(_ message: String) -> some View {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.honey)
        .accessibilityHidden(true)
      Text(message).font(.callout).lineLimit(2).help(message)
      Spacer()
      if model.shelfArchiveBlocked {
        Button("检查存档") { toggleSettings() }.buttonStyle(ClayButton()).fixedSize()
      } else {
        Button { model.dismissShelfIssue() } label: {
          Image(systemName: "xmark.circle").frame(width: 24, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("关闭接收提示").panelHint("关闭接收提示")
      }
    }
  }

  @ViewBuilder private var workspaceStatus: some View {
    if let received = model.promiseProgress {
      HStack(spacing: 14) {
        Text(model.promiseDestination).lineLimit(1).truncationMode(.middle)
          .help(model.promiseDestination)
        Spacer(minLength: 8)
        ShelfPromiseStatus(model: model, received: received).fixedSize()
      }
    } else if let message = shelfWarning {
      shelfWarningRow(message)
    } else if workspaceHistory && !model.history.entries.isEmpty {
      // Normal history has its own footer. The queue replaces it, so reserve
      // a single status line there even while the transient message is empty.
      if !model.queue.ids.isEmpty || !model.queue.completed.isEmpty {
        Text(model.note).lineLimit(1).help(model.note).frame(height: 18)
      }
    } else if !model.note.isEmpty && !(model.reading.active && !model.settings && model.query.isEmpty) {
      Text(model.note).lineLimit(2).help(model.note)
    }
  }

  private var showsModuleHeading: Bool {
    model.configuring && model.query.isEmpty && !model.editingFeedback
  }

  private func openManagement() {
    model.pasteTarget = nil
    windowSettingsOrigin = model.tab == .windows
    model.select(model.tab)
  }

  private var layout: some View {
    let inPrivacy = model.settings && privacyOpen && model.query.isEmpty
    return VStack(spacing: 14) {
      HStack(spacing: 6) {
        Text(workspaceTitle)
          .font(StudioTitle.font(workspaceTitle, size: 22)).tracking(0.3).lineLimit(1).layoutPriority(1)
          .padding(.leading, 4)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        if !model.query.isEmpty {
          Text(featureSelection == nil ? "↑↓ 选择　↩ 选中首项　Esc 返回" : "↑↓ 选择　↩ 打开　Esc 返回")
            .font(WorkspaceType.detail).foregroundStyle(Color.studioDetail)
        }
        if canReturnToResults {
          // Submitting from the search field can leave the panel itself as
          // first responder, bypassing SwiftUI's onExitCommand.
          Button("返回搜索", action: returnToResults).buttonStyle(ClayButton())
            .keyboardShortcut(.cancelAction)
            .panelHint("返回上次功能搜索，保留所选结果")
        } else if inPrivacy {
          Button { privacyOpen = false } label: {
            Label("返回", systemImage: "chevron.left")
          }.buttonStyle(ClayButton()).panelHint("返回七巧设置").accessibilityLabel("返回七巧设置")
        } else if model.query.isEmpty && !model.settings && model.tab == .capture && model.editingFeedback {
          Button { model.editingFeedback = false } label: {
            Label("返回", systemImage: "chevron.left")
          }.buttonStyle(ClayButton()).panelHint("返回截图").accessibilityLabel("返回截图")
        } else if !model.configuring && !model.settings && model.query.isEmpty && model.tab != .mouse && editorTitle == nil {
          Button { selectModule(model.tab) } label: {
            Label("返回", systemImage: "chevron.left")
          }.buttonStyle(ClayButton()).panelHint("返回模块设置").accessibilityLabel("返回模块设置")
        }
        if workspaceHistory {
          RecordingControl(model: model)
        }
        if showsModuleHeading {
          if let link = model.tab.managementLink {
            Button(action: openManagement) {
              Label(link.title, systemImage: link.symbol)
            }.buttonStyle(ClayButton())
              .panelHint(model.tab == .bar ? "浏览全部图标与分组" : model.tab.management)
              .accessibilityHint(model.tab.management)
              #if PREVIEW_FIXTURES
                .background(ManagementTarget().allowsHitTesting(false))
              #endif
            Divider().frame(height: 16).padding(.horizontal, 3)
          }
          Button { browsingFeatures = true } label: {
            Label("功能列表", systemImage: "questionmark.circle")
          }.buttonStyle(ClayButton())
            .popover(isPresented: $browsingFeatures, arrowEdge: .bottom) {
              VStack(alignment: .leading, spacing: 10) {
                Text(model.tab.rawValue + "功能").font(.headline).padding(.leading, 6)
                FeatureList(model: model, items: Feature.directory.filter {
                  $0.module == model.tab && !$0.id.hasPrefix("module.")
                }, highlighted: nil) { item in
                  browsingFeatures = false
                  Task { @MainActor in openFeature(item) }
                }
              }.padding(14).frame(width: 406, height: 342)
            }
          Button { openBindings(.module(model.tab)) } label: {
            Label("快捷键", systemImage: "keyboard")
          }.buttonStyle(ClayButton()).panelHint("查看" + model.tab.rawValue + "快捷键")
          #if PREVIEW_FIXTURES
            .background(ManagementTarget(kind: .shortcuts).allowsHitTesting(false))
          #endif
        }
      }.padding(.trailing, 4).frame(height: WorkspaceWindow.headerHeight)
      .overlay(alignment: .bottom) {
        if showsModuleHeading || model.settings || !model.query.isEmpty {
          Divider().padding(.horizontal, -16).offset(y: 9)
        }
      }
      if let visit, model.query.isEmpty, editorTitle == nil, !model.settings,
        visit.item.module == model.tab, !model.imageJob.active, !model.reading.active,
        !model.wheel.showingEditor, !model.editingFeedback {
        HStack {
          Text(retryImages == nil ? visit.item.guidance(model) :
            (visit.item.route == .collage && (retryImages?.files.count ?? 0) < 2 ? "拼图至少需要两张图片。" : "未能确认所选文件都是图片。")).font(.callout).foregroundStyle(Color.studioDetail)
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 4)
          if let request = retryImages, model.tab == .shelf {
            let route = visit.item.route
            if request.canTryImages(in: model.shelf), route != .collage || request.files.count >= 2,
              request.files == model.shelf.chosen(shelfSelection) {
              Button("按图片处理") {
                request.export(in: model, pending: false, output: route.composition)
                if model.imageJob.active { retryImages = nil }
              }.buttonStyle(ClayButton())
            }
            Button("重选图片…") {
              model.chooseImages(for: route)
              if model.imageJob.active { retryImages = nil }
            }.buttonStyle(ClayButton())
          }
          if visit.item.module == .windows && model.catalog.access == .needsPermission {
            AccessibilitySettingsButton().buttonStyle(ClayButton())
          }
          Button { visitDismissed() } label: { Image(systemName: "xmark") }
            .buttonStyle(.plain).accessibilityLabel("关闭操作提示")
        }
      }
      if showsShelfControls { shelfToolbar }
      content.buttonStyle(ClayButton()).toggleStyle(ClaySwitch()).frame(
        maxWidth: .infinity, maxHeight: .infinity
      )
      // Keep the browser's selection, scroll position and Quick Look state while a drag hovers.
      .opacity(targeted ? 0 : 1)
      .overlay {
        if targeted {
          VStack(spacing: 12) {
            ClayFolder(opened: true)
            Text("松开放入「" + model.deck.current.name + "」")
              .font(.headline).lineLimit(1).truncationMode(.middle)
              .padding(.horizontal, 16)
          }.allowsHitTesting(false)
        }
      }
      .padding(.vertical, 6)
      .overlay(
        RoundedRectangle(cornerRadius: 23).stroke(targeted ? Color.honey : .clear, lineWidth: 3))
      workspaceStatus
    }.padding(.horizontal, 16)
      .padding(.top, WorkspaceWindow.headerTop).padding(.bottom, 16)
      .background(Color.studioCanvas)
      .padding(.leading, WorkspaceWindow.sidebar)
      .overlay(alignment: .leading) {
        WorkspaceNavigation(model: model, select: { tab in
          visit = nil
          selectModule(tab)
        }, settings: { visit = nil; toggleSettings() }) {
          functionSearch.disabled(editorTitle != nil || (model.settings && editingShortcuts)
            || model.reading.active || model.imageJob.active || model.wheel.trial.remaining > 0)
        }
      }
  }

  var body: some View {
    panelContent.panelHintLayer()
      .sheet(isPresented: $feedbackOpen, onDismiss: chooseFeedbackImages) {
        IssueFeedbackSheet(composer: model.issueComposer, chooseImages: {
          guard model.issueComposer.canAddImages else { return }
          pickingForDraft = model.issueComposer.draft.id
          feedbackOpen = false
        }) { number in
          let board = model.copyDestination
          guard let version = Clip.writePlain(number, to: board) else { return false }
          model.markCopy(version: version)
          return true
        }
      }
  }

  private func chooseFeedbackImages() {
    // SwiftUI can call onDismiss while the old sheet is still attached.
    // AppKit queues sibling sheets on their owner until the previous one ends.
    guard let id = pickingForDraft else { return }
    pickingForDraft = nil
    let composer = model.issueComposer
    guard composer.draft.id == id, composer.canAddImages, let workspace, workspace.isVisible else { return }
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP]
    panel.allowsMultipleSelection = true
    panel.prompt = "添加截图"
    panel.beginSheetModal(for: workspace) { [weak panel, weak workspace] response in
      guard composer.draft.id == id, composer.canAddImages, workspace?.isVisible == true else { return }
      feedbackOpen = true
      guard response == .OK, let urls = panel?.urls, !urls.isEmpty else { return }
      Task { await composer.attach(to: id, count: urls.count) { urls.map(FeedbackImage.read) } }
    }
  }

  private func openFeedback() {
    model.query = ""
    if !model.issueComposer.sending {
      model.issueComposer.receipt = nil
    }
    feedbackOpen = true
  }

  @ViewBuilder private var panelContent: some View {
    layout.environment(\.featureVisit, visit).alert(item: $usage) { report in
      Alert(
        title: Text("本地记录与占用"), message: Text(report.description),
        dismissButton: .default(Text("知道了")))
    }
      .foregroundStyle(Color.studioInk)
      .tint(Color.studioAccent)
      .transformEnvironment(\.appearsActive) { [preserve = model.preserveWorkspaceAppearance] active in
        if preserve { active = true }
      }
      .overlay {
        if !editingShelf && ShelfPasteView.enabled(model) {
          ShelfPasteView(model: model, targeted: $targeted)
            .accessibilityHidden(true)
            .onDisappear { targeted = false }
        }
      }
      .disabled(model.wheel.showingEditor || model.divider.editingPrivate || model.catalog.collectionPlan != nil)
      .accessibilityHidden(model.wheel.showingEditor || model.divider.editingPrivate || model.catalog.collectionPlan != nil)
      .overlay {
        if let plan = model.catalog.collectionPlan {
          RoundedRectangle(cornerRadius: 32).fill(Color.clayShade.opacity(0.24))
          BarCollectEditor(plan: plan, onConfirm: { confirmCollection(plan) },
            onCancel: { model.catalog.collectionPlan = nil })
            .shadow(color: .shadowClay.opacity(0.35), radius: 12, y: 5)
        } else if model.divider.editingPrivate {
          RoundedRectangle(cornerRadius: 32).fill(Color.clayShade.opacity(0.24))
          BarPrivateEditor(divider: model.divider) { model.divider.editingPrivate = false }
            .shadow(color: .shadowClay.opacity(0.35), radius: 12, y: 5)
        } else if model.wheel.buttons.editing {
          RoundedRectangle(cornerRadius: 32).fill(Color.clayShade.opacity(0.24))
          MouseButtonEditor(buttons: model.wheel.buttons) { model.wheel.buttons.editing = false }
            .shadow(color: .shadowClay.opacity(0.35), radius: 12, y: 5)
        } else if model.wheel.editingDevices {
          RoundedRectangle(cornerRadius: 32).fill(Color.clayShade.opacity(0.24))
          WheelDeviceEditor(wheel: model.wheel, onClose: model.wheel.closeDevices)
            .shadow(color: .shadowClay.opacity(0.35), radius: 12, y: 5)
        } else if model.wheel.editingPreset {
          RoundedRectangle(cornerRadius: 32).fill(Color.clayShade.opacity(0.24))
          WheelSaveOverlay(wheel: model.wheel)
            .shadow(color: .shadowClay.opacity(0.35), radius: 12, y: 5)
        } else if model.wheel.editingRules {
          @Bindable var wheel = model.wheel
          RoundedRectangle(cornerRadius: 32).fill(Color.clayShade.opacity(0.24))
          WheelRuleEditor(rules: $wheel.rules, names: $wheel.ruleNames, global: wheel.profile) { wheel.editingRules = false }
            .shadow(color: .shadowClay.opacity(0.35), radius: 12, y: 5)
        }
      }
      .environment(\.studio, true)
      .environment(\.clayQuiet, quiet)
      #if PREVIEW_FIXTURES
        .task { await verifyFeatureNavigation() }
        .onAppear {
          if CommandLine.arguments.contains("--snapshot"), let board = model.history.boards.first {
            if CommandLine.arguments.contains("--board-editor") {
              model.clipEditor = .board(BoardDraft(board: board))
            }
            if CommandLine.arguments.contains("--board-list") { criteria.boardID = board.id }
          }
        }
      #endif
      .onChange(of: editingShelf) { _, editing in model.editingShelfName = editing }
      .onChange(of: model.editingStartup || model.editingUpdate) { _, active in
        if active {
          privacyOpen = false
          editingShortcuts = false
        }
      }
      .onChange(of: !model.configuring && model.tab == .paste && !model.settings && model.query.isEmpty) { _, visible in
        if !visible && model.clipMCP.active { model.clipMCP.leave() }
        if !visible && model.clipMigration.active { model.clipMigration.reset() }
      }
      .onChange(of: model.settings) { _, _ in
        if !model.settings { editingShortcuts = false; privacyOpen = false; bindingsFromModule = false }
        if model.settings {
          model.pasteTarget = nil
          model.cycleProfile.close()
          model.clipPreview = nil
          model.shelfPreferences = nil
          leaveWheel()
        }
        shelfEditor = nil
        model.catalog.preview.clear()
        model.catalog.tabs.clear()
      }
      .onDisappear { visitDismissed() }
      .onChange(of: model.deck.selected) { _, _ in shelfSelection.removeAll() }
      .onChange(of: model.query) { old, query in
        if old.isEmpty && !query.isEmpty && model.tab == .shelf && !model.configuring
            && !model.settings && !shelfSelection.isEmpty {
          searchShelf = ShelfMenuRequest(model: model, origin: model.deck.selected, selection: shelfSelection)
        }
        if query.isEmpty { searchShelf = nil }
        if !model.query.isEmpty {
          model.clipPreview = nil
          model.shelfPreferences = nil
          leaveWheel()
        }
        shelfEditor = nil
        model.catalog.preview.clear()
        model.catalog.tabs.clear()
      }
      .onChange(of: model.historyGeneration) { _, _ in
        if let version = model.clipPreview, !model.history.entries.contains(where: version.matches) {
          model.clipPreview = nil
        }
      }
      .onExitCommand(perform: exitPanel)
      .onChange(of: model.configuring) { _, configuring in
        if configuring || !(model.cycleProfile.editing || model.cycleRules.editing) { windowSettingsOrigin = false }
      }
      .onChange(of: model.tab) { _, _ in
        windowSettingsOrigin = false
        if model.tab != .mouse { leaveWheel() }
        if model.tab != .shelf { model.shelfPreferences = nil; shelfSelection.removeAll() }
        shelfEditor = nil
        filter = ""
        criteria = ClipFilter()
        removal = ClipRemoval()
        confirmClear = false
      }
  }
  #if PREVIEW_FIXTURES
    private func verifyFeatureNavigation() async {
      let args = CommandLine.arguments
      if args.contains("--snapshot"), args.contains("--fixtures"), args.contains("--edit-return") {
        try? await Task.sleep(for: .milliseconds(100))
        let request = ClipRequest(generation: model.historyGeneration, text: filter,
          criteria: criteria, clockRevision: clockRevision)
        guard let rows = page?.rows(for: request, entries: model.history.entries), rows.count >= 2,
          choose(rows[1]) else { exit(200) }
        let item = rows[1]
        editCopyAfterMenu(item)
        try? await Task.sleep(for: .milliseconds(95))
        guard model.clipEditor != nil, page == nil else { exit(201) }
        model.clipEditor = nil
        try? await Task.sleep(for: .milliseconds(120))
        guard page != nil, selectedRow == 1, selectedClip == item.id else { exit(202) }
        print("workspace edit=second cancelled selection=second")
        return
      }
      guard args.contains("--snapshot"), args.contains("--fixtures"),
        let index = args.firstIndex(of: "--feature-visit"), args.indices.contains(index + 1)
      else { return }
      let id = args[index + 1]
      // Exercise only non-mutating destinations with isolated fixture data.
      guard ["clip.behavior", "shot.save", "awake.launch", "bar.delay", "windows.order",
             "mouse.axis", "shelf.pdf"].contains(id),
        let item = Feature.directory.first(where: { $0.id == id }) else { exit(191) }
      if id == "shelf.pdf" {
        model.select(.shelf)
        let files = ["A.png", "B.txt"].map { URL(fileURLWithPath: "/synthetic/" + $0) }
        model.shelf = Shelf(urls: files)
        shelfSelection = Set(files)
      }
      let query = args.contains("--feature-return") ? "剪贴板" : item.title
      model.query = query
      try? await Task.sleep(for: .milliseconds(60))
      guard matches.contains(where: { $0.id == id }), id != "shelf.pdf" || searchShelf != nil else { exit(192) }
      openFeature(item)
      try? await Task.sleep(for: .milliseconds(70))
      guard canReturnToResults, visit?.item.id == id, model.query.isEmpty else { exit(193) }
      if id == "shelf.pdf" {
        guard retryImages?.files == model.shelf.chosen(shelfSelection), !model.imageJob.active, shelfSelection.count == 2 else { exit(194) }
      }
      if args.contains("--feature-return") {
        returnToResults()
        try? await Task.sleep(for: .milliseconds(60))
        guard model.query == query, featureSelection == id else { exit(195) }
      }
      print("workspace feature=\(id) returned=\(args.contains("--feature-return"))")
    }
  #endif

  private var canReturnToResults: Bool {
    guard let visit, !visit.query.isEmpty, model.query.isEmpty, editorTitle == nil,
      !model.editingFeedback, !model.imageJob.active, !model.reading.active,
      !model.wheel.showingEditor, !selecting, !editingShortcuts else { return false }
    return visit.item.module.map { $0 == model.tab && !model.settings } ?? model.settings
  }

  private func visitDismissed() {
    visit = nil
    retryImages = nil
  }

  private func returnToResults() {
    guard canReturnToResults, let visit, workspace?.attachedSheet == nil,
      fieldEditor?.hasMarkedText() != true else { return }
    restoreSearch(visit)
  }

  private func restoreSearch(_ visit: FeatureVisit) {
    model.query = visit.query
    restoringFeature = matches.first { $0.id == visit.item.id }?.id
    functionFocused = true
    visitDismissed()
  }

  private func closeWindowEditor() {
    guard !model.cycleProfile.busy else { return }
    if model.cycleProfile.editing { model.cycleProfile.close() }
    else { model.cycleRules.editing = false }
    if windowSettingsOrigin { selectModule(.windows) }
    windowSettingsOrigin = false
  }

  private func exitPanel() {
    if model.catalog.collectionPlan != nil {
      model.catalog.collectionPlan = nil
    } else if model.divider.editingPrivate {
      model.divider.editingPrivate = false
    } else if model.wheel.showingEditor || model.wheel.trial.remaining > 0 {
      leaveWheel()
    } else if model.reading.active && !model.settings && model.query.isEmpty {
      model.reading.close()
    } else if model.tab == .shelf && !model.settings && model.query.isEmpty
      && model.imageJob.active
    {
      if !model.imageJob.running { model.imageJob.close() }
    } else if model.shelfPreferences == .exclusions {
      closeExclusions()
    } else if model.shelfPreferences != nil {
      model.shelfPreferences = nil
    } else if shelfEditor != nil {
      shelfEditor = nil
    } else if model.clipPreview != nil {
      model.clipPreview = nil
    } else if selecting {
      selecting = false
    } else if model.clipMCP.active {
      if let request = model.clipMCP.request { model.clipMCP.answer(request.id, allow: false) }
      else { model.clipMCP.leave() }
    } else if model.clipMigration.active {
      if !model.clipMigration.busy { model.clipMigration.reset() }
    } else if model.editingClipPrivacy {
      model.editingClipPrivacy = false
    } else if !model.configuring && model.tab == .paste && !model.settings && model.query.isEmpty
      && !model.historyStorage.restoring && model.clipEditor != nil
    {
      model.clipEditor = nil
    } else if model.cycleProfile.editing && !model.settings {
      if model.cycleProfile.pending != nil { model.cycleProfile.cancel() }
      else { closeWindowEditor() }
    } else if model.cycleRules.editing && !model.settings {
      closeWindowEditor()
    } else if model.catalog.tabs.target != nil {
      model.catalog.tabs.clear()
    } else if model.catalog.preview.target != nil {
      model.catalog.preview.clear()
    } else if !model.query.isEmpty {
      model.query = ""
    } else if model.tab == .capture && !model.settings && model.editingFeedback {
      model.editingFeedback = false
    } else if canReturnToResults {
      returnToResults()
    } else if model.settings && privacyOpen {
      privacyOpen = false
    } else if model.settings && editingShortcuts {
      leaveBindings()
    } else {
      model.hide()
    }
  }

  private var functionSearch: some View {
    HStack(spacing: 4) {
      Button {
        guard workspace?.attachedSheet == nil, fieldEditor?.hasMarkedText() != true else { return }
        if functionFocused, let fieldEditor, fieldEditor.isFieldEditor {
          fieldEditor.selectAll(nil)
        } else {
          functionFocused = true
        }
      } label: {
        Image(systemName: "magnifyingglass").font(.system(size: 12.5, weight: .medium))
          .frame(width: 22, height: 28).contentShape(Rectangle())
      }.buttonStyle(.plain).foregroundStyle(Color.studioDetail)
        .accessibilityLabel("搜索全部功能").keyboardShortcut("k", modifiers: .command)
        .panelHint("搜索功能（⌘K），可输入拼音首字母或快捷键")
      TextField("搜索功能", text: $model.query, prompt: Text(functionFocused && windowActive ? "搜索功能" : ""))
        .textFieldStyle(.plain).focused($functionFocused)
        .clayPrompt("搜索功能", visible: model.query.isEmpty && !(functionFocused && windowActive))
        .onChange(of: model.query) { _, value in
          featureSelection = restoringFeature
          restoringFeature = nil
          if !value.isEmpty { visitDismissed() }
        }
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
          guard !model.query.isEmpty,
            fieldEditor?.hasMarkedText() != true
          else { return .ignored }
          let items = matches
          guard !items.isEmpty else { return .ignored }
          let down = press.key == .downArrow
          let current = items.firstIndex { $0.id == featureSelection } ?? (down ? -1 : items.count)
          featureSelection = items[(current + (down ? 1 : items.count - 1)) % items.count].id
          return .handled
        }
        .onSubmit {
          guard fieldEditor?.hasMarkedText() != true else { return }
          let items = matches
          if let item = items.first(where: { $0.id == featureSelection }) {
            openFeature(item)
          } else {
            featureSelection = items.first?.id
          }
        }
        #if PREVIEW_FIXTURES
          .background(ManagementTarget(kind: .search).allowsHitTesting(false))
        #endif
      if model.query.isEmpty {
        Text("⌘K").font(.system(size: 10.5, weight: .medium))
          .foregroundStyle(Color.studioDetail).fixedSize().accessibilityHidden(true)
          .allowsHitTesting(false)
        Button { browsingAll = true } label: {
          Image(systemName: "list.bullet").frame(width: 26, height: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(Color.studioDetail)
          .accessibilityLabel("浏览全部功能").panelHint("浏览全部功能")
          .popover(isPresented: $browsingAll, arrowEdge: .trailing) {
            FeatureBrowser(model: model, items: availableFeatures) { item in
              browsingAll = false
              Task { @MainActor in openFeature(item) }
            }.padding(14).frame(width: 436, height: 370)
          }
      } else {
        Button {
          model.query = ""
          functionFocused = false
        } label: {
          Image(systemName: "xmark.circle.fill").frame(width: 26, height: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("清除功能搜索").panelHint("清除功能搜索")
        #if PREVIEW_FIXTURES
          .background(ManagementTarget(kind: .clearSearch).allowsHitTesting(false))
        #endif
      }
    }.font(.system(size: 13))
      .padding(.horizontal, 6).frame(height: 32)
      .bed(9)
      .overlay {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .strokeBorder(
            functionFocused && windowActive ? Color.studioAccent : Color.studioLine.opacity(0.45),
            lineWidth: functionFocused && windowActive ? 1.5 : 0.5)
          .allowsHitTesting(false)
      }
  }
  private var availableFeatures: [Feature] {
    let items = model.query.isEmpty ? Feature.directory : Feature.search(model.query, shortcuts: model.shortcut)
    return items.filter {
      ($0.route != .feedback || IssueService.endpoint != nil)
        && ($0.route != .update || model.updater.isSupported)
    }
  }

  private var matches: [Feature] {
    guard !model.query.isEmpty else { return [] }
    let items = availableFeatures
    return items.isEmpty ? Feature.modules : items
  }

  private func openFeature(_ item: Feature) {
    functionFocused = false
    windowSettingsOrigin = false
    model.pasteTarget = nil
    retryImages = nil
    visit = item.canReturn ? FeatureVisit(item: item, query: model.query) : nil
    switch item.route {
    case .settings(let tab): selectModule(tab)
    case .manage(let tab): model.select(tab)
    case .quick(let action):
      model.query = ""
      model.runFromPreferences(action)
    case .shortcuts: openBindings(item.binding)
    case .startup: model.openStartup()
    case .update: model.openUpdate()
    case .feedback: openFeedback()
    case .privacy:
      model.query = ""
      editingShortcuts = false
      model.editingStartup = false
      model.editingUpdate = false
      model.settings = true
      privacyOpen = true
    case .ignored: model.select(.paste); model.editingClipPrivacy = true
    case .shotFeedback: model.select(.capture); model.editingFeedback = true
    case .shotBatch:
      model.query = ""
      model.openShotBatch()
    case .pdf, .collage, .convert:
      let selection = model.tab == .shelf && !model.configuring && !model.settings
        && model.query.isEmpty && !shelfSelection.isEmpty
        ? ShelfMenuRequest(model: model, origin: model.deck.selected, selection: shelfSelection) : searchShelf
      if let request = selection {
        model.select(.shelf)
        guard ShelfBrowser.imageBatch(request.files), item.route != .collage || request.files.count >= 2 else {
          retryImages = request
          return
        }
        request.export(in: model, pending: false, output: item.route.composition)
      } else { model.chooseImages(for: item.route) }
    case .historyImport, .historyExport, .client, .usage:
      model.select(.paste)
      guard !model.historyStorage.restoring, !model.clipMigration.busy else {
        model.say("历史记录正在处理，请稍后重试"); return
      }
      switch item.route {
      case .client: model.clipMCP.open(model)
      case .usage: usage = ClipUsage(model.history)
      case .historyImport:
        guard !model.historyStorage.locked else { model.say("请先恢复剪贴板存档"); return }
        model.clipMigration.begin(exporting: false)
      default:
        guard model.hasHistoryToExport else { model.say("没有可导出的记录"); return }
        model.clipMigration.begin(exporting: true, boardID: nil)
      }
    case .folder: model.select(.shelf); model.pick()
    case .importClipboard: model.select(.shelf); model.pasteFiles()
    case .shelfActions: model.select(.shelf); model.shelfPreferences = .actions
    case .shelfWatch: model.select(.shelf); model.shelfPreferences = .watch
    case .shelfHide: model.select(.shelf); model.shelfPreferences = .autoHide
    case .shelfExclude: model.select(.shelf); model.shelfPreferences = .exclusions
    case .shelfTrigger: model.select(.shelf); model.shelfPreferences = .triggers
    case .windowRules: model.select(.windows); model.cycleRules.open()
    case .windowProfile: model.select(.windows); model.cycleProfile.open()
    case .halfHour: model.select(.awake); model.startPower(30, display: model.power.keepDisplay)
    case .wheelButtons, .wheelApps, .wheelDevices:
      selectModule(.mouse)
      let wheel = model.wheel
      guard wheel.trial.remaining == 0 else { model.say("请先结束试滚"); return }
      if item.route == .wheelButtons { wheel.buttons.editing = true }
      else if item.route == .wheelApps { wheel.showRules() }
      else if wheel.enabled || wheel.damagedPreset {
        model.say("请先恢复系统滚动，再编辑设备规则")
      } else { wheel.editingDevices = true }
    }
  }

  @ViewBuilder var content: some View {
    if !model.query.isEmpty {
      let results = availableFeatures
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          Text(results.isEmpty ? "没找到这个功能。试试拼音首字母、快捷键，或从下方工具里找。" : "找到 \(results.count) 项功能")
            .font(WorkspaceType.detail).foregroundStyle(Color.studioDetail)
          if results.isEmpty {
            Spacer()
            Button("清除搜索") { model.query = ""; functionFocused = true }
          }
        }.padding(.horizontal, 4)
        FeatureList(model: model, items: results.isEmpty ? Feature.modules : results,
          highlighted: featureSelection, open: openFeature)
      }
    } else if model.settings && editingShortcuts {
      ShortcutSettings(model: model, focus: shortcutFocus) { leaveBindings() }
        #if PREVIEW_FIXTURES
          .background(ManagementTarget(kind: .editor).allowsHitTesting(false))
        #endif
    } else if model.settings && privacyOpen {
      PrivacyView(model: model)
    } else if model.settings {
      workspacePreferences
    } else {
      if model.tab == .capture && model.editingFeedback {
        ShotFeedbackView(feedback: model.shotFeedback)
      } else if model.configuring && model.tab == .awake {
        AwakeControls(model: model)
      } else if model.configuring && model.tab != .mouse {
        StudioModule(model: model, manage: openManagement)
      } else if model.reading.active && model.tab != .shelf {
        ReadingControls(model: model)
      } else if (model.tab == .paste && model.historyStorage.restoring)
        || (model.tab == .shelf && model.shelfStorage.restoring)
      {
        ProgressView(model.tab == .paste ? "正在载入剪贴板历史…" : "正在载入暂存架…")
      } else {
        switch model.tab {
        case .shelf: shelf
        case .paste:
          if model.clipMCP.active {
            ClipMCPView(model: model, flow: model.clipMCP) { model.clipMCP.leave() }
          } else if model.clipMigration.active {
            ClipMigrationView(model: model, flow: model.clipMigration) {
              filter = ""
              criteria = ClipFilter()
            }
          } else if model.editingClipPrivacy {
            ShelfExclusionEditor(exclusions: model.exclusions, clipboard: true) {
              model.editingClipPrivacy = false
            }
          } else if let editor = model.clipEditor {
            switch editor {
            case .image(let copy):
              @Bindable var copy = copy
              ClipImageView(model: model, item: copy.source, close: { model.clipEditor = nil },
                edits: $copy.edits).id(ObjectIdentifier(copy))
            case .text(let copy):
              @Bindable var copy = copy
              ClipDraftView(model: model, draft: $copy.edits, session: copy, showsTitle: false) { model.clipEditor = nil }
                .id(ObjectIdentifier(copy))
            case .board(let draft):
              BoardEditor(model: model, draft: draft) { id in
                criteria = ClipFilter(boardID: id)
                filter = ""
                model.clipEditor = nil
              } cancel: { model.clipEditor = nil }.id(draft.id)
            }
          } else {
            paste
          }
        case .bar, .windows:
          if model.tab == .bar && model.catalog.barStorage.blocksList {
            BarStorageRecovery(catalog: model.catalog)
          } else if model.tab == .windows && model.cycleProfile.editing {
            CycleProfileEditor(model: model, back: closeWindowEditor)
          } else if model.tab == .windows && model.cycleRules.editing {
            CycleRulePage(model: model, back: closeWindowEditor)
          } else if model.tab == .windows, let row = model.catalog.tabs.target {
            WindowTabPage(model: model, row: row)
          } else if model.tab == .windows, let row = model.catalog.preview.target {
            WindowDetail(model: model, row: row)
          } else {
            @Bindable var catalog = model.catalog
            TargetBrowser(model: model, filter: model.tab == .bar ? $catalog.barQuery : $filter)
          }
        case .mouse:
          mouse
            .onChange(of: windowActive, initial: true) { _, _ in refreshWheelAccess() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
              refreshWheelAccess()
            }
        case .capture:
          WorkspaceCapture(model: model)
        case .awake: AwakeControls(model: model)
        }
      }
    }
  }
  @ViewBuilder private var storageIssues: some View {
    ForEach([model.historyStorage, model.shelfStorage], id: \.kind) { store in
      if !store.error.isEmpty {
        HStack {
          Label(store.kind.title + "，" + store.error, systemImage: "exclamationmark.triangle")
            .font(.callout).fixedSize(horizontal: false, vertical: true)
          Spacer()
          StorageRecovery(model: model, store: store)
          if store.kind == .history { historyBackup }
        }
      }
    }
  }

  @ViewBuilder private var historyBackup: some View {
    if !model.historyStorage.error.isEmpty, model.hasHistoryToExport {
      Button("加密导出历史…") {
        model.select(.paste)
        model.clipMigration.begin(exporting: true)
      }
      .fixedSize().disabled(model.historyStorage.busy || model.clipMigration.busy)
      .panelHint("另存当前剪贴板历史与收藏板，不会更改本机存档")
      .accessibilityLabel("加密导出当前剪贴板历史与收藏板")
      #if PREVIEW_FIXTURES
      .background(HistoryBackupTarget().allowsHitTesting(false))
      #endif
    }
  }

  private var workspacePreferences: some View {
    ScrollViewReader { reader in
      WorkspacePage {
        WorkspaceGroup("通用") {
          StudioRow("外观") { StudioAppearancePicker() }
          Divider()
          StartupControls(model: model).id("launch")
          Divider()
          Button { openBindings() } label: {
            StudioRow("编辑全局快捷键", model.shortcut.conflicts.isEmpty && !model.shortcut.hasCycleConflict
              && !model.shortcut.bindingsDamaged ? nil : "快捷键有冲突或无法启用") {
              Image(systemName: "chevron.right").foregroundStyle(Color.studioDetail)
            }.contentShape(Rectangle())
          }.buttonStyle(.plain)
        }
        let updates = UpdateControls(model: model)
        updates.id("update")
        WorkspaceGroup("隐私与数据") {
          Button {
            model.editingStartup = false
            model.editingUpdate = false
            privacyOpen = true
          } label: {
            StudioRow("系统权限与数据保护") {
              Image(systemName: "chevron.right").foregroundStyle(Color.studioDetail)
            }.contentShape(Rectangle())
          }.buttonStyle(.plain).panelHint("查看系统权限与数据保护说明")
        }
        if IssueService.endpoint != nil {
          WorkspaceGroup("关于七巧") {
            HStack(spacing: 12) {
              Link(destination: URL(string: "https://qiqiao-azx.pages.dev/")!) {
                Label("访问官网", systemImage: "arrow.up.right")
              }.accessibilityLabel("打开七巧官网")
              Button("填写反馈…") { openFeedback() }
            }
          }
        }
        storageIssues
        if !updates.showsSection {
          Text("七巧 " + model.updater.currentVersion.raw).foregroundStyle(Color.clayCaption)
        }
      }
      .onAppear {
        if model.editingUpdate { reader.scrollTo("update", anchor: .center) }
        else if model.editingStartup { reader.scrollTo("launch", anchor: .center) }
      }
      .onChange(of: model.editingUpdate) { _, open in
        if open { reader.scrollTo("update", anchor: .center) }
      }
      .onChange(of: model.editingStartup) { _, open in
        if open { reader.scrollTo("launch", anchor: .center) }
      }
    }
  }

  func action(_ title: String, _ symbol: String? = nil, primary: Bool = false, run: @escaping () -> Void) -> some View {
    Button(action: run) {
      HStack {
        if let symbol { Image(systemName: symbol) }
        Text(title)
      }.font(.system(size: 13, weight: .medium)).padding(.horizontal, 13).frame(height: 34)
    }.buttonStyle(SoftPress(selected: primary))
  }
  @State private var exclusionsFromTrigger = false

  private func closeExclusions() {
    model.shelfPreferences = exclusionsFromTrigger ? .triggers : nil
    exclusionsFromTrigger = false
  }

  @ViewBuilder var shelf: some View {
    if model.shelfPreferences != nil {
      if model.shelfPreferences == .actions {
        ShelfActionsEditor(model: model) { model.shelfPreferences = nil }
      } else if model.shelfPreferences == .watch {
        WatchEditor(model: model) { model.shelfPreferences = nil }
      } else if model.shelfPreferences == .autoHide {
        WorkspacePage {
          WorkspaceGroup("自动收起暂存浮窗") { ShelfHideOptions(hide: model.shelfAutoHide) }
          Button("完成") { model.shelfPreferences = nil }
        }.toggleStyle(ClaySwitch())
      } else if model.shelfPreferences == .exclusions {
        ShelfExclusionEditor(exclusions: model.shelfTriggers.exclusions, finish: closeExclusions)
      } else {
        WorkspacePage {
          ShelfTriggerOptions(trigger: model.shelfTriggers) {
            exclusionsFromTrigger = true
            model.shelfPreferences = .exclusions
          }
          Button("完成") { model.shelfPreferences = nil }
        }
      }
    } else if editingShelf {
      ShelfPageEditor(model: model) { shelfEditor = nil }.id(model.deck.selected)
    } else if model.shelf.urls.isEmpty && !model.imageJob.active && !model.reading.active {
      ShelfTrashBanner(model: model)
      if model.shelfArchiveBlocked {
        HStack(spacing: 24) {
          ClayFolder(opened: false).scaleEffect(0.8)
            .frame(width: 116, height: 101)
            .allowsHitTesting(false).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 10) {
            Text("暂存架已暂停接收").font(.headline)
            Text(model.shelfStorage.conflict ? "存档已变化。请先保留本次内容，再重新载入。" : "存档暂时不可用。请在七巧设置中重试。")
              .font(.callout)
            Button("检查存档") { toggleSettings() }.buttonStyle(ClayButton()).fixedSize()
          }
        }
      } else {
        Button { model.pick() } label: {
          VStack(spacing: 10) {
            Text("拖入文件或点按添加").font(.headline)
            Text("也可按 ⌘V 粘贴").foregroundStyle(Color.studioDetail)
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.studioPanel, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.studioLine, style: StrokeStyle(lineWidth: 1, dash: [6, 4])))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).panelHint("可暂存文件、图片、文字和链接，原件保留在原处")
          .disabled(!model.acceptsShelfFiles || model.promiseProgress != nil || model.shelfArchiveBlocked)
      }
    } else {
      ShelfBrowser(model: model, origin: model.deck.selected, selected: $shelfSelection).id(model.deck.selected)
    }
  }
  private var emptyShelf: some View {
    HStack {
      Spacer()
      Button {
        model.pick()
      } label: {
        Image(nsImage: Art.photo).resizable().frame(width: 146, height: 138).clipShape(
          Outline(
            "1,16 13,13 15,5 45,7 84,1 86,3 87,10 93,11 91,36 99,83 99,85 84,87 83,91 67,90 17,99 14,98 13,88 5,87 8,54"
          )
        ).shadow(color: .shadowClay.opacity(0.35), radius: 4, y: 6)
      }.panelHint("添加图片或文件")
      Spacer()
      Button {
        model.pick()
      } label: {
        ClayFolder(opened: false)
      }.panelHint("点按选择文件或文件夹")
      Spacer()
      Button {
        model.pick()
      } label: {
        Image(nsImage: Art.pdf).resizable().frame(width: 112, height: 130).clipShape(
          Outline("1,7 4,2 10,0 69,0 98,23 100,29 99,93 96,98 90,100 9,99 3,97 1,92")
        ).shadow(color: .shadowClay.opacity(0.35), radius: 4, y: 6)
      }.panelHint("添加文档")
      Spacer()
    }.buttonStyle(SoftPress(raised: false)).overlay(alignment: .bottom) {
      HStack(spacing: 6) {
        Text("拖入文件、文字、图片或链接，也可用右键「服务」")
          .help("在支持系统服务的应用中，选中内容后右键选择「服务」里的七巧，可加入当前架或新建架")

      }.font(.callout).offset(y: 32)

    }
  }

  private func filterMenu(sources: [String]) -> some View {
    return Menu {
      Picker("类型", selection: $criteria.kind) {
        ForEach(ClipKind.allCases, id: \.self) { Text($0.rawValue) }
      }.pickerStyle(.menu)
      Picker("时间", selection: $criteria.age) {
        ForEach(ClipAge.allCases, id: \.self) { Text($0.rawValue) }
      }.pickerStyle(.menu)
      Picker("来源", selection: $criteria.source) {
        Text("全部来源").tag(nil as String?)
        ForEach(sources, id: \.self) { name in
          Text(name.isEmpty ? "未知来源" : name).tag(Optional(name))
        }
      }.pickerStyle(.menu)
      Toggle("只看收藏", isOn: $criteria.pinned)
      Divider()
      Button("重置筛选") {
        criteria = ClipFilter()
      }
    } label: {
      Label(
        criteria == ClipFilter() ? "筛选" : "已筛选",
        systemImage: criteria == ClipFilter()
          ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
    }.clayMenu().frame(minWidth: 88).fixedSize()
  }
  private func clearMenu(_ shown: ClipRows, removable: Int) -> some View {
    return Menu("清理") {
      Button("清理当前结果，保留收藏（" + String(removable) + "）") {
        removal = ClipRemoval(Array(shown))
        confirmClear = true
      }.disabled(removable == 0)
      Divider()
      Button("清空全部历史与收藏…", role: .destructive) {
        removal = ClipRemoval(model.history.entries, includePinned: true)
        confirmClear = true
      }
    }.clayMenu().fixedSize().disabled(
      model.history.entries.isEmpty || model.historyStorage.restoring
    )
    .confirmationDialog(
      removal.expiredFavorite
        ? "这条记录已超过保留期限，取消收藏会立即删除。继续吗？"
        : removal.includePinned && removal.count == 1 ? "删除这条记录？"
        : removal.includePinned
          ? "清空全部历史与收藏，共 \(removal.count) 条？空收藏板会保留。" : "清理当前结果中的 \(removal.count) 条记录？收藏会保留。",
      isPresented: $confirmClear, titleVisibility: .visible
    ) {
      Button("删除 \(removal.count) 条", role: .destructive) {
        let before = model.history.entries.count
        model.history.entries.removeAll { removal.contains($0) }
        let removed = before - model.history.entries.count
        model.say(removed > 0 ? "已删除 \(removed) 条" : "记录已变化，未删除")
      }
      Button("取消", role: .cancel) {}
    } message: {
      if confirmClear, let detail = removal.detail(in: model.history.entries) {
        Text(verbatim: detail)
      }
    }
  }
  private var recordingMenu: some View {
    Menu {
      Button("加密导出历史或收藏板…") {
        model.clipMigration.begin(exporting: true, boardID: nil)
      }.disabled(model.clipMigration.busy || !model.hasHistoryToExport)
      Button("导入剪贴板数据…") {
        model.clipMigration.begin(exporting: false)
      }
        .disabled(model.clipMigration.busy || model.historyStorage.locked)
      Divider()
      Button(model.clipMCP.connected ? "本机客户端（MCP）· 已连接…" :
        model.clipMCP.listening ? "本机客户端（MCP）· 等待中…" : "本机客户端（MCP）…") {
        model.clipMCP.open(model)
      }
      Button("查看本地记录与占用…") { usage = ClipUsage(model.history) }

    } label: {
      Image(systemName: "ellipsis.circle")
    }.clayMenu().fixedSize().accessibilityLabel("更多历史操作").panelHint("导入、导出与本机访问")
  }
  private var clipDrop: some View { dropTarget(empty: false) }

  private func dropTarget(empty: Bool) -> some View {
    ClipDropTarget(model: model, empty: empty) {
      criteria = ClipFilter()
      filter = ""
      selectedClip = model.history.entries.first?.id
      selectedRow = 0
    }
  }

  private func togglePin(_ item: Clip) {
    guard
      let i = model.history.entries.firstIndex(where: {
        $0.id == item.id && $0.created == item.created
      })
    else { return }
    if item.starred && item.boardID == nil && item.ordinaryDeadline <= Date() {
      removal = ClipRemoval([item], includePinned: true, expiredFavorite: true)
      confirmClear = true
    } else {
      model.history.entries[i].starred.toggle()
    }
  }

  @discardableResult
  private func choose(_ item: Clip, preview: Bool = false) -> Bool {
    // Menu actions can outlive the ordering in which their row was rendered.
    let request = ClipRequest(generation: model.historyGeneration, text: filter,
      criteria: criteria, clockRevision: clockRevision)
    guard let index = page?.index(of: ClipVersion(item), for: request, entries: model.history.entries)
    else {
      model.say("当前结果已变化，请重新选择")
      return false
    }
    selectedRow = index
    selectedClip = item.id
    historyFocused = true
    if preview { model.clipPreview = ClipVersion(item) }
    return true
  }

  private func useClip(_ item: Clip) {
    guard choose(item) else { return }
    if model.pasteTarget == nil { model.copy(item) } else { model.pasteToPrevious(item) }
  }

  private func editCopyAfterMenu(_ item: Clip) {
    // Let AppKit finish dismissing the tracking menu before replacing its source view.
    DispatchQueue.main.async {
      guard model.tab == .paste, !model.configuring, !model.settings, model.query.isEmpty,
        model.clipEditor == nil, editorTitle == nil, choose(item) else { return }
      model.clipEditor = ClipEditor(copy: item)
    }
  }

  @ViewBuilder private func clipActions(_ item: Clip, footer: Bool = false) -> some View {
    if !footer { Button("预览") { choose(item, preview: true) } }
    if model.pasteTarget != nil {
      if footer {
        Button("粘贴为文本") { model.pasteToPrevious(item, format: .plain) }
          .disabled(!item.hasTextRepresentation)
      } else {
        ClipPasteActions(item: item) { model.pasteToPrevious(item, format: $0) }
      }
    }
    if !footer || model.pasteTarget != nil { Button("复制") { model.copy(item) } }
    ClipFileMenu(model: model, item: item)
    if ClipImage.supports(item) {
      Button("编辑图片副本…") { editCopyAfterMenu(item) }
    } else {
      Button("编辑副本…") { editCopyAfterMenu(item) }.disabled(
        !ClipDraft.supports(item))
    }
    if model.alwaysPlain {
      Button("按原格式复制") { model.copyOriginal(item) }
      if model.pasteTarget != nil {
        Button("按原格式粘贴") { model.pasteToPrevious(item, format: .original) }
      }
    }
    Menu("移动到收藏板") {
      BoardDestinations(model: model, item: item)
    }
    Button("复制纯文本") { model.plain(item) }.disabled(!item.hasTextRepresentation)
    Button("加入连续粘贴") {
      model.queue.enqueue(item.id)
      model.runFromPreferences(.pasteStack)
    }
    Divider()
    Button("删除这条记录", role: .destructive) {
      removal = ClipRemoval([item], includePinned: true)
      confirmClear = true
    }
  }

  private func clipLine(_ item: Clip, active: Clip?, number: Int?) -> some View {
    HStack {
      Image(systemName: "line.3.horizontal").font(.caption)
        .foregroundStyle(Color.clayDetail).frame(width: 18, height: 19)
        .overlay(ClipDragHandle(model: model, item: item))
        .accessibilityLabel("按原格式拖出").panelHint("按原格式拖出")
      Button {
        togglePin(item)
      } label: {
        Image(systemName: item.starred ? "star.fill" : "star")
      }.panelHint(item.starred ? "取消星标" : "加星标").accessibilityLabel(
        item.starred ? "取消星标" : "加星标")
      Button {
        // The row itself is the primary action. Keep subsequent keyboard
        // commands on that row, unlike an independent card's copy icon.
        guard choose(item) else { return }
        model.copy(item)
      } label: {
        HStack(spacing: 8) {
          if let name = item.nickname {
            Text(verbatim: name).fontWeight(.semibold).truncationMode(.middle)
          }
          Text(verbatim: item.title).truncationMode(.middle)
            .foregroundStyle(item.nickname == nil ? Color.studioInk : Color.studioDetail)
          Spacer(minLength: 0)
          if let number { ClipNumberHint(number: number) }
          Text(item.source).font(.caption).foregroundStyle(Color.clayCaption)
            .help(item.created.formatted())
        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
          .frame(minHeight: 36)
          .contentShape(Rectangle())
      }.panelHint("选中并复制到剪贴板")
        .accessibilityAddTraits(item.id == active?.id ? .isSelected : [])
        .accessibilityHint("选中并复制到剪贴板")
      if let target = model.pasteTarget {
        Button { model.pasteToPrevious(item) } label: {
          Image(systemName: "arrow.turn.down.left").frame(width: 28, height: 28)
        }.panelHint("粘贴到" + target.name).accessibilityLabel("粘贴到" + target.name)
      }
      Menu {
        clipActions(item)
      } label: {
        Image(systemName: "ellipsis.circle").frame(width: 28, height: 28)
      }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("更多记录操作").panelHint("更多记录操作")
    }.buttonStyle(SoftPress(raised: false)).clayRow()
      .overlay(
        RoundedRectangle(cornerRadius: 12).strokeBorder(
          item.id == active?.id ? Color.honey : .clear, lineWidth: 1.4
        ).allowsHitTesting(false)
      )
  }

  private func clipResults(_ shown: ClipRows, active: Clip?, query: String) -> some View {
    // Resolve only the visible payloads. The range also supplies the IDs
    // used by ScrollViewReader when stepping through results.
    let selected = shown.indices.contains(selectedRow) ? selectedRow : nil
    return ScrollViewReader { reader in
      Group {
        if cards {
          ClayScroll(.horizontal, mapsVerticalWheel: true) {
            LazyHStack(spacing: 10) {
              ForEach(shown.indices, id: \.self) { i in
                let item = shown[i]
                ClipCard(model: model, item: item, active: item.id == active?.id,
                  select: { choose(item) }, use: { useClip(item) },
                  preview: { choose(item, preview: true) },
                  pin: { togglePin(item) }, shortcutNumber: quickNumbers && i < 9 ? i + 1 : nil, searchQuery: query)
                  .contextMenu { clipActions(item) }
              }
            }.padding(.horizontal, 3)
          }
        } else {
          ClayScroll {
            LazyVStack {
              ForEach(shown.indices, id: \.self) { i in
                let item = shown[i]
                clipLine(item, active: active, number: quickNumbers && i < 9 ? i + 1 : nil)
                  .contextMenu { clipActions(item) }
              }
            }
          }
        }
      }
      .onChange(of: selected, initial: true) { _, position in
        if let position { reader.scrollTo(position) }
      }
      .onChange(of: cards) { _, _ in
        if let selected { reader.scrollTo(selected) }
      }
      .onChange(of: query) { _, _ in
        if let selected { reader.scrollTo(selected) }
      }
    }
  }

  private var noHistoryMatch: some View {
    let board = criteria.boardID != nil && filter.isEmpty
    return VStack(spacing: 10) {
      Image(systemName: board ? "folder" : "magnifyingglass")
        .font(.system(size: 26, weight: .medium)).foregroundStyle(Color.studioDetail)
        .accessibilityHidden(true)
      Text(criteria.emptyTitle(in: model.history.boards)).font(.headline)
        .lineLimit(1).truncationMode(.middle)
      Text(!filter.isEmpty && criteria != ClipFilter() ? "可以保留关键词，换到全部历史再找一次。" :
        board && criteria == ClipFilter(boardID: criteria.boardID) ? "在记录的更多操作里，可以把它加入收藏板。" :
        filter.isEmpty ? "试试其他时间、类型或来源。" : "试试更短的关键词、拼音首字母或应用名。")
        .font(WorkspaceType.detail).foregroundStyle(Color.studioDetail)
      HStack {
        if !filter.isEmpty && criteria != ClipFilter() {
          Button("在全部历史中搜索") { criteria = ClipFilter(); historySearchFocus = UUID() }
            .buttonStyle(ClayButton(primary: true))
        }
        if !filter.isEmpty {
          Button("清除搜索") { filter = ""; historySearchFocus = UUID() }
            .buttonStyle(ClayButton(primary: criteria == ClipFilter()))
        } else if criteria != ClipFilter() {
          Button("显示全部记录") { criteria = ClipFilter() }
        }
      }.padding(.top, 4)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }
  private func runClipCommand(_ command: ClipPanelKey, request: ClipRequest, rows: ClipRows) -> Bool {
    guard !selecting, !confirmClear, usage == nil, model.clipPreview == nil,
      model.clipEditor == nil, !model.editingClipPrivacy, !model.busy,
      model.tab == .paste, !model.settings, model.query.isEmpty,
      !model.historyStorage.restoring, !model.historyStorage.locked else { return false }
    switch command {
    case .board(let n):
      guard (0...model.history.boards.count).contains(n) else { return false }
      criteria.boardID = n == 0 ? nil : model.history.boards[n - 1].id
      if n == 0 { criteria.pinned = false }
    case .stepBoard(let step):
      guard !model.history.boards.isEmpty else { return false }
      criteria.stepBoard(model.history.boards, by: step)
    case .newBoard: model.clipEditor = .board(BoardDraft())
    case .pause:
      if model.recording || model.resumeTime != nil {
        model.setRecording(false)
        model.say("已暂停记录，需要时可点「恢复记录」")
      } else { model.say("记录已暂停，点「恢复记录」可恢复") }
    default:
      guard page?.request == request, request.generation == model.historyGeneration,
        request.text == filter, request.criteria == criteria, request.clockRevision == clockRevision,
        rows.indices.contains(selectedRow), !rows[selectedRow].expired(at: Date())
      else { model.say("当前结果不可用，请稍后再试"); return true }
      let active = rows[selectedRow]
      if page?.complete == false {
        switch command {
        case .selectAll, .remove, .edge(true):
          model.say("正在搜索全部记录，请稍后再试")
          return true
        default: break
        }
      }
      switch command {
      case .edge(let last):
        let index = last ? rows.count - 1 : 0
        selectedRow = index
        selectedClip = rows[index].id
      case .quick(let number, let plain):
        guard quickNumbers, (1...9).contains(number), rows.indices.contains(number - 1),
          !rows[number - 1].expired(at: Date()) else {
          model.say("当前结果没有对应编号")
          return true
        }
        guard choose(rows[number - 1]) else { return true }
        model.pasteToPrevious(rows[number - 1], format: plain ? .plain : .automatic)
      case .selectAll:
        var batch = ClipBatch()
        batch.selectAll(rows)
        initialBatch = batch
        selecting = true
      case .edit:
        if let editor = ClipEditor(copy: active) { model.clipEditor = editor }
        else { model.say("这条记录不支持编辑副本") }
      case .remove:
        removal = ClipRemoval([active], includePinned: true)
        confirmClear = true
      default: return false
      }
    }
    return true
  }

  var paste: some View {
    let request = ClipRequest(
      generation: model.historyGeneration, text: filter, criteria: criteria,
      clockRevision: clockRevision)
    let ready = page?.request == request
    let complete = ready && page?.complete == true
    let shown = page?.rows(for: request, entries: model.history.entries) ?? ClipRows()
    let active = shown.indices.contains(selectedRow) ? shown[selectedRow] : shown.first
    return VStack(spacing: 14) {
      if let version = model.clipPreview, let item = model.history.entries.first(where: version.matches) {
        ClipPreviewView(item: item, close: { model.clipPreview = nil },
          copy: { model.copy(item) },
          paste: model.pasteTarget.map { _ in { model.pasteToPrevious(item, format: $0) } })
          .id(item.id)
      } else if selecting {
        ClipBatchView(model: model, rows: shown, request: request, ready: complete, initialSelection: initialBatch) {
          selecting = false
        }
      } else {
        HStack(spacing: 10) {

          Button {
            cards.toggle()
            ClipNavigation.save(cards: cards)
          } label: {
            Image(systemName: cards ? "list.bullet" : "rectangle.split.3x1")
          }.panelHint(cards ? "切换到列表" : "切换到横向卡片")
            .accessibilityLabel(cards ? "切换到列表" : "切换到横向卡片")
          BoardMenu(model: model, criteria: $criteria, quickNumbers: $quickNumbers)
          ClaySearch(hint: "搜索记录", query: $filter, focusRequest: historySearchFocus)
            .help("搜索全文、拼音或来源").frame(
            minWidth: 100, maxWidth: .infinity)
          filterMenu(sources: page?.request.generation == request.generation ? page?.sources ?? [] : [])
          Button {
            initialBatch = ClipBatch()
            selecting = true
          } label: {
            Image(systemName: "checklist")
          }
          .disabled(!complete || shown.isEmpty).panelHint("多选记录").accessibilityLabel("多选记录")
          clearMenu(shown, removable: complete ? page?.removable ?? 0 : 0).disabled(!complete)
          recordingMenu
        }
        if !model.queue.ids.isEmpty || !model.queue.completed.isEmpty {
          HStack {
            if let next = model.history.entries.first(where: { $0.id == model.queue.ids.first }) {
              clipDrop
              Text(next.title).lineLimit(1).foregroundStyle(Color.clayCaption)
            } else {
              Text("已完成连续粘贴")
            }
            Spacer()
            Button("连续粘贴…") { model.runFromPreferences(.pasteStack) }
          }
        }
        if model.history.entries.isEmpty {
          dropTarget(empty: true)
        } else {
          // Reuse the existing card views while a keystroke is in flight.
          // Only the matching page can supply actions or keyboard targets.
          let previous = !ready && page?.request.canPreviewWhileTyping(request) == true ? page : nil
          let rendered = previous.map { $0.rows(for: $0.request, entries: model.history.entries) } ?? shown
          let highlight = rendered.indices.contains(selectedRow) ? rendered[selectedRow] : rendered.first
          clipResults(rendered, active: highlight, query: previous?.request.text ?? filter)
            .disabled(!ready)
            .allowsHitTesting(ready)
            .accessibilityHidden(!ready)
            .opacity(!ready && waitingFor == request ? 0 : 1)
            .overlay {
              if ready && shown.isEmpty {
                noHistoryMatch
              } else if !ready {
                Text("正在搜索…").foregroundStyle(Color.clayCaption).opacity(waitingFor == request ? 1 : 0)
                  .task(id: request) {
                    do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                    if !Task.isCancelled { waitingFor = request }
                  }.onDisappear { waitingFor = nil }
              }
            }
          if model.queue.ids.isEmpty && model.queue.completed.isEmpty {
            HStack {
              clipDrop
              if let target = model.pasteTarget {
                Text("粘贴到 " + target.name).font(.callout).lineLimit(1)
                  .truncationMode(.middle).help(target.name)
                  .frame(maxWidth: model.note.isEmpty ? nil : 158, alignment: .leading)
              }
              if !model.note.isEmpty {
                Text(model.note).font(.callout).lineLimit(1).help(model.note)
              } else if model.pasteTarget == nil && active != nil {
                ViewThatFits(in: .horizontal) {
                  Text("⇧↩ 纯文本　⌘C 复制").fixedSize()
                  Text("⇧↩ 纯文本").fixedSize()
                  Color.clear.frame(width: 0, height: 0)
                }.font(.callout)
              }
              Spacer()
              if let active {
                if active.size <= 64 * 1024, let draft = ClipDraft(active), !draft.isColor,
                  draft.isLink || draft.text.contains(where: \.isNewline) {
                  Button(draft.isLink ? "整理链接" : "合并为一行") {
                    guard choose(active), let editor = ClipEditor(copy: active) else { return }
                    if !draft.isLink, case .text(let copy) = editor { copy.edits.apply(.singleLine) }
                    model.clipEditor = editor
                  }.fixedSize().panelHint("预览并编辑副本，原记录不变")
                }
                if ClipDraft.supports(active) || ClipImage.supports(active) {
                  Button("编辑副本") {
                    if choose(active) { model.clipEditor = ClipEditor(copy: active) }
                  }.fixedSize().panelHint("编辑副本，保留原记录")
                }
                if cards {
                  Menu("更多") { clipActions(active, footer: true) }
                    .clayMenu().fixedSize().panelHint("编辑、收藏板、连续粘贴和删除")
                    .accessibilityLabel("所选记录的更多操作")
                }
                if active.hasTextRepresentation {
                  Button(model.pasteTarget == nil ? "复制纯文本" : "粘贴纯文本") {
                    guard choose(active) else { return }
                    if model.pasteTarget == nil { model.plain(active) }
                    else { model.pasteToPrevious(active, format: .plain) }
                  }.fixedSize().panelHint("仅使用文字，去除格式 ⇧↩")
                }
                Button { choose(active, preview: true) } label: {
                  Label("预览", systemImage: "eye")
                }.fixedSize().panelHint("空格预览")
                Button {
                  useClip(active)
                } label: {
                  Label(model.pasteTarget == nil ? "复制" : "粘贴",
                    systemImage: model.pasteTarget == nil ? "doc.on.doc" : "doc.on.clipboard")
                }.buttonStyle(ClayButton(primary: true)).fixedSize()
                  .panelHint("回车使用选中项，⇧↩ 使用纯文本，⌘C 复制")
              }
            }.font(.caption).frame(minHeight: 28)
          }
        }
      }
    }.background {
      Color.clear.focusable().focusEffectDisabled().focused($historyFocused)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
      .onAppear { if !selecting { historyFocused = true } }
      .onChange(of: selecting) { _, value in
        if !value { initialBatch = ClipBatch(); historyFocused = true }
      }
      .onChange(of: quickNumbers) { _, value in
        ClipPanelKey.saveQuick(value)
        model.say(value ? "⌘1–9 按结果顺序使用，按住 ⇧ 仅用纯文本" : "⌘1–9 已恢复切换收藏板")
      }
      .onChange(of: model.clipPreview) { _, _ in if !selecting { historyFocused = true } }
      .background {
        ClipCommandBridge(quick: quickNumbers) { command in
          runClipCommand(command, request: request, rows: shown)
        }.allowsHitTesting(false).accessibilityHidden(true)
      }
      .onKeyPress(.delete, phases: .down) { key in
        guard key.modifiers.isEmpty, let window = NSApp.keyWindow as? Popup,
          !(window.firstResponder is NSTextView), window.attachedSheet == nil, NSApp.modalWindow == nil
        else { return .ignored }
        return runClipCommand(.remove, request: request, rows: shown) ? .handled : .ignored
      }
      .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .space, .return, "c"]) { key in
      guard !selecting, ready, request.generation == model.historyGeneration,
        page?.request == request, request.text == filter, request.criteria == criteria,
        request.clockRevision == clockRevision,
        let active, shown.indices.contains(selectedRow),
        fieldEditor == nil,
        model.clipPreview?.matches(active) != false
      else { return .ignored }
      let modifiers = key.modifiers.intersection([.shift, .command, .control, .option])
      guard key.phase == .down || [.upArrow, .downArrow, .leftArrow, .rightArrow].contains(key.key) else { return .ignored }
      switch key.key {
      case .upArrow, .downArrow, .leftArrow, .rightArrow:
        let vertical = key.key == .upArrow || key.key == .downArrow
        guard modifiers.isEmpty, cards || vertical, !vertical || model.clipPreview == nil,
          let next = ClipNavigation.index(selectedRow,
            step: key.key == .upArrow || key.key == .leftArrow ? -1 : 1, count: shown.count)
        else { return .ignored }
        selectedRow = next
        selectedClip = shown[next].id
        if model.clipPreview != nil { model.clipPreview = ClipVersion(shown[next]) }
      case .space where modifiers.isEmpty:
        model.clipPreview = model.clipPreview == nil ? ClipVersion(active) : nil
      case .return where modifiers.isEmpty || modifiers == .shift:
        model.pasteToPrevious(active, format: modifiers == .shift ? .plain : .automatic)
      case "c" where modifiers == .command && key.phase == .down: model.copy(active)
      default: return .ignored
      }
      return .handled
    }.padding(4)
      #if PREVIEW_FIXTURES
        .onReceive(NotificationCenter.default.publisher(for: SearchStudy.input)) { notification in
          if let query = notification.object as? String { filter = query }
        }
        .onChange(of: page?.complete == true ? page?.request : nil) { _, next in
          SearchStudy.shared.updated(next?.text)
        }
        .onChange(of: page?.complete == false ? page?.request : nil) { _, next in
          if next != nil { SearchStudy.shared.firstDisplayed(page) }
        }
      #endif
      .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
        clockRevision += 1
      }
      .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
        clockRevision += 1
      }
      .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in
        clockRevision += 1
      }
      .onDisappear {
        model.clipPreview = nil
        historySearchFocus = nil
        selecting = false
        page = nil
        selectedRow = 0
        // An editor replaces the results view. Restore by identity after the query reloads.
        if model.clipEditor == nil { selectedClip = nil }
      }
      .task(id: request) {
        guard request.generation == model.historyGeneration, !Task.isCancelled else { return }
        let result = await model.historyPage(request) { first in
          guard request.text == filter, request.criteria == criteria, request.clockRevision == clockRevision,
            model.clipPreview == nil, model.clipEditor == nil, !selecting, selectedClip == nil else { return }
          selectedRow = 0
          page = first
        }
        if !Task.isCancelled, request.generation == model.historyGeneration,
          request.text == filter, request.criteria == criteria, request.clockRevision == clockRevision
        {
          let rows = result?.rows(for: request, entries: model.history.entries) ?? ClipRows()
          let restored = (model.clipPreview?.id ?? selectedClip).flatMap { id in rows.firstIndex { $0.id == id } }
          selectedRow = restored ?? 0
          if restored == nil { selectedClip = nil }
          page = result
          #if PREVIEW_FIXTURES
            if CommandLine.arguments.contains("--snapshot"), CommandLine.arguments.contains("--clip-end"),
             let last = rows.last {
              selectedRow = rows.count - 1
              selectedClip = last.id
            }
            if let result { SearchStudy.shared.result(result) }
            if CommandLine.arguments.contains("--snapshot")
              && CommandLine.arguments.contains("--paste-batch")
            {
              selecting = true
            }
          #endif
        }
      }
  }
  private func leaveWheel() {
    model.wheel.trial.cancel()
    model.wheel.buttons.editing = false
    model.wheel.closeDevices()
    model.wheel.editingRules = false
    model.wheel.editingPreset = false
  }
  // This only selects the visible action. Wheel.start checks the actual permission again.
  private func refreshWheelAccess() {
    #if PREVIEW_FIXTURES
      if CommandLine.arguments.contains("--snapshot") {
        if CommandLine.arguments.contains("--wheel-ready") { wheelAuthorized = true; return }
        if CommandLine.arguments.contains("--needs-access") { wheelAuthorized = false; return }
      }
    #endif
    wheelAuthorized = AXIsProcessTrusted()
  }

  @ViewBuilder var mouse: some View {
    let wheel = model.wheel
    WorkspacePage {
      if wheel.damagedPreset || (!wheel.enabled && !wheelAuthorized) {
        Label(wheelHint(wheel), systemImage: "exclamationmark.circle")
          .foregroundStyle(Color.studioDetail).fixedSize(horizontal: false, vertical: true)
      }
      let state: String? = wheel.waitingForMouseTool ? "已暂停，等待其他工具退出"
        : wheel.trial.remaining > 0 ? "试滚中，打开开关即可保留"
        : wheel.changedPreset && !wheel.damagedPreset ? "设置未保存"
        : wheel.enabled && wheel.rules.allowlist ? "仅指定应用" : nil
      HStack(spacing: 12) {
        StudioToggleRow("滚轮增强", state, isOn: Binding(
          get: { wheel.enhancementRequested },
          set: { enabled in
            if enabled {
              if wheel.trial.remaining > 0 { wheel.keepTrial() }
              else { model.say(wheel.start(trialOnly: false)) }
              refreshWheelAccess()
            } else { wheel.disableEnhancement() }
          }))
          .disabled(!wheel.enhancementRequested && (wheel.damagedPreset || !wheelAuthorized))
          .panelHint(wheel.trial.remaining > 0 ? "保留试滚设置" : wheel.enabled ? "恢复系统滚动" : "开启滚轮增强，触控板方向不变")
        @Bindable var settings = wheel
        Menu {
          Section("退出七巧后恢复默认") {
            Toggle("模拟触控板滚动（试验）", isOn: $settings.phaseTrial)
            Toggle("保留高精度滚轮的细微移动", isOn: $settings.precisionWheel)
          }
        } label: {
          Label("滚动兼容性", systemImage: "slider.horizontal.3")
        }.clayMenu().fixedSize().disabled(wheel.trial.remaining > 0)
        #if !QIQIAO_STORE
          LogiMouseEntry(wheel:wheel)
        #endif
      }.padding(.horizontal, 16).padding(.vertical, 12).workspaceSurface()
      .featureTarget(.mouseOptions)
      HStack(spacing: 10) { wheelRules }
      HStack(alignment: .top, spacing: 14) {
        WorkspaceGroup("滚动方向与手感", target: .scrolling) {
          wheelAxes
        }.frame(minWidth: 0, maxWidth: .infinity)
        WorkspaceGroup(wheel.trial.remaining > 0 ? "在这里试滚" : "滚动预览") {
          wheelTestArea
          if !wheel.enhancementRequested {
            HStack(spacing: 6) {
              if wheel.trial.remaining > 0 { wheelKeep }
              else if wheelAuthorized && !wheel.damagedPreset {
                Text("试滚结束后自动恢复").font(WorkspaceType.detail).foregroundStyle(Color.studioDetail)
                  .fixedSize(horizontal: false, vertical: true)
              }
              Spacer(minLength: 0)
              wheelStart
            }
          }
        }.frame(minWidth: 0, maxWidth: .infinity)
      }.fixedSize(horizontal: false, vertical: true)
      if !wheel.damagedPreset && (wheel.enabled || wheelAuthorized), !wheelHint(wheel).isEmpty {
        Text(wheelHint(wheel)).font(.callout).foregroundStyle(Color.studioDetail)
          .fixedSize(horizontal: false, vertical: true)
      }

    }
  }

  @ViewBuilder private var wheelAxes: some View {
    @Bindable var wheel = model.wheel
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("纵向").bold()
        Toggle("反向", isOn: $wheel.vertical).panelHint((wheel.vertical ? "关闭" : "开启") + "纵向反向滚动")
          .accessibilityLabel("纵向反向滚动")
        Toggle("平滑", isOn: $wheel.smoothY).panelHint((wheel.smoothY ? "关闭" : "开启") + "纵向平滑滚动")
          .accessibilityLabel("纵向平滑滚动")
      }
      HStack {
        Text("横向").bold()
        Toggle("反向", isOn: $wheel.horizontal).panelHint((wheel.horizontal ? "关闭" : "开启") + "横向反向滚动")
          .accessibilityLabel("横向反向滚动")
        Toggle("平滑", isOn: $wheel.smoothX).panelHint((wheel.smoothX ? "关闭" : "开启") + "横向平滑滚动")
          .accessibilityLabel("横向平滑滚动")
      }
      if wheel.smoothX || wheel.smoothY {
        wheelSpeed
        let feels = WheelFeel.allCases
        StudioScale(name: "平滑滚动手感", labels: feels.map(\.rawValue), index: Binding(
          get: { feels.firstIndex(of: wheel.feel) ?? 1 }, set: { wheel.feel = feels[$0] }))
          .panelHint("向左更轻柔，向右更跟手")
      }
      Spacer(minLength: 0)
      HStack {
        WheelTuningMenu(tuning: $wheel.tuning, feel: $wheel.feel, showsSpeed: false,
          restoreAutomatic: wheel.matchNotches ? nil : { wheel.matchNotches = true })
        Button(wheel.damagedPreset ? "恢复设置" : wheel.changedPreset ? "重试保存" : "恢复默认…") {
          wheel.presetMessage = ""
          wheel.editingPreset = true
        }.disabled(wheel.trial.remaining > 0)
      }
    }
  }

  private var wheelSpeed: some View {
    let wheel = model.wheel
    return HStack {
      Text("滚动速度")
      Slider(value: Binding(get: { Double(wheel.tuning.gain) },
        set: { value in
          let speed = Int((value / 5).rounded()) * 5
          if wheel.tuning.gain != speed { wheel.tuning.gain = speed }
        }), in: 50...250) { Text("滚动速度") }.labelsHidden()
        .accessibilityValue("\(wheel.tuning.gain)%")
      Button("\(wheel.tuning.gain)%") { wheel.tuning.gain = 100 }
        .monospacedDigit().frame(minWidth: 52).panelHint("恢复到 100%")
        .accessibilityLabel("恢复默认滚动速度")
    }
  }

  @ViewBuilder private var wheelTestArea: some View {
    GeometryReader { area in
      WheelSampleTape(width: area.size.width, height: area.size.height)
    }.frame(minHeight: 155)
  }

  private var wheelKeep: some View {
    Button("保留设置（\(model.wheel.trial.remaining) 秒）") {
      guard model.wheel.enabled, model.wheel.trial.remaining > 0 else { return }
      model.wheel.keepTrial()
      model.say(model.wheel.deviceProfiles.isEmpty
        ? "滚轮增强已开启" : "设备规则已启用，休眠或切换用户后需重新试滚")
    }.buttonStyle(ClayButton(primary: true))
  }

  @ViewBuilder private var wheelRules: some View {
    let wheel = model.wheel
    action("按应用设置") { wheel.showRules() }
      .disabled(wheel.trial.remaining > 0)
    action("按设备设置") {
      wheel.editingDevices = true
    }.disabled(wheel.enabled || wheel.damagedPreset)
      .help(wheel.enabled ? "请先恢复系统滚动，再编辑设备规则" : "按鼠标型号和连接方式设置滚轮")
    action("中键与侧键") {
      wheel.buttons.editing = true
    }.disabled(wheel.trial.remaining > 0)
    Text(wheel.buttons.damaged ? "按键配置异常" : wheel.buttons.enabled ? "按键规则已开启"
      : wheel.buttons.rules.isEmpty ? "未启用按键规则" : "按键规则已保存，需重新开启")
      .font(WorkspaceType.detail).foregroundStyle(Color.studioDetail)

  }

  @ViewBuilder private var wheelStart: some View {
    let wheel = model.wheel
    if !wheel.enabled && !wheelAuthorized && !wheel.damagedPreset {
      AccessibilitySettingsButton()
        .buttonStyle(ClayButton(primary: true))
        .accessibilityHint("查看辅助功能权限，返回后手动试滚以确认是否可用")
    } else {
      Button(wheel.enabled ? "恢复系统滚动" : "试滚 10 秒") {
        if wheel.enabled {
          wheel.disableEnhancement()
        } else {
          model.say(wheel.start())
          refreshWheelAccess()
        }
      }.buttonStyle(ClayButton(primary: wheel.trial.remaining == 0))
        .disabled(wheel.damagedPreset && !wheel.enabled)
    }
  }

  private func wheelHint(_ wheel: Wheel) -> String {
    if wheel.damagedPreset { return "已保存的设置无法读取，鼠标增强保持关闭。请点「恢复设置」。" }
    if wheel.waitingForMouseTool { return "其他鼠标增强工具退出后会自动恢复。关闭上方开关可取消。" }
    if let message = wheel.recovery { return message }
    if !wheel.enabled && !wheelAuthorized {
      if AppEnvironment.sandboxed { return "可先设置规则。请允许七巧使用辅助功能，再试滚确认是否生效。" }
      return "在辅助功能中允许七巧，找不到时点「＋」添加。授权后需手动试滚。"
    }
    if wheel.enabled && !wheel.deviceProfiles.isEmpty && wheel.trial.remaining == 0 {
      return "使用按设备设置的滚轮时，唤醒电脑后请重新试滚。"
    }
    if wheel.trial.remaining > 0 {
      return "离开面板或倒计时结束会恢复系统滚动。要继续使用，请点“保留设置”。"
    }
    if wheel.rules.allowlist {
      return wheel.enabled ? "其他应用使用系统滚动" : "开启后仅对列表内的前台应用生效"
    }
    return ""
  }
  private func confirmCollection(_ plan: BarCollectPlan) {
    let catalog = model.catalog
    guard model.tab == .bar, !model.settings, model.query.isEmpty else {
      catalog.collectionPlan = nil
      return
    }
    do {
      catalog.refreshBarAccessIfNeeded()
      var running: [pid_t: String] = [:]
      for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
        running[app.processIdentifier] = app.bundleIdentifier
      }
      let applied = try plan.apply(to: catalog) { running[$0.pid] == $0.bundle }
      guard applied else {
        model.say("应用列表或分组已变化，未移动。请刷新后重试")
        return
      }
      catalog.barQuery = ""
      catalog.reloadLayout(section: .ordinary)
      model.arrangeStatusItems()
      model.say("已移动 \(plan.rows.count) 个应用")
    } catch {
      model.say("分组容量不足或应用标识无效，原方案已保留")
    }
  }

}

struct ShelfContentSwitch: View {
  let model: Model
  let store: Retention
  @State private var confirm = false

  var body: some View {
    Toggle(
      "退出后保留暂存架里的文字、图片和链接",
      isOn: Binding(
        get: { store.includesContent },
        set: { value in
          if value {
            store.includeContent(value, model: model)
          } else {
            confirm = true
          }
        })
    )
    .disabled(store.busy || store.locked || model.busy)
    .help("同时在本机加密保存暂存架中已有和新增的文字、图片和链接")
    .accessibilityHint("在本机加密保存暂存架中的文字、图片和链接")
    .confirmationDialog(
      "关闭内容保存并移除已存档的文字、图片和链接？", isPresented: $confirm, titleVisibility: .visible
    ) {
      Button("从存档移除内容", role: .destructive) {
        store.includeContent(false, model: model)
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("仍会记住分组和文件位置。所有架中的文字、图片和链接可继续使用到退出七巧。")
    }
  }
}

struct StorageRecovery: View {
  let model: Model
  let store: Retention
  @State private var reload = false
  var body: some View {
    HStack {
      if store.busy { ProgressView().controlSize(.mini) }
      if store.conflict {
        Button("重新载入") { reload = true }.disabled(store.busy).help(store.error)
          .confirmationDialog(
            "重新载入" + store.kind.title + "？", isPresented: $reload, titleVisibility: .visible
          ) {
            Button("舍弃本次更改并载入", role: .destructive) { store.restore(model, replaceSession: true) }
            Button("取消", role: .cancel) {}
          } message: {
            Text(store.error + "。本次未保存的更改会丢失。如果存档已移除，列表将清空。原文件和系统剪贴板不变。")
          }
      } else if !store.error.isEmpty {
        Button("重试") { if store.locked { store.restore(model) } else { store.update(model) } }.help(
          store.error)
      }
    }
  }
}

extension Model {
  func openStartup() {
    reading.close()
    query = ""
    settings = true
    editingStartup = true
    editingUpdate = false
    catalog.preview.clear()
  }

  func openUpdate() {
    reading.close()
    query = ""
    settings = true
    editingStartup = false
    editingUpdate = true
    catalog.preview.clear()
  }
}
