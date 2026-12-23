import UniformTypeIdentifiers
import SwiftUI

enum ShelfPlacement {
  static let size = CGSize(width: 188, height: 142)

  static func fit(_ origin: CGPoint, in bounds: CGRect) -> CGRect {
    let x = max(bounds.minX, min(origin.x, bounds.maxX - size.width))
    let y = max(bounds.minY, min(origin.y, bounds.maxY - size.height))
    return CGRect(origin: CGPoint(x: x, y: y), size: size)
  }

  static func nearby(_ point: CGPoint, in bounds: CGRect, avoiding others: [CGRect]) -> CGRect {
    landing(point, in: bounds, avoiding: others)
      ?? fit(CGPoint(x: point.x + 32, y: point.y - size.height / 2), in: bounds)
  }

  static func landing(_ point: CGPoint, in bounds: CGRect, avoiding others: [CGRect]) -> CGRect? {
    guard bounds.width >= size.width, bounds.height >= size.height else { return nil }
    let gap: CGFloat = 32
    let cursor = CGRect(x: point.x - gap, y: point.y - gap, width: gap * 2, height: gap * 2)
    let corners = [bounds.minX, bounds.maxX - 24].flatMap { x in
      [bounds.minY, bounds.maxY - 24].map { CGRect(x: x, y: $0, width: 24, height: 24) }
    }
    let obstacles = others + corners + [cursor]
    let x = point.x - size.width / 2
    let y = point.y - size.height / 2
    // Consider positions on either side of occupied windows, including the
    // top and bottom of the pointer when horizontal space is constrained.
    var xs = [x, cursor.maxX, cursor.minX - size.width]
    var ys = [y, cursor.maxY, cursor.minY - size.height]
    for frame in others where bounds.intersects(frame) {
      xs += [frame.maxX + 10, frame.minX - size.width - 10]
      ys += [frame.maxY + 10, frame.minY - size.height - 10]
    }
    var best: CGRect?
    var distance = CGFloat.infinity
    for left in xs {
      for bottom in ys {
        let frame = fit(CGPoint(x: left, y: bottom), in: bounds)
        let d = hypot(frame.midX - point.x, frame.midY - point.y)
        guard d < distance, !obstacles.contains(where: { !$0.intersection(frame).isEmpty }) else {
          continue
        }
        best = frame
        distance = d
      }
    }
    return best
  }
}

// A drag can outlive its panel. Keep a completed offer closed until the
// monitor ends that drag, even if more drag events arrive before mouse-up.
enum ShelfOffer: Equatable {
  case idle
  case pending(UUID, original: CGRect?)
  case finished

  enum Cleanup: Equatable {
    case remove(UUID)
    case restore(UUID, CGRect)
  }

  mutating func begin(_ id: UUID, original: CGRect?) -> Bool {
    guard self == .idle else { return false }
    self = .pending(id, original: original)
    return true
  }

  mutating func finish(_ id: UUID) {
    if case .pending(id, _) = self { self = .finished }
  }

  mutating func cancel() -> Cleanup? {
    defer { self = .idle }
    guard case .pending(let id, let frame) = self else { return nil }
    if let frame { return .restore(id, frame) }
    return .remove(id)
  }
}

@MainActor @Observable final class ShelfHover {
  var active = false
  var incomingFiles = 0
  var contentOnly = false
  var armed = false
  var action: ShelfAction?
  // One transient message per panel. A successful retry must replace a refusal
  // immediately, and neither receipt may resurface when the other expires.
  private(set) var feedback = ""
  private(set) var reset: Task<Void, Never>?
  func clearFeedback() {
    reset?.cancel()
    reset = nil
    feedback = ""
  }
  func sent(_ text: String) {
    show(text, for: .seconds(2))
  }
  func report(_ text: String) {
    show(text, for: .seconds(3))
  }
  private func show(_ text: String, for duration: Duration) {
    feedback = text
    reset?.cancel()
    reset = Task { [weak self] in
      try? await Task.sleep(for: duration)
      if !Task.isCancelled { self?.feedback = "" }
    }
  }
}

