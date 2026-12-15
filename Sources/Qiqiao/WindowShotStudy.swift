#if PREVIEW_FIXTURES
  import SwiftUI

  @MainActor enum WindowShotStudy {
    private enum Failure: Error { case event, selection, undo, order, pixels }
    private static let canvas = CGRect(x: 0, y: 0, width: 716, height: 466)
    private static let frames = [
      CGRect(x: 46, y: 46, width: 312, height: 205),
      CGRect(x: 382, y: 100, width: 286, height: 268),
      CGRect(x: 93, y: 276, width: 240, height: 100),
    ]

    private static func surface(_ id: CGWindowID, _ rect: CGRect) -> WindowSurface {
      WindowSurface(number: id, pid: getpid() + 1, bounds: rect)
    }

    private struct Scene: View {
      var body: some View {
        ZStack(alignment: .topLeading) {
          LinearGradient(
            colors: [Color.cream, Color(red: 0.95, green: 0.78, blue: 0.67)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
          ForEach(frames.indices, id: \.self) { index in
            let frame = frames[index]
            VStack(spacing: 0) {
              HStack(spacing: 6) {
                ForEach([Color.red, .orange, .green], id: \.self) { color in
                  Circle().fill(color.gradient).frame(width: 10, height: 10)
                }
                Spacer()
              }.padding(.leading, index == 2 ? 18 : 44).frame(height: 38)
                .overlay(
                  Text(["日历", "相册", "备忘录"][index]).font(.system(size: 13, weight: .semibold)))
              Divider().opacity(0.45)
              content(index).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: frame.width, height: frame.height)
            .background(.white.opacity(0.56), in: RoundedRectangle(cornerRadius: 18))
            .background(
              [Color.cream, Color.mint.opacity(0.53), Color.yellow.opacity(0.7)][index],
              in: RoundedRectangle(cornerRadius: 18)
            )
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.8)))
            .shadow(color: Color.shadowClay.opacity(0.26), radius: 14, y: 9)
            .offset(x: frame.minX, y: frame.minY)
          }
        }
        .frame(width: canvas.width, height: canvas.height)
        .foregroundStyle(Color.ink)
        .environment(\.colorScheme, .light)
      }

      @ViewBuilder private func content(_ index: Int) -> some View {
        switch index {
        case 0:
          VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
              Text("周六\n18").multilineTextAlignment(.center)
                .font(.system(size: 18, weight: .bold, design: .rounded)).foregroundStyle(.white)
                .frame(width: 60, height: 64)
                .background(Color.honey.gradient, in: RoundedRectangle(cornerRadius: 16))
                .shadow(color: .honey.opacity(0.32), radius: 5, y: 4)
              VStack(alignment: .leading, spacing: 6) {
                Text("花田散步").font(.system(size: 23, weight: .bold))
                Text("16:30 – 18:00").font(.system(size: 15, design: .rounded))
              }
            }
            Label("沿着花径走到日落", systemImage: "sunset.fill").font(.system(size: 14))
          }
        case 1:
          VStack(spacing: 10) {
            Image(nsImage: Art.photo).resizable().frame(width: 162, height: 154)
              .clipShape(
                Outline(
                  "1,16 13,13 15,5 45,7 84,1 86,3 87,10 93,11 91,36 99,83 99,85 84,87 83,91 67,90 17,99 14,98 13,88 5,87 8,54"
                )
              )
              .shadow(color: .shadowClay.opacity(0.34), radius: 5, y: 6)
            Text("花开正好").font(.system(size: 17, weight: .semibold))
          }
        default:
          Label("带上相机和水", systemImage: "checkmark.circle.fill")
            .font(.system(size: 16, weight: .medium))
        }
      }
    }

    private static func image(for tile: WindowShotPlan.Tile) throws -> CGImage {
      guard
        let context = CGContext(
          data: nil, width: tile.width, height: tile.height,
          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { throw Failure.pixels }
      let origin = tile.source.offsetBy(dx: tile.display.quartz.minX, dy: tile.display.quartz.minY)
      context.scaleBy(x: tile.display.scale, y: tile.display.scale)
      for window in tile.windows.reversed() {
        let rect = window.bounds
        context.setFillColor(
          red: window.number == 1 ? 1 : 0, green: window.number == 3 ? 1 : 0,
          blue: window.number == 2 ? 1 : 0, alpha: 1)
        context.fill(
          CGRect(
            x: rect.minX - origin.minX, y: origin.maxY - rect.maxY,
            width: rect.width, height: rect.height))
      }
      guard let image = context.makeImage() else { throw Failure.pixels }
      return image
    }

    static func preview() -> NSView {
      let base = NSView(frame: canvas)
      let scene = NSHostingView(rootView: Scene())
      scene.frame = canvas
      base.addSubview(scene)
      let display = ShotDisplay(id: 1, frame: canvas, quartz: canvas, scale: 2)
      var choice = WindowShotChoice(
        windows: frames.enumerated().map { surface(CGWindowID($0.offset + 1), $0.element) })
      choice.toggle(1)
      choice.toggle(2)
      let region = RegionView(frame: canvas)
      region.editingEnabled = true
      region.windowsOnly = true
      region.windowTargets = choice.targets(on: display)
      region.toggleWindow = { _ in }
      region.confirmWindows = {}
      region.chosenWindows = choice.ids
      base.addSubview(region)
      return base
    }

    private static func click(_ view: RegionView, x: CGFloat, y: CGFloat) throws {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        guard
          let event = NSEvent.mouseEvent(
            with: type, location: CGPoint(x: x, y: y),
            modifierFlags: .shift, timestamp: 1, windowNumber: 0, context: nil, eventNumber: 1,
            clickCount: 1, pressure: 1)
        else { throw Failure.event }
        if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
      }
    }

    private static func key(_ view: RegionView, _ code: UInt16) throws {
      let text = code == 51 ? "\u{7f}" : "\r"
      guard
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [],
          timestamp: 1, windowNumber: 0, context: nil, characters: text,
          charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
      else { throw Failure.event }
      view.keyDown(with: event)
    }

    static func run() async throws {
      guard AppEnvironment.sandboxed, Bundle.main.bundleIdentifier == "local.qiqiao.sandboxprobe"
      else { throw CocoaError(.fileReadNoPermission) }
      let screen = CGRect(x: 0, y: 0, width: 100, height: 100)
      let left = screen.offsetBy(dx: -100, dy: 0)
      let displays = [
        ShotDisplay(id: 1, frame: left, quartz: left, scale: 1),
        ShotDisplay(id: 2, frame: screen, quartz: screen, scale: 2),
      ]
      var choice = WindowShotChoice(windows: [
        surface(3, CGRect(x: 24, y: 10, width: 52, height: 23)),
        surface(1, CGRect(x: -24, y: 36, width: 70, height: 48)),
        surface(2, CGRect(x: -80, y: 10, width: 100, height: 50)),
      ])
      var confirmed = false
      let views = displays.map { display in
        let view = RegionView(frame: screen)
        view.editingEnabled = true
        view.windowTargets = choice.targets(on: display)
        view.confirmWindows = { confirmed = true }
        return view
      }
      defer { for view in views { view.toggleWindow = nil } }
      for view in views {
        view.toggleWindow = { id in
          choice.toggle(id)
          for panel in views { panel.chosenWindows = choice.ids }
        }
      }
      try click(views[0], x: 35, y: 68)
      try click(views[1], x: 8, y: 53)
      guard choice.ids == [2, 1] else { throw Failure.selection }
      try key(views[0], 51)
      guard choice.ids == [2], views[1].chosenWindows == [2] else { throw Failure.undo }
      try click(views[1], x: 8, y: 53)
      try key(views[1], 36)
      guard confirmed, choice.ids == [2, 1], choice.selected.map(\.number) == [1, 2]
      else { throw Failure.order }
      let plan = try WindowShotPlan(windows: choice.selected, displays: displays, shadow: false)
      guard plan.tiles.count == 2, plan.tiles.allSatisfy({ $0.windows.map(\.number) == [1, 2] })
      else { throw Failure.order }
      let images = try plan.tiles.map { try image(for: $0) }
      let merged = try await plan.compose(images)
      let bitmap = NSBitmapImageRep(cgImage: merged)
      guard merged.width == 252, merged.height == 148,
        let back = bitmap.colorAt(x: 30, y: 40)?.usingColorSpace(.sRGB),
        let overlap = bitmap.colorAt(x: 136, y: 64)?.usingColorSpace(.sRGB),
        let front = bitmap.colorAt(x: 220, y: 100)?.usingColorSpace(.sRGB),
        back.blueComponent > 0.9, overlap.redComponent > 0.9, front.redComponent > 0.9,
        bitmap.colorAt(x: 20, y: 120)?.alphaComponent == 0,
        bitmap.colorAt(x: 230, y: 20)?.alphaComponent == 0
      else { throw Failure.pixels }
      print(
        "window-shot sandbox=1 synthetic=1 displays=2 selected=2 undo=1 zOrder=1 transparent=1 excluded=1"
      )
    }
  }
#endif
