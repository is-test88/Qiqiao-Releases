import SwiftUI

struct ShelfShareReceipt: Identifiable {
  let id = UUID()
  let time = Date()
  let page: UUID
  let channel: String
  let count: Int
  let message: String
}

struct ShelfReceiptMenu: View {
  let model: Model
  var body: some View {
    Menu("本次分享记录") {
      ForEach(model.shareReceipts) { row in
        Text("\(row.time.formatted(date: .omitted, time: .standard)) 通过\(row.channel)分享 \(row.count) 项")
        Text(row.message)
        Divider()
      }
      Button("清除本机记录，不撤回分享") { model.shareReceipts.removeAll() }
    }
  }
}

// Freeze the requested order and retain security scopes across system UI and callbacks.
struct ShelfDestination: Sendable {
  let files: [URL]
  let names: ShelfFileNames
  private let scopes: [ShelfAccess]
  private let identities: [ShelfFileIdentity]

  init?(_ files: [URL], shelf: Shelf) {
    guard !files.isEmpty, Set(files).isSubset(of: shelf.urls),
      files.allSatisfy({ $0.isFileURL && !shelf.missing.contains($0) })
    else { return nil }
    self.files = files
    names = ShelfFileNames(files, accesses: shelf.accesses)
    scopes = files.compactMap { shelf.accesses[$0] }
    identities = files.compactMap(ShelfFileIdentity.init)
  }

  func readable() -> Bool {
    identities.count == files.count && scopes.allSatisfy(\.captureUnchanged)
      && zip(files, identities).allSatisfy { ShelfFileIdentity($0) == $1 }
  }

  func stillAvailable(in shelf: Shelf) -> Bool {
    Set(files).isSubset(of: shelf.urls) && shelf.missing.isDisjoint(with: files) && readable()
  }

  @MainActor func isCurrent(in model: Model, revision: UUID) -> Bool {
    revision == model.shelfSelectionRevision && stillAvailable(in: model.shelf)
  }

  func applications(using handlers: (URL) -> [URL]) -> [URL] {
    var seen = Set<URL>()
    var common = handlers(files[0]).filter { seen.insert($0).inserted }
    for file in files.dropFirst() {
      if common.isEmpty { break }
      let options = Set(handlers(file))
      common.removeAll { !options.contains($0) }
    }
    return common
  }
}

enum ShelfShare: String, CaseIterable {
  case airDrop = "隔空投送 AirDrop"
  case mail = "邮件"
  case messages = "信息"

  var service: NSSharingService.Name {
    switch self {
    case .airDrop: .sendViaAirDrop
    case .mail: .composeEmail
    case .messages: .composeMessage
    }
  }
}

extension Model {
  private func destination(_ files: [URL]) -> ShelfDestination? {
    guard let batch = ShelfDestination(files, shelf: shelf), batch.readable() else {
      say("文件已移出或无法读取，请重新选择或右键重新定位")
      return nil
    }
    return batch
  }

  func revealFiles(_ files: [URL]) {
    guard let batch = destination(files) else { return }
    withExtendedLifetime(batch) { NSWorkspace.shared.activateFileViewerSelecting(batch.files) }
  }

  func openFilesWith(_ request: ShelfMenuRequest, pending: Bool) {
    guard request.validate(in: self, pending: pending), let batch = destination(request.files) else { return }
    let workspace = NSWorkspace.shared
    let applications = batch.applications { workspace.urlsForApplications(toOpen: $0) }
    guard !applications.isEmpty else {
      say("没有能打开全部所选项目的应用，请分开选择或在访达显示")
      return
    }
    let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
    picker.autoenablesItems = false
    let names = applications.map { FileManager.default.displayName(atPath: $0.path) }
    let counts = Dictionary(grouping: names, by: { $0 })
    for (url, name) in zip(applications, names) {
      let title = counts[name]?.count == 1 ? name : name + "（" + url.path + "）"
      let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      item.toolTip = url.path
      item.image = workspace.icon(forFile: url.path)
      item.image?.size = NSSize(width: 16, height: 16)
      picker.menu?.addItem(item)
    }
    picker.selectItem(at: 0)
    let alert = NSAlert()
    alert.messageText = "选择打开方式"
    alert.informativeText = "打开 \(batch.files.count) 项，仅本次使用所选应用。"
    alert.accessoryView = picker
    alert.addButton(withTitle: "打开")
    alert.addButton(withTitle: "取消")
    alert.window.level = .floating
    guard alert.runModal() == .alertFirstButtonReturn,
      applications.indices.contains(picker.indexOfSelectedItem)
    else { return }
    let app = applications[picker.indexOfSelectedItem]
    Task {
      // The modal picker can pump the run loop. Keep the original batch, even
      // if a different file becomes readable at exactly the same URL.
      defer { withExtendedLifetime(batch) {} }
      guard request.validate(batch, in: self) else { return }
      do {
        _ = try await workspace.open(batch.files, withApplicationAt: app, configuration: .init())
      } catch {
        say("无法用这个应用打开，请换一个应用或在访达显示")
      }
    }
  }