enum ShelfActionStrip {
  static let button = CGSize(width: 36, height: 28)
  static let gap: CGFloat = 10
  static let inset: CGFloat = 9

  static func width(_ count: Int) -> CGFloat { count <= 3 ? button.width : min(34, (164 - CGFloat(count - 1) * 3) / CGFloat(count)) }
  static func spacing(_ count: Int) -> CGFloat { count <= 3 ? gap : 3 }

  // Receiver coordinates start at the lower left. Match the actual rounded icons,
  // including the empty space between them, rather than dividing the entire strip.
  static func hit(_ point: CGPoint, in favorites: [ShelfAction]) -> ShelfAction? {
    let button = CGSize(width: width(favorites.count), height: Self.button.height)
    let gap = spacing(favorites.count)
    let stride = button.width + gap
    let left = (ShelfPlacement.size.width - CGFloat(favorites.count) * stride + gap) / 2
    for (index, action) in favorites.enumerated() {
      let rect = CGRect(origin: CGPoint(x: left + CGFloat(index) * stride, y: inset), size: button)
      if RoundedRectangle(cornerRadius: 11, style: .continuous).path(in: rect).contains(point) { return action }
    }
    return nil
  }
}

struct FloatingShelfCard: View {
  let model: Model
  let id: UUID
  let hover: ShelfHover
  let expand: () -> Void
  let hide: () -> Void
  var retraction: ShelfRetraction? = nil
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View { panelContent.panelHintLayer() }

