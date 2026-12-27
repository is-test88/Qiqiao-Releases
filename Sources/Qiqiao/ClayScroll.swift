import SwiftUI

struct ScrollTrack: Equatable {
  let limit: CGFloat
  let thumb: CGFloat
  let travel: CGFloat
  let origin: CGFloat
  init(content: CGFloat, viewport: CGFloat, offset: CGFloat, length: CGFloat) {
    limit = max(0, content - viewport)
    let length = max(0, length)
    // On very short rails the normal minimum would consume all drag travel.
    let minimum = min(24, length * 2 / 3)
    // Even a one-point overflow needs a draggable gap and distinct endpoints.
    let maximum = length - min(8, length / 3)
    let proportional = length * max(0, viewport) / max(1, content)
    thumb = limit > 0 ? min(maximum, max(minimum, proportional)) : length
    travel = length - thumb
    origin = limit > 0 ? travel * min(limit, max(0, offset)) / limit : 0
  }
  var progress: CGFloat { travel > 0 ? min(1, max(0, origin / travel)) : 0 }
  func anchor(at start: CGFloat) -> CGFloat {
    let delta = start - origin
    return (0...thumb).contains(delta) ? delta : thumb / 2
  }
  func offset(at position: CGFloat) -> CGFloat {
    guard travel > 0 else { return 0 }
    return min(1, max(0, position / travel)) * limit
  }
}

// The rails overlay the scroll view, so a wheel event over them has no scroll view in
// its SwiftUI chain. A view inside the content names the scroll view; views on the rails
// and in the margin around the scroll view hand their wheel events to it.
@MainActor private final class WheelTarget {
  weak var scrollView: NSScrollView?
}
private struct WheelLink: NSViewRepresentable {
  let target: WheelTarget
  var forwards = false
  var mapsVerticalWheel = false
  func makeNSView(context: Context) -> LinkView {
    let view = LinkView()
    view.mapsVerticalWheel = mapsVerticalWheel
    view.target = target
    view.forwards = forwards
    return view
  }
  func updateNSView(_ view: LinkView, context: Context) { view.target = target }
}
private final class LinkView: NSView {
  var target: WheelTarget?
  var forwards = false
  var mapsVerticalWheel = false
  private var monitor: Any?

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    super.viewWillMove(toWindow: newWindow)
    guard newWindow != nil, mapsVerticalWheel else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
      self?.moveCards(event) == true ? nil : event
    }
  }

  private func moveCards(_ event: NSEvent) -> Bool {
    guard let scroll = enclosingScrollView, let window, event.window === window,
      !scroll.isHiddenOrHasHiddenAncestor, let document = scroll.documentView,
      event.phase.isEmpty, event.momentumPhase.isEmpty, event.scrollingDeltaX == 0,
      event.scrollingDeltaY != 0,
      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
    else { return false }
    let point = scroll.convert(event.locationInWindow, from: nil)
    guard scroll.visibleRect.contains(point) else { return false }
    // Preserve a nested preview's own vertical scroll range.
    var hit = window.contentView?.hitTest(event.locationInWindow)
    while let view = hit, view !== scroll {
      if let nested = view as? NSScrollView, let doc = nested.documentView,
        doc.frame.height > nested.contentSize.height + 1 { return false }
      hit = view.superview
    }
    let clip = scroll.contentView
    let limit = document.frame.width - clip.bounds.width
    guard limit > 0 else { return false }
    let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 40)
    let x = min(limit, max(0, clip.bounds.minX - delta))
    clip.scroll(to: CGPoint(x: x, y: clip.bounds.minY))
    scroll.reflectScrolledClipView(clip)
    return true
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard !forwards, let target else { return }
    target.scrollView = enclosingScrollView
  }
  override func scrollWheel(with event: NSEvent) {
    guard forwards, let scroll = target?.scrollView else { return super.scrollWheel(with: event) }
    scroll.scrollWheel(with: event)
  }
}