  func chooseSharingService(_ files: [URL], pageID: UUID, revision: UUID,
    request: ShelfMenuRequest? = nil, feedback: @MainActor (String) -> Void
  ) {
    func source() -> Shelf? {
      guard shelfSharing == nil, acceptsShelfFiles, !shelfActionRunner.busy, !shelfTrash.busy,
        deck.fileRevision == revision, let page = deck.pages.first(where: { $0.id == pageID }),
        request?.validate(in: self, pending: false) != false else { return nil }
      return page.shelf
    }
    guard let shelf = source(), let batch = ShelfDestination(files, shelf: shelf), batch.readable()
    else { feedback("暂存架已变化或正在处理，请重新选择"); return }
    // Revalidate the frozen batch after choosing an extension and before performing it.
    // The standard share item dispatches immediately and has no veto at that point.
    let services = NSSharingService.sharingServices(forItems: files).filter { $0.canPerform(withItems: files) }
    guard !services.isEmpty else { feedback("系统没有适用于所选项目的分享服务"); return }
    let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
    picker.autoenablesItems = false
    for service in services {
      let item = NSMenuItem(title: service.title, action: nil, keyEquivalent: "")
      item.image = service.image
      picker.menu?.addItem(item)
    }
    picker.selectItem(at: 0)
    let subject = NSTextField(string: "")
    subject.placeholderString = "主题（可选，仅部分服务支持）"
    let accessory = NSStackView(views: [picker, subject])
    accessory.orientation = .vertical
    accessory.alignment = .leading
    accessory.frame = NSRect(x: 0, y: 0, width: 300, height: 64)
    subject.widthAnchor.constraint(equalToConstant: 300).isActive = true
    let alert = NSAlert()
    alert.messageText = "通过系统服务分享 \(files.count) 项"
    alert.informativeText = "所选服务可能直接发送文件。请核对服务与接收方。"
    alert.accessoryView = accessory
    alert.addButton(withTitle: "继续分享")
    alert.addButton(withTitle: "取消")
    alert.window.level = .floating
    guard alert.runModal() == .alertFirstButtonReturn, services.indices.contains(picker.indexOfSelectedItem)
    else { feedback("已取消分享"); return }
    let service = services[picker.indexOfSelectedItem]
    guard service.canPerform(withItems: files), let current = source(), batch.stillAvailable(in: current)
    else { feedback("文件或服务已变化，请重新选择"); return }
    let title = String(subject.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
    service.subject = title.isEmpty ? nil : title
    let session = ShelfSharing(batch, channel: service.title, service: service, model: self, page: pageID)
    shelfSharing = session
    service.delegate = session
    service.perform(withItems: files)
  }

  func shareFiles(
    _ request: ShelfMenuRequest, via channel: ShelfShare, pending: Bool,
    lookup: (NSSharingService.Name) -> NSSharingService? = { NSSharingService(named: $0) },
    perform: (NSSharingService, [URL]) -> Void = { $0.perform(withItems: $1) }
  ) {
    guard shelfSharing == nil else {
      say("请先完成或取消当前分享")
      return
    }
    guard request.validate(in: self, pending: pending), let batch = destination(request.files) else { return }
    guard let service = lookup(channel.service), service.canPerform(withItems: batch.files) else {
      say(channel.rawValue + "不可用，请检查系统设置或在访达中分享")
      return
    }
    // Service discovery can pump AppKit events. Check the original request again.
    guard shelfSharing == nil, request.validate(batch, in: self) else { return }
    let session = ShelfSharing(batch, channel: channel.rawValue, service: service, model: self)
    shelfSharing = session
    service.delegate = session
    perform(service, batch.files)
  }
}

// NSSharingService.delegate is weak. Keep the session alive even if the shelf view closes.
@MainActor final class ShelfSharing: NSObject, NSSharingServiceDelegate {
  private let batch: ShelfDestination
  private let channel: String
  private let page: UUID
  private let service: NSSharingService
  private weak var model: Model?

  var progress: String { "正在通过" + channel + "分享 \(batch.files.count) 项" }

  fileprivate init(_ batch: ShelfDestination, channel: String, service: NSSharingService, model: Model,
    page: UUID? = nil
  ) {
    self.page = page ?? model.deck.selected
    self.batch = batch
    self.channel = channel
    self.service = service
    self.model = model
  }

  func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
    finish(sharingService, channel + "已完成分享操作，请检查是否送达")
  }

  func sharingService(
    _ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error
  ) {
    finish(sharingService, (error as? CocoaError)?.code == .userCancelled
      ? "已取消分享" : "分享未完成，请检查服务或在访达中重试")
  }

  private func finish(_ sender: NSSharingService, _ message: String) {
    guard sender === service, let model, model.shelfSharing === self else { return }
    service.delegate = nil
    model.shelfSharing = nil
    model.shareReceipts = Array(([ShelfShareReceipt(page: page, channel: channel, count: batch.files.count,
      message: message)] + model.shareReceipts).prefix(10))
    model.say(message)
  }
}