  @ViewBuilder private var panelContent: some View {
    if let page = model.deck.pages.first(where: { $0.id == id }) {
      let files = page.shelf.chosen([])
      let tint = ClipBoard.Tint.allCases[page.color].color
      let progress = (model.contentPage ?? model.deck.selected) == id ? model.promiseProgress : nil
      let favorites = hover.active && !hover.contentOnly && progress == nil ? model.shelfActions.favorites : []
      let temporary = files.contains { page.shelf.accesses[$0]?.isPromised == true }
      let showWarning = temporary && !hover.active && progress == nil
      let compact = showWarning || !favorites.isEmpty
      let dropLabel = hover.incomingFiles > 1 ? "松手暂存 \(hover.incomingFiles) 项" : "松手加入此架"
      let drag: ShelfDrag.Callback = { began, operation in
        retraction?.drag(began, operation)
        if began {
          hover.clearFeedback()
        } else if operation == .copy {
          hover.sent("已送出 \(files.count) 项")
        } else if operation.isEmpty {
          hover.report("未送出，可重试")
        }
      }
      VStack(spacing: 4) {
        HStack(spacing: 6) {
          HStack(spacing: 6) {
            let status = !hover.active && !files.isEmpty && !hover.feedback.isEmpty
            Text(status ? hover.feedback : page.name).font(.system(size: 13, weight: .semibold))
              .lineLimit(1).truncationMode(.middle).help(status ? hover.feedback : page.name)
            Spacer(minLength: 0)
            if !page.shelf.urls.isEmpty {
              Text("\(page.shelf.urls.count) 项").font(.caption.monospacedDigit()).foregroundStyle(Color.studioDetail)
            }
          }
          .frame(height: 22).contentShape(Rectangle())
          .gesture(WindowDragGesture()).panelHint("拖动标题移动浮窗")
          Button { model.deck.togglePin(id) } label: {
            Image(systemName: page.pinned ? "pin.fill" : "pin")
              .foregroundStyle(page.pinned ? Color.studioAccent : Color.secondary)
              .frame(width: 21, height: 21).contentShape(Rectangle())
          }.buttonStyle(.plain).disabled(!model.acceptsShelfFiles)
            .accessibilityLabel(page.pinned ? "取消固定" : "固定浮窗")
            .panelHint(page.pinned ? "取消固定" : "固定浮窗，拖空后仍显示")
          Button(action: hide) {
            Image(systemName: "minus").font(.system(size: 10, weight: .bold))
              .frame(width: 21, height: 21).background(.primary.opacity(0.07), in: Circle())
          }.buttonStyle(.plain).accessibilityLabel("收起浮窗，保留暂存架").panelHint("收起浮窗，保留暂存架")
        }
        Button(action: expand) {
          ShelfFan(urls: Array(page.shelf.urls.suffix(3)), accesses: page.shelf.accesses, tint: tint, receiving: hover.active)
            .frame(maxWidth: .infinity).frame(height: compact ? 44 : 66).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("展开暂存架，\(page.shelf.urls.count) 项").panelHint("展开暂存架，\(page.shelf.urls.count) 项")
        .overlay {
          if !files.isEmpty && !hover.active && progress == nil {
            ShelfDrag(model: model, origin: id, urls: files, accesses: page.shelf.accesses, onClick: { expand() },
              onDrag: drag)
              .accessibilityHidden(true)
          }
        }
        .help(files.prefix(4).map(\.lastPathComponent).joined(separator: "\n") + (files.count > 4 ? "\n共 \(files.count) 项" : ""))
        .accessibilityHint("点按展开，拖动中间纸叠可拖出可用文件")
        if showWarning {
          Text("临时文件仅本次可用，需导出")
            .font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.85)
            .panelHint("展开后选择「操作」中的「复制到…」，或拖到访达保存副本")
        }
        if let progress {
          ShelfPromiseStatus(model: model, received: progress)
        } else if !favorites.isEmpty {
          let selected = hover.armed ? hover.action : nil
          Text(selected.map { "松手" + $0.title } ?? (hover.armed ? dropLabel : "停留选动作 · " + dropLabel))
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .lineLimit(1).frame(height: 18)
          HStack(spacing: ShelfActionStrip.spacing(favorites.count)) {
            ForEach(favorites) { action in
              Image(systemName: model.shelfActions.symbol(action))
                .font(.system(size: 14, weight: .semibold))
                .frame(width: ShelfActionStrip.width(favorites.count), height: ShelfActionStrip.button.height)
                .foregroundStyle(action == selected ? Color.white : Color.primary)
                .background(action == selected ? Color.studioAction : Color.primary.opacity(0.065),
                  in: RoundedRectangle(cornerRadius: 7))
                .opacity(hover.armed ? 1 : 0.78)
                .accessibilityLabel(action.title).panelHint("拖到这里" + action.title)
                .accessibilityAddTraits(action == selected ? .isSelected : [])
            }
          }.environment(\.clayQuiet, true).allowsHitTesting(false)
        } else if hover.active || files.isEmpty {
          Text(
            hover.active
              ? dropLabel
              : !hover.feedback.isEmpty
                ? hover.feedback : page.shelf.urls.isEmpty ? "拖到这里暂存" : "展开后重新定位"
          )
          .font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8).help(hover.feedback)
          .frame(height: 28)
        } else {
          HStack(spacing: 6) {
            Button(ShelfBrowser.imageBatch(files) ? "处理图片" : "展开", action: expand).buttonStyle(PanelAction())
            Menu {
              ForEach([ShelfAction.preview, .copy, .paths, .reveal, .duplicate, .zip]) { action in
                Button {
                  guard model.deck.pages.first(where: { $0.id == id })?.shelf.chosen([]) == files else {
                    hover.report("架内文件已变化，请重选")
                    return
                  }
                  model.runShelfAction(action, urls: files, pageID: id) { [weak feedback = hover] in feedback?.report($0) }
                } label: { Label(action.title, systemImage: action.symbol) }
              }
            } label: { Image(systemName: "ellipsis.circle") }
              .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 23)
              .panelHint("操作当前架的全部可用文件").accessibilityLabel("暂存架文件操作")
              .disabled(!model.acceptsShelfFiles || files.isEmpty)
            Label("拖出 \(files.count)", systemImage: "hand.draw")
              .font(.caption.bold()).padding(.horizontal, 9).frame(height: 26)
              .foregroundStyle(Color.studioAccent).background(Color.studioAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 7)).overlay {
                ShelfDrag(model: model, origin: id, urls: files, accesses: page.shelf.accesses, onDrag: drag)
              }
          }.frame(height: ShelfActionStrip.button.height)
        }
      }.padding(.horizontal, 12).frame(
        width: ShelfPlacement.size.width, height: ShelfPlacement.size.height
      )
      .foregroundStyle(.primary)
      .tint(Color.studioAccent)
      // Tint the receiving surface without dimming the title and drop targets.
      .background(tint.opacity(hover.active ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
      .menuBarGlass(radius: 22)
      .overlay {
        if hover.active {
          RoundedRectangle(cornerRadius: 22, style: .continuous)
            .strokeBorder(tint, lineWidth: 2)
            .allowsHitTesting(false)
        }
      }
      .onHover { retraction?.pointer($0) }
      .environment(\.clayQuiet, reduce || model.reduced)
    }
  }
}

