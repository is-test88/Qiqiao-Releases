import AppKit
import SwiftUI

extension Model {
  var acceptsClipDrop: Bool {
    tab == .paste && !settings && query.isEmpty && !busy && editing == nil
      && !historyStorage.restoring && !historyStorage.locked
  }

  // A manual import is a single record. Never write the general pasteboard or start the watcher.
  @discardableResult
  func acceptClipDrop(_ board: NSPasteboard, onFailure: ((String) -> Void)? = nil) -> Bool {
    let reject = onFailure ?? say
    guard acceptsClipDrop else {
      reject("请先完成当前操作或检查存档状态")
      return false
    }
    let version = board.changeCount
    let scope = ClipRecordingScope.active
    guard let clip = Clip.read(board, source: "手动拖入", scope: scope) else {
      // Diagnose from advertised types only. Do not ask a rejected owner to
      // render another representation, or read a newer drag's contents.
      guard board.changeCount == version else {
        reject("拖入的内容已变化，请重新拖入")
        return false
      }
      let items = board.pasteboardItems ?? []
      if items.count > 64 {
        reject("一次最多添加 64 项，请分批拖入")
      } else if scope == .skipMarked, items.contains(where: {
        Clip.isMarkedPrivateOrTransient($0.types.map(\.rawValue))
      }) {
        reject("含有标为私密或临时的内容，本次没有添加")
      } else {
        reject("请检查内容格式和大小，单次最多 16 MiB")
      }
      return false
    }
    do { try ClipDrag.validate(clip, checkAccess: false) } catch {
      switch error {
      // A compressed spreadsheet can fit the history budget but exceed the
      // drag limit when expanded. Tell the user which part to change.
      case .limit: reject("内容超过 16 MiB，请分批拖入")
      case .inaccessible: reject("无法读取文件位置，请从访达重新拖入")
      case .unsupported: reject("有内容无法读取，未添加。试试拖入原文件或纯文本")
      case .protected: reject("含有受保护的内容，本次没有添加")
      case .expired: reject("内容已过期，请重新拖入")
      }
      return false
    }
    var next = history
    guard next.add(clip) else {
      reject("收藏已满，请先整理记录")
      return false
    }
    history = next
    say(historyStorage.enabled ? "已加入历史" : "已加入历史，退出即清空")
    return true
  }

  func dragWriters(_ clip: Clip, picker: PickerSession? = nil) -> [NSPasteboardItem] {
    if let picker {
      guard picker.model === self, picker.active, picker.draft == nil, picker.pendingUnpin == nil,
        picker.rows.contains(where: ClipVersion(clip).matches) else { return [] }
    } else if tab != .paste || !query.isEmpty || settings {
      say("记录已变化，请重新拖动")
      return []
    }
    guard !historyStorage.restoring,
      let live = history.entries.first(where: { $0.id == clip.id && $0.created == clip.created })
    else {
      say("记录已变化，请重新拖动")
      return []
    }
    let writers = ClipDrag.writers(for: live)
    if writers.isEmpty {
      do {
        try ClipDrag.validate(live)
        say("拖出失败，请重试")
      } catch { say(error.message) }
    }
    return writers
  }
}

