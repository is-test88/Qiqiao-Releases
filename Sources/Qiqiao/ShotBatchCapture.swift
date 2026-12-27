import AppKit
import UniformTypeIdentifiers

extension Model {
  func openShotBatch() {
    guard !busy, !revealEditor() else { return }
    if let batch = shotBatch {
      batch.showReview()
    } else {
      let batch = ShotBatch(self)
      shotBatch = batch
      batch.more()
    }
  }

  /// Only an explicit, active collection intercepts the ordinary region shortcut.
  /// No pasteboard access (including reads), post-copy feedback or editor hop.
  func captureNext(_ batch: ShotBatch, menuStill: MenuStill? = nil) {
    guard shotBatch === batch, !busy, !revealEditor(), !batch.delivering else { return }
    let ticket: ShotBatch.Ticket
    do { ticket = try batch.begin() }
    catch {
      batch.interrupt(error as? ShotBatch.Failure ?? .busy)
      batch.showCounter()
      return
    }
    batch.windows.hideAll()
    if batch.pending == nil, !requestShotAccess() {
      batch.interrupt(.permission)
      batch.showCounter()
      return
    }
    busy = true
    reclaimAfterCapture = true
    shotResult.close()
    hideForShot(false)
    restoreAfterShot = nil
    let options = shotOptions
    let previous = lastShot
    shotTask = Task { [batch] in
      var cancelledSelection = false
      defer {
        shotTask = nil
        busy = false
        if self.shotBatch === batch {
          batch.showCounter(afterCancel: cancelledSelection && !Task.isCancelled)
        }
      }
      do {
        if let pending = batch.pending {
          try await batch.receive(pending, ticket: ticket)
          return
        }
        let output = try await Capture.take(.area, previous: previous, options: options,
                                            menuStill: menuStill, collecting: true)
        try Task.checkCancellation()
        guard case let .image(image, area, action, history, tool) = output else { throw ShotError.invalid }
        if let area { lastShot = area }
        if action == .annotate {
          batch.edit(ticket)
          edit(image, area: area, options: options, history: history, tool: tool,
               collect: { [weak batch = batch] png in
                 guard let batch else { throw CancellationError() }
                 try await batch.collectEdited(png)
               })
        } else {
          guard action == .copy else { throw ShotError.invalid }
          let png = try await Flatten.png(image, marks: history.marks, storage: .delivery)
          try await batch.receive(png, ticket: ticket)
        }
      } catch is CancellationError {
        cancelledSelection = true
        batch.cancelSelection(ticket)
      } catch {
        guard batch.phase != .interrupted else { return }
        if !CGPreflightScreenCaptureAccess() {
          batch.interrupt(.permission)
        } else {
          batch.interrupt(.invalid, detail: (error as? ShotError)?.rawValue ?? "本张未收下，请重新截图。")
        }
      }
    }
  }
}

extension ShotBatch {
  func more() {
    guard let model, model.shotBatch === self, !model.busy, !delivering else { return }
    if issue == .changed {
      do { try recoverPage() }
      catch { message = error.localizedDescription; return }
    }
    model.captureNext(self)
  }

  func showCounter(afterCancel: Bool = false) {
    guard model?.shotBatch === self, !suspended else { return }
    switch phase {
    case .ready: windows.counter(self, afterCancel: afterCancel)
    case .interrupted: windows.recovery(self)
    default: break
    }
  }

  func showReview() {
    guard model?.shotBatch === self else { return }
    suspended = false
    if delivering {
      // Reuse the progress view and its running task after sleep.
      windows.panel?.makeKeyAndOrderFront(nil)
      return
    }
    if pending != nil || (issue != nil && !hasWork) {
      resumeRecovery()
      windows.recovery(self)
    } else if !hasWork {
      shutdown()
    } else {
      if phase != .reviewing { review() }
      if phase == .reviewing { windows.review(self) }
    }
  }

  func startNew(confirm: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) {
    guard let model, model.shotBatch === self, !model.terminationPending, !delivering,
      phase == .reviewing, count > 0, windows.panel?.attachedSheet == nil else { return }
    if let problem = availability(in: model) {
      interrupt(problem)
      showCounter()
      return
    }
    guard model.deck.pages.count < ShelfDeck.maxPages else { message = Failure.full.rawValue; return }
    let removed = removedShots
    if !removed.isEmpty {
      let retained = files
      let alert = NSAlert()
      alert.messageText = "新建一批截图？"
      alert.informativeText = "暂存架会保留当前 \(count) 张。已移除的 \(removed.count) 张将无法恢复。"
      alert.addButton(withTitle: "取消")
      alert.addButton(withTitle: "新建一批").hasDestructiveAction = true
      guard confirm(alert) == .alertSecondButtonReturn else { return }
      // runModal processes notifications, including displaced shelves and quit.
      guard model.shotBatch === self, !model.terminationPending, !delivering,
        phase == .reviewing, retained == files, removed == removedShots else { return }
      if let problem = availability(in: model) { message = problem.rawValue; return }
      guard model.deck.pages.count < ShelfDeck.maxPages else { message = Failure.full.rawValue; return }
    }
    shutdown()
    model.openShotBatch()
  }

  func clear() {
    guard !delivering, phase == .reviewing else { return }
    let alert = NSAlert()
    alert.messageText = "清空本批并结束连续截图？"
    alert.informativeText = "将移除本批临时截图及撤销记录。已导出的文件和其他暂存资料会保留。"
    alert.addButton(withTitle: "取消")
    alert.addButton(withTitle: "清空并结束").hasDestructiveAction = true
    if alert.runModal() == .alertSecondButtonReturn, !delivering, phase == .reviewing {
      shutdown(discard: true)
    }
  }

  func fallback() {
    guard let model, pending == nil, phase == .interrupted else { return }
    dismiss()
    model.capture(.area)
  }

  func copyPending() {
    guard let pending, !delivering else { return }
    switch ShotClipboard(.general).commit(pending) {
    case .copied: message = "已复制本张。可重试加入或放弃本张。"
    case .failed, .changed: message = "未能复制，请重试或另存。"
    }
  }

  func savePending() {
    guard let pending, !delivering else { return }
    let panel = NSSavePanel()
    panel.level = .modalPanel
    panel.allowedContentTypes = [.png]
    panel.nameFieldStringValue = "七巧截图.png"
    guard panel.runModal() == .OK, let url = panel.url,
      EditorExport.accepts(url, format: .png) else { return }
    guard let destination = try? ShotSaveDestination(url) else {
      message = "保存位置不可用，本张仍在。请重新选择。"
      return
    }
    delivering = true
    Task {
      defer { delivering = false }
      do {
        try await destination.write(pending)
        message = "本张已保存。可重试加入或放弃本张。"
      } catch {
        ShotSaveDestination.offerRecovery(error)
        message = "保存失败，本张仍在。请选择其他位置。"
      }
    }
  }
}