@MainActor final class FloatingShelfReceiver: NSView {
  var expandedView: NSView?
  let hover = ShelfHover()
  let retraction = ShelfRetraction()
  weak var model: Model?
  var onAccepted: (() -> Void)?
  var rejection: Task<Void, Never>?
  let id: UUID
  init(_ model: Model, id: UUID) {
    self.id = id
    self.model = model
    super.init(frame: CGRect(origin: .zero, size: ShelfPlacement.size))
    registerForDraggedTypes(ShelfContentBoard.types)
  }
  required init?(coder: NSCoder) { nil }
  override var mouseDownCanMoveWindow: Bool { true }
  typealias ActionRunner = @MainActor (ShelfAction, [URL], @escaping @MainActor (String) -> Void) -> Bool
  var actionRunner: ActionRunner?

  private struct Offer {
    let sequence: Int
    let board: NSPasteboard.Name
    let version: Int
    let source: ObjectIdentifier?
    let model: ObjectIdentifier
    let window: ObjectIdentifier
    let kind: ShelfContentBoard.Kind
    let favorites: [ShelfAction]
  }
  private var offer: Offer?

  private func eligible(_ sender: NSDraggingInfo) -> Bool {
    guard let model, let window, model.acceptsShelfFiles, model.promiseProgress == nil,
      model.deck.pages.contains(where: { $0.id == id }),
      sender.draggingSourceOperationMask.contains(.copy),
      (sender.draggingSource as? NSView)?.window !== window,
      sender.draggingDestinationWindow == nil || sender.draggingDestinationWindow === window
    else { return false }
    return true
  }

  private func matches(_ sender: NSDraggingInfo, _ current: Offer) -> Bool {
    guard eligible(sender), let model, let window else { return false }
    return sender.draggingSequenceNumber == current.sequence
      && sender.draggingPasteboard.name == current.board
      && sender.draggingPasteboard.changeCount == current.version
      && sender.draggingSource.map { ObjectIdentifier($0 as AnyObject) } == current.source
      && ObjectIdentifier(model) == current.model && ObjectIdentifier(window) == current.window
      && (current.kind != .files || (expandedView == nil ? model.shelfActions.favorites : []) == current.favorites)
  }

  private var dwell: (action: ShelfAction, since: ContinuousClock.Instant)?
  override func wantsPeriodicDraggingUpdates() -> Bool { true }