struct ClipDropTarget: View {
  let model: Model
  var empty = false
  let imported: () -> Void
  @State private var hovering = false
  @State private var failure: String?
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.clayQuiet) private var quiet

  var body: some View {
    Group {
      if empty { landing } else { badge }
    }
    .overlay(Receiver(model: model, hovering: $hovering, imported: imported,
      onFailure: empty ? { failure = $0 } : nil))
    .accessibilityHint("仅添加本次拖入的内容")
  }

  private var landing: some View {
    let accepting = hovering && model.acceptsClipDrop
    let mode = model.recording ? "等待下一次复制" : "记录已暂停"
    return VStack(spacing: 12) {
      PaperIllustration(scene: accepting ? .bird : .house, unit: 10)
        .frame(height: 58)
        .animation(reduce || quiet ? nil : .snappy(duration: 0.32), value: accepting)
      Text(model.historyStorage.locked ? "请先恢复剪贴板存档" : accepting ? "松开即可加入历史" : mode)
        .font(.headline)
      if model.acceptsClipDrop {
        if !accepting, let failure {
          Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(Color.studioAccent)
        } else {
          Label(accepting ? "移出虚线框即可取消" : "把文字、图片或文件拖到这里",
            systemImage: "tray.and.arrow.down").foregroundStyle(Color.studioDetail)
        }
        Text((model.historyStorage.enabled ? "已开启本地保存" : "退出即清空") + " · " + recordingHint)
          .font(.caption).foregroundStyle(Color.studioDetail)
      }
    }
    .font(.callout).multilineTextAlignment(.center).padding(16)
    .onChange(of: model.recording) { failure = nil }
    .onChange(of: model.recordingScope) { failure = nil }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.studioAccent.opacity(accepting ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 14))
    .overlay {
      if accepting {
        RoundedRectangle(cornerRadius: 14).strokeBorder(Color.studioAccent, style: StrokeStyle(lineWidth: 1.5, dash: [6,4]))
      }
    }
  }

  private var recordingHint: String {
    if !model.recording {
      if let until = model.resumeTime { return "自动记录将在 " + until.formatted(date: .omitted, time: .shortened) + " 恢复" }
      return "手动拖入不会开启自动记录"
    }
    return model.recordingScope == .skipMarked
      ? "会跳过私密标记，但无法识别所有密码。复制敏感信息前请暂停。"
      : "会记录所有可读取内容，复制密码或验证码前请暂停。"
  }

  private var badge: some View {
    Label("拖入历史", systemImage: "tray.and.arrow.down")
      .font(.caption.bold()).fixedSize().padding(.horizontal, 8).frame(height: 22)
      .foregroundStyle(hovering ? .clayActionInk : Color.ink)
      .background(hovering ? Color.honey : Color.cream, in: Capsule())
      .overlay(Capsule().strokeBorder(Color.shadowClay.opacity(0.3)))
      .help("拖到这里添加文字、链接、图片或文件位置。不会开启自动记录")
  }

  private struct Receiver: NSViewRepresentable {
    let model: Model
    @Binding var hovering: Bool
    let imported: () -> Void
    let onFailure: ((String) -> Void)?

    func makeNSView(context: Context) -> Destination {
      let view = Destination()
      view.registerForDraggedTypes(Clip.supported)
      return view
    }
    func updateNSView(_ view: Destination, context: Context) {
      view.model = model
      view.highlight = { hovering = $0 }
      view.imported = imported
      view.onFailure = onFailure
    }
  }

  private final class Destination: NSView {
    weak var model: Model?
    var highlight: ((Bool) -> Void)?
    var imported: (() -> Void)?
    var onFailure: ((String) -> Void)?
    private func accepts(_ sender: NSDraggingInfo) -> Bool {
      model?.acceptsClipDrop == true && sender.draggingSource == nil
        && sender.draggingSourceOperationMask.contains(.copy)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      let allowed = accepts(sender)
      highlight?(allowed)
      return allowed ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { highlight?(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { highlight?(false) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      highlight?(false)
      guard accepts(sender), model?.acceptClipDrop(sender.draggingPasteboard, onFailure: onFailure) == true else {
        return false
      }
      imported?()
      return true
    }
  }
}

struct ClipDragHandle: NSViewRepresentable {
  let model: Model
  let item: Clip
  var picker: PickerSession?
  func makeNSView(context: Context) -> Handle {
    let view = Handle()
    view.toolTip = "按原格式拖出，不更改剪贴板"
    return view
  }
  func updateNSView(_ view: Handle, context: Context) {
    // A pending search can retain the card for layout only. An AppKit drag
    // that began before the query changed must not export its old payload.
    guard context.environment.isEnabled else {
      view.origin = nil
      view.clip = nil
      return
    }
    if view.clip?.id != item.id || view.clip?.created != item.created { view.origin = nil }
    view.model = model
    view.clip = item
    view.picker = picker
  }
  final class Handle: NSView, NSDraggingSource {
    weak var model: Model?
    weak var picker: PickerSession?
    var clip: Clip?
    var origin: CGPoint?
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { origin = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { origin = nil }
    override func mouseDragged(with event: NSEvent) {
      guard let start = origin, let model, let clip else { return }
      let p = event.locationInWindow
      guard hypot(start.x - p.x, start.y - p.y) >= 3 else { return }
      origin = nil
      let writers = model.dragWriters(clip, picker: picker)
      guard !writers.isEmpty,
        let icon = NSImage(systemSymbolName: "doc.on.doc.fill", accessibilityDescription: "拖出记录")
      else { return }
      let center = convert(p, from: nil)
      let items = writers.map { writer in
        let entry = NSDraggingItem(pasteboardWriter: writer)
        entry.setDraggingFrame(
          NSRect(x: center.x - 12, y: center.y - 12, width: 24, height: 24), contents: icon)
        return entry
      }
      picker?.dragging = ClipVersion(clip)
      let session = beginDraggingSession(with: items, event: event, source: self)
      session.draggingFormation = .stack
    }
    func draggingSession(
      _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
      context == .outsideApplication || picker?.dragging != nil ? .copy : []
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
      operation: NSDragOperation) {
      picker?.dragging = nil
    }
  }
}

#if PREVIEW_FIXTURES
  extension ClipDropTarget {
    // Check the actual composed NSHostingView, including parent SwiftUI gestures.
    static func verifyTargets(in root: NSView, expected: Set<UUID>, expectedDestinations: Int = 1) -> Bool {
      var handles = Set<UUID>()
      var destinations = 0
      @MainActor func visit(_ view: NSView) {
        if view is Destination || view is ClipDragHandle.Handle {
          let p = view.convert(
            NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: root.superview)
          guard root.hitTest(p) === view else { return }
          if view is Destination {
            if Set(Clip.supported).isSubset(of: Set(view.registeredDraggedTypes)) {
              destinations += 1
            }
          } else if let id = (view as? ClipDragHandle.Handle)?.clip?.id {
            handles.insert(id)
          }
        }
        for child in view.subviews { visit(child) }
      }
      visit(root)
      print("transfer hit handles=\(handles.count) expectedIDs=\(handles == expected) destinations=\(destinations)")
      return handles == expected && destinations == expectedDestinations
    }
  }
#endif