private struct ClayRail: View {
  let horizontal: Bool
  let content, viewport, offset: CGFloat
  let target: WheelTarget
  let move: (CGFloat) -> Void
  @Environment(\.clayQuiet) private var quiet
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var hovered = false
  @GestureState private var grab: CGFloat?
  var body: some View {
    GeometryReader { proxy in
      let length = horizontal ? proxy.size.width : proxy.size.height
      let track = ScrollTrack(content: content, viewport: viewport, offset: offset, length: length)
      let active = hovered || grab != nil
      let subtle = horizontal && contrast != .increased
      let thickness: CGFloat = subtle ? (active ? 6 : 4) : (active ? 7 : 5)
      let accent = Color.clayScrollThumb(increased: contrast == .increased)
      let thumbColor = subtle ? Color.primary.opacity(active ? 0.38 : 0.19)
        : (active ? Color.primary.opacity(0.70) : accent)
      ZStack(alignment: horizontal ? .leading : .top) {
        Capsule().fill(horizontal ? Color.primary.opacity(subtle ? 0.045 : 0.09) : Color.clear)
          .frame(width: horizontal ? length : thickness, height: horizontal ? thickness : length)
        Capsule().fill(thumbColor)
        .frame(
          width: horizontal ? track.thumb : thickness, height: horizontal ? thickness : track.thumb
        )
        .offset(x: horizontal ? track.origin : 0, y: horizontal ? 0 : track.origin)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
        // Above the drawing and inside the gesture: a wheel event here must still scroll.
        // Keep it visible to accessibility, or the bottom rail can no longer be found.
        .overlay(WheelLink(target: target, forwards: true))
        .contentShape(Rectangle()).onHover { hovered = $0 }
        .animation(quiet || reduce ? nil : .easeOut(duration: 0.12), value: active)
        .gesture(
          DragGesture(minimumDistance: 0)
            .updating($grab) { value, anchor, _ in
              guard anchor == nil else { return }
              let start = horizontal ? value.startLocation.x : value.startLocation.y
              anchor = track.anchor(at: start)
            }
            .onChanged { value in
              let start = horizontal ? value.startLocation.x : value.startLocation.y
              let location = horizontal ? value.location.x : value.location.y
              move(track.offset(at: location - (grab ?? track.anchor(at: start))))
            }
        )
        .accessibilityElement().accessibilityLabel(horizontal ? "横向滚动" : "纵向滚动")
        .accessibilityValue("\(Int(track.progress * 100))%")
        .accessibilityAdjustableAction { direction in
          move(
            min(track.limit, max(0, offset + (direction == .increment ? 1 : -1) * viewport * 0.8)))
        }
    }
  }
}
// Predict the same viewport for layout and zoom. SwiftUI can report the new
// image size one pass before the rails take space away from the old viewport.
struct ScrollRails {
  static let gutter: CGFloat = 14
  let vertical: Bool
  let horizontal: Bool
  let viewport: CGSize

  init(_ axes: Axis.Set, available: CGSize, extent: CGSize) {
    // Start from the full frame. Otherwise two obsolete rails can keep
    // each other alive after the content shrinks or the panel grows.
    let needsY = axes.contains(.vertical) && extent.height > available.height + 0.5
    let needsX = axes.contains(.horizontal) && extent.width > available.width + 0.5
    vertical = needsY || (needsX && axes.contains(.vertical)
      && extent.height > available.height - Self.gutter + 0.5)
    horizontal = needsX || (needsY && axes.contains(.horizontal)
      && extent.width > available.width - Self.gutter + 0.5)
    viewport = CGSize(width: max(0, available.width - (vertical ? Self.gutter : 0)),
                      height: max(0, available.height - (horizontal ? Self.gutter : 0)))
  }