  private func update(_ point: CGPoint, favorites: [ShelfAction]) {
    if !favorites.isEmpty, bounds.contains(point), point.y >= ShelfActionStrip.inset + ShelfActionStrip.button.height + 6 {
      hover.armed = true
    }
    let hit = ShelfActionStrip.hit(point, in: favorites)
    if !hover.armed, let hit {
      if let dwell, dwell.action == hit {
        if dwell.since.duration(to: .now) >= .milliseconds(400) { hover.armed = true }
      } else {
        dwell = (hit, .now)
      }
    } else { dwell = nil }
    hover.action = hover.armed ? hit : nil
  }

  func clearDrag() {
    offer = nil
    dwell = nil
    hover.incomingFiles = 0
    hover.active = false
    hover.contentOnly = false
    hover.armed = false
    hover.action = nil
    retraction.receiving(false)
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    clearDrag()
    guard eligible(sender), let model, let window else { return [] }
    let board = sender.draggingPasteboard
    let version = board.changeCount
    guard let kind = ShelfContentBoard.kind(board), board.changeCount == version else { return [] }
    let favorites = kind == .files && expandedView == nil ? model.shelfActions.favorites : []
    offer = Offer(sequence: sender.draggingSequenceNumber, board: board.name, version: version,
      source: sender.draggingSource.map { ObjectIdentifier($0 as AnyObject) },
      model: ObjectIdentifier(model), window: ObjectIdentifier(window), kind: kind, favorites: favorites)
    retraction.receiving(true)
    hover.clearFeedback()
    hover.incomingFiles = kind == .files ? board.pasteboardItems?.count ?? 0 : 0
    hover.contentOnly = kind != .files
    hover.active = true
    update(convert(sender.draggingLocation, from: nil), favorites: favorites)
    return .copy
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard let offer, offer.sequence == sender.draggingSequenceNumber else { return [] }
    guard matches(sender, offer) else { clearDrag(); return [] }
    update(convert(sender.draggingLocation, from: nil), favorites: offer.favorites)
    return .copy
  }

  override func draggingExited(_ sender: NSDraggingInfo?) {
    if sender == nil || sender?.draggingSequenceNumber == offer?.sequence { clearDrag() }
  }
  override func draggingEnded(_ sender: NSDraggingInfo) { draggingExited(sender) }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    ShelfDrag.Handle.markInternalDrop(sender)
    guard let current = offer, current.sequence == sender.draggingSequenceNumber else { return false }
    let action = hover.action
    let point = convert(sender.draggingLocation, from: nil)
    let hit = hover.armed ? ShelfActionStrip.hit(point, in: current.favorites) : nil
    let active = hover.active
    // Consume before reading promised data or opening any modal action UI.
    clearDrag()
    let board = sender.draggingPasteboard
    guard active, bounds.contains(point), hit == action, matches(sender, current), let model,
      ShelfContentBoard.kind(board) == current.kind, board.changeCount == current.version
    else {
      hover.report("拖放目标已变化，请重试")
      rejection = hover.reset
      return false
    }
    do {
      let accepted: Bool
      if let action {
        guard current.kind == .files else { return false }
        let urls = try ShelfIntake.files(from: board)
        guard matches(sender, current), offer == nil else { return false }
        let feedback: @MainActor (String) -> Void = { [weak self, weak model] text in
          self?.hover.report(text)
          if self?.window?.isVisible != true { model?.say(text) }
        }
        if let actionRunner {
          accepted = actionRunner(action, urls, feedback)
        } else {
          accepted = model.runShelfAction(action, urls: urls, feedback: feedback)
        }
      } else {
        accepted = model.acceptShelfDrop(board, to: .page(id), activate: false) { [weak self] text in
          self?.hover.report(text)
        }
        if accepted { hover.sent(model.note) } else { hover.report(model.note) }
      }
      rejection = accepted ? nil : hover.reset
      if accepted { onAccepted?() }
      return accepted
    } catch {
      hover.report("请拖入可访问的文件")
      rejection = hover.reset
      return false
    }
  }
}

@MainActor final class FloatingShelves {
  private var panels: [UUID: NSPanel] = [:]
  private var offerState = ShelfOffer.idle
  private func resize(_ panel: NSPanel, to size: CGSize) {
    guard let bounds = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
    let width = min(size.width, bounds.width), height = min(size.height, bounds.height)
    let x = min(max(bounds.minX, panel.frame.midX - width / 2), bounds.maxX - width)
    let y = min(max(bounds.minY, panel.frame.maxY - height), bounds.maxY - height)
    panel.setFrame(CGRect(x: x, y: y, width: width, height: height), display: true)
  }

  private func collapse(_ id: UUID) {
    guard let panel = panels[id], let receiver = panel.contentView as? FloatingShelfReceiver,
      let list = receiver.expandedView else { return }
    list.removeFromSuperview()
    receiver.expandedView = nil
    resize(panel, to: ShelfPlacement.size)
    receiver.subviews.first?.isHidden = false
    receiver.retraction.pointer(panel.frame.contains(NSEvent.mouseLocation))
    panel.resignKey()
  }

  func expand(_ id: UUID, host: Host) {
    if panels[id] == nil { present(id, host: host) }
    guard let panel = panels[id], let receiver = panel.contentView as? FloatingShelfReceiver,
      receiver.expandedView == nil, let page = host.model.deck.pages.first(where: { $0.id == id }) else { return }
    let close = { [weak self] in self?.collapse(id) ?? () }
    let list = NSHostingView(rootView: ShelfPopup(model: host.model, id: id,
      manage: { [weak host] in close(); host?.openShelf(id) }, close: close,
      hover: receiver.hover, onDrag: { [weak receiver] began, operation in
        receiver?.retraction.drag(began, operation)
        if began { receiver?.hover.clearFeedback() }
        else if operation.isEmpty { receiver?.hover.report("未送出，可重试") }
      })
      .frame(maxWidth: .infinity, maxHeight: .infinity))
    receiver.subviews.first?.isHidden = true
    receiver.expandedView = list
    resize(panel, to: ShelfPopup.size(for: page.shelf.urls.count))
    list.frame = receiver.bounds
    list.autoresizingMask = [.width, .height]
    receiver.addSubview(list)
    panel.makeKeyAndOrderFront(nil)
  }

  @discardableResult
  func offer(_ id: UUID, host: Host, at point: CGPoint) -> Bool {
    guard host.model.acceptsShelfFiles, host.model.deck.pages.contains(where: { $0.id == id })
    else { return false }
    if (panels[id]?.contentView as? FloatingShelfReceiver)?.expandedView != nil { return false }
    if case .pending(id, _) = offerState { return true }
    // Pointer samples on the topmost edge can equal frame.maxY.
    let screens = NSScreen.screens
    guard
      let screen = screens.first(where: { $0.frame.contains(point) })
        ?? screens.first(where: { $0.frame.insetBy(dx: -0.5, dy: -0.5).contains(point) }),
      let frame = ShelfPlacement.landing(
        point, in: screen.visibleFrame,
        avoiding: panels.filter { $0.key != id }.map { $0.value.frame }),
      offerState.begin(id, original: panels[id]?.frame)
    else { return false }
    show(id, host: host, frame: frame, temporary: true)
    (panels[id]?.contentView as? FloatingShelfReceiver)?.rejection = nil
    return true
  }

  var rejectionFeedback: Task<Void, Never>? {
    guard case .pending(let id, _) = offerState else { return nil }
    return (panels[id]?.contentView as? FloatingShelfReceiver)?.rejection
  }

  func cancelOffer() {
    switch offerState.cancel() {
    case .remove(let id): remove(id)
    case .restore(let id, let frame):
      guard let panel = panels[id] else { return }
      (panel.contentView as? FloatingShelfReceiver)?.clearDrag()
      panel.setFrame(frame, display: true)
      if let receiver = panel.contentView as? FloatingShelfReceiver {
        receiver.retraction.present(temporary: false)
      }
    case nil: break
    }
  }