  func zoomOrigin(from previous: CGSize, visible: CGRect, to size: CGSize) -> CGPoint? {
    guard vertical || horizontal, viewport.width > 0, viewport.height > 0,
      previous.width > 0, previous.height > 0, !visible.isEmpty, previous != size else { return nil }
    // Keep the part the user was viewing. When an axis fit, its negative
    // inset and half-pixel rounding are not a deliberate pan.
    func offset(_ old: CGFloat, _ shown: CGFloat, _ center: CGFloat,
                _ length: CGFloat, _ span: CGFloat) -> CGFloat {
      let ratio = old <= shown || abs(center - old / 2) <= 1 ? 0.5 : center / old
      return max(0, min(length - span, length * ratio - span / 2))
    }
    return CGPoint(
      x: offset(previous.width, visible.width, visible.midX, size.width, viewport.width),
      y: offset(previous.height, visible.height, visible.midY, size.height, viewport.height))
  }
}

struct ClayScroll<Content: View>: View {
  let axes: Axis.Set
  let mapsVerticalWheel: Bool
  let preservesZoomFocus: Bool
  let content: Content
  @State private var position = ScrollPosition()
  @State private var wheel = WheelTarget()
  @State private var available = CGSize.zero
  @State private var extent = CGSize.zero
  @State private var visible = CGRect.zero
  init(_ axes: Axis.Set = .vertical, mapsVerticalWheel: Bool = false, preservesZoomFocus: Bool = false,
       @ViewBuilder content: () -> Content) {
    self.axes = axes
    self.mapsVerticalWheel = mapsVerticalWheel && axes == .horizontal
    self.preservesZoomFocus = preservesZoomFocus && axes.contains([.horizontal, .vertical])
    self.content = content()
  }
  var body: some View {
    let gutter = ScrollRails.gutter
    let rails = ScrollRails(axes, available: available, extent: extent)
    let vertical = rails.vertical
    let horizontal = rails.horizontal
    // Single-axis content must get the same proposal before and after overflow.
    // Keep its edge inside the scroll view so the rail never covers row actions.
    let dual = axes.contains([.horizontal, .vertical])
    ScrollView(axes) {
      content
        .padding(.trailing, axes == .vertical ? gutter : 0)
        .padding(.bottom, axes == .horizontal ? gutter : 0)
        .background(WheelLink(target: wheel, mapsVerticalWheel: mapsVerticalWheel).frame(width: 0, height: 0))
    }
      .scrollIndicators(.never)
      .scrollPosition($position)
      .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { old, new in
        extent = new.contentSize
        visible = CGRect(origin: new.contentOffset, size: new.containerSize)
        guard preservesZoomFocus, old.contentSize != new.contentSize else { return }
        let next = ScrollRails(axes, available: available, extent: new.contentSize)
        if let point = next.zoomOrigin(from: old.contentSize,
          visible: CGRect(origin: old.contentOffset, size: old.containerSize), to: new.contentSize) {
          position.scrollTo(point: point)
        }
      }
      .padding(.trailing, dual && vertical ? gutter : 0)
      .padding(.bottom, dual && horizontal ? gutter : 0)
      // The margin left for the rails: its corner and ends take the wheel too.
      // Hidden from accessibility, which would otherwise lose the bottom rail.
      .background {
        if dual && (vertical || horizontal) { WheelLink(target: wheel, forwards: true).accessibilityHidden(true) }
      }
      .onGeometryChange(for: CGSize.self) {
        $0.size
      } action: {
        available = $0
      }
      .overlay(alignment: .trailing) {
        if vertical {
          ClayRail(
            horizontal: false, content: extent.height, viewport: visible.height,
            offset: visible.minY, target: wheel
          ) { position.scrollTo(point: CGPoint(x: max(0, visible.minX), y: $0)) }
          .frame(width: gutter).padding(.top, 4).padding(.bottom, horizontal ? gutter : 4)
        }
      }.overlay(alignment: .bottom) {
        if horizontal {
          ClayRail(
            horizontal: true, content: extent.width, viewport: visible.width, offset: visible.minX,
            target: wheel
          ) { position.scrollTo(point: CGPoint(x: $0, y: max(0, visible.minY))) }
          .frame(height: gutter).padding(.leading, 4).padding(.trailing, vertical ? gutter : 4)
        }
      }
  }
}