  func present(_ id: UUID, host: Host) {
    guard host.model.deck.pages.contains(where: { $0.id == id }) else { return }
    let pointer = NSEvent.mouseLocation
    guard
      let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main
    else { return }
    let frame = ShelfPlacement.nearby(
      pointer, in: screen.visibleFrame,
      avoiding: panels.filter { $0.key != id }.map { $0.value.frame })
    offerState.finish(id)
    show(id, host: host, frame: frame)
  }

  func refresh(_ model: Model) {
    for page in model.deck.pages {
      guard let receiver = panels[page.id]?.contentView as? FloatingShelfReceiver else { continue }
      receiver.retraction.update(.init(page, model.shelfAutoHide))
      if receiver.expandedView != nil, let panel = panels[page.id] {
        let size = ShelfPopup.size(for: page.shelf.urls.count)
        if panel.frame.size != size { resize(panel, to: size) }
      }
    }
  }

  private func show(_ id: UUID, host: Host, frame: CGRect, temporary: Bool = false) {
    if let panel = panels[id] {
      if (panel.contentView as? FloatingShelfReceiver)?.expandedView != nil {
        panel.orderFrontRegardless()
        return
      }
      (panel.contentView as? FloatingShelfReceiver)?.retraction.present(temporary: temporary)
      panel.setFrame(frame, display: true)
      panel.orderFrontRegardless()
      return
    }
    let panel = Popup(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.isFloatingPanel = true
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.isMovableByWindowBackground = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    let receiver = FloatingShelfReceiver(host.model, id: id)
    receiver.onAccepted = { [weak self, weak receiver] in
      self?.offerState.finish(id)
      receiver?.retraction.present(temporary: false)
    }
    receiver.retraction.busy = { [weak panel, weak receiver] in
      guard let panel, let receiver else { return false }
      return receiver.expandedView != nil || NSEvent.pressedMouseButtons != 0 || panel.frame.contains(NSEvent.mouseLocation)
        || receiver.model?.shelfActionRunner.busy == true || receiver.model?.contentPage == id
        || (receiver.model?.promiseProgress != nil && receiver.model?.contentPage == nil
          && receiver.model?.deck.selected == id)
        || receiver.hover.active || !receiver.hover.feedback.isEmpty || panel.isKeyWindow
        || NSApp.modalWindow != nil
    }
    receiver.retraction.hide = { [weak self, weak receiver] in
      guard let self, let receiver, self.panels[id]?.contentView === receiver else { return }
      self.remove(id)
    }
    receiver.retraction.present(temporary: temporary)
    let view = NSHostingView(
      rootView: FloatingShelfCard(
        model: host.model, id: id, hover: receiver.hover,
        expand: { [weak self, weak host] in if let host { self?.expand(id, host: host) } },
        hide: { [weak self] in self?.remove(id) }, retraction: receiver.retraction))
    view.frame = receiver.bounds
    view.autoresizingMask = [.width, .height]
    receiver.addSubview(view)
    panel.contentView = receiver
    panels[id] = panel
    refresh(host.model)
    panel.orderFrontRegardless()
  }
  func remove(_ id: UUID) {
    offerState.finish(id)
    guard let panel = panels.removeValue(forKey: id) else { return }
    if let receiver = panel.contentView as? FloatingShelfReceiver {
      receiver.retraction.invalidate()
      receiver.model = nil
      receiver.onAccepted = nil
      receiver.clearDrag()
    }
    panel.close()
  }
  func retain(_ ids: Set<UUID>) {
    for id in Set(panels.keys).subtracting(ids) { remove(id) }
  }
  func recover() {
    cancelOffer()
    for panel in panels.values {
      guard let screen = panel.screen ?? NSScreen.main else { continue }
      if (panel.contentView as? FloatingShelfReceiver)?.expandedView != nil {
        resize(panel, to: panel.frame.size)
        continue
      }
      panel.setFrame(ShelfPlacement.fit(panel.frame.origin, in: screen.visibleFrame), display: true)
    }
  }
}

private struct ShelfPocket: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    path.move(to: CGPoint(x: 0, y: 0))
    path.addLine(to: CGPoint(x: 0.31, y: 0))
    path.addCurve(to: CGPoint(x: 0.44, y: 0.28), control1: CGPoint(x: 0.38, y: 0), control2: CGPoint(x: 0.37, y: 0.28))
    path.addLine(to: CGPoint(x: 0.56, y: 0.28))
    path.addCurve(to: CGPoint(x: 0.69, y: 0), control1: CGPoint(x: 0.63, y: 0.28), control2: CGPoint(x: 0.62, y: 0))
    path.addLine(to: CGPoint(x: 1, y: 0))
    path.addLine(to: CGPoint(x: 0.96, y: 0.74))
    path.addQuadCurve(to: CGPoint(x: 0.86, y: 1), control: CGPoint(x: 0.95, y: 1))
    path.addLine(to: CGPoint(x: 0.14, y: 1))
    path.addQuadCurve(to: CGPoint(x: 0.04, y: 0.74), control: CGPoint(x: 0.05, y: 1))
    path.closeSubpath()
    return path.applying(CGAffineTransform(scaleX: rect.width, y: rect.height))
  }
}

private struct ShelfFan: View {
  let urls: [URL]
  let accesses: [URL: ShelfAccess]
  let tint: Color
  let receiving: Bool
  var body: some View {
    GeometryReader { box in
      let h = box.size.height
      ZStack(alignment: .bottom) {
        if urls.isEmpty {
          ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: h * 0.13)
              .fill(tint.opacity(0.28).gradient)
              .frame(width: h * 1.04, height: h * 0.50)
            let paper = RoundedRectangle(cornerRadius: h * 0.09)
            paper.fill(.white.gradient)
              .overlay(paper.strokeBorder(tint.opacity(0.32), lineWidth: 0.8))
              .overlay {
                Image(systemName: receiving ? "plus" : "arrow.down")
                  .font(.system(size: h * 0.31, weight: .bold, design: .rounded))
                  .foregroundStyle(Color.studioAction).offset(y: -h * 0.08)
              }
              .frame(width: h * 0.66, height: h * 0.72)
              .rotationEffect(.degrees(receiving ? 0 : -7))
              .offset(y: -h * 0.21)
            ShelfPocket().fill(tint.gradient)
              .overlay(ShelfPocket().stroke(.white.opacity(0.45), lineWidth: 0.7))
              .frame(width: h * 1.16, height: h * 0.39)
          }
          .shadow(color: tint.opacity(0.18), radius: 3, y: 2)
        } else {
          ForEach(urls.indices, id: \.self) { index in
            let position = CGFloat(index) - CGFloat(urls.count - 1) / 2
            let url = urls[index]
            Group {
              if let content = accesses[url]?.content {
                ShelfContentIcon(content: content, list: false).id(url)
                  .scaleEffect(h / 66)
              } else {
                Image(nsImage: NSWorkspace.shared.icon(for: url.hasDirectoryPath ? .folder :
                  UTType(filenameExtension: url.pathExtension) ?? .data))
                  .resizable().scaledToFit()
              }
            }
              .frame(width: h * 0.83, height: h * 0.83)
              .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
              .rotationEffect(.degrees(position * (receiving ? 15 : 9)), anchor: .bottom)
              .offset(x: position * h * (receiving ? 0.57 : 0.46), y: -h * 0.09)
          }
          Capsule().fill(tint.opacity(0.34)).frame(width: h * 1.62, height: 2)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }.accessibilityHidden(true)
  }
}
