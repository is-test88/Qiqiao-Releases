import SwiftUI

/// Seven rigid cuts on a 4 × 4 square. A pattern is just a placement of
/// each cut, so a change of scene never stretches a piece into another one.
enum PaperScene: String, CaseIterable {
  case bird = "起飞", boat = "顺风", fish = "游鱼", peaks = "远山", house = "归家", cat = "听风", square = "方寸"

  var caption: String {
    switch self {
    case .bird: "小鸟翘起青色的尾羽，正要起飞。"
    case .boat: "小船升起双帆，桅杆上飘着一面青旗。"
    case .fish: "小鱼轻轻摆尾，吐出三颗泡泡。"
    case .peaks: "三座山峰，水面上方一片青云。"
    case .house: "小屋的烟囱里，飘出一缕青烟。"
    case .cat: "小猫竖着耳朵，尾巴尖轻轻翘起。"
    case .square: "七块纸，重新拼成一个正方形。"
    }
  }

  init(tool: Module) {
    self = switch tool {
    case .bar: .bird
    case .shelf: .boat
    case .windows: .fish
    case .awake: .peaks
    case .paste: .house
    case .mouse: .cat
    case .capture: .square
    }
  }

  struct Pose {
    let x, y: CGFloat
    let degrees: Double
  }

  static let cuts: [[CGPoint]] = [
    [(0, 0), (2, -2), (4, 0)], [(0, 0), (2, -2), (4, 0)],
    [(0, 0), (2, 0), (0, 2)],
    [(0, 0), (1, -1), (2, 0)], [(0, 0), (1, -1), (2, 0)],
    [(0, 0), (1, -1), (2, 0), (1, 1)], [(0, 0), (2, 0), (3, 1), (1, 1)],
  ].map { $0.map { CGPoint(x: $0.0, y: $0.1) } }

  var layout: [Pose] {
    let placements: [(Double, Double, Double)] = switch self {
    case .bird: [(-2,0,0), (2,0,-90), (2,0,90), (2,-4,90), (0,0,180), (-1,1,0), (-4,0,0)]
    case .boat: [(4,0,180), (3,0,-90), (3,0,-90), (2,2,0), (6,0,180), (3,1,0), (3,-4,0)]
    case .fish: [(0,0,0), (4,0,180), (0,0,135), (5,1,-90), (3,1,0), (3,-1,0), (3,1,90)]
    case .peaks: [(-4,0,0), (0,0,0), (0,-2,0), (-6,0,0), (4,0,0), (-2,-4,0), (1,-4,0)]
    case .house: [(0,0,0), (0,2,0), (0,0,0), (4,0,180), (4,2,-90), (4.5,-1.5,0), (6,-1,90)]
    case .cat: [(0,1,90), (0,5,0), (4,3,90), (-1,-2,90), (1,0,-90), (-1,0,0), (5,2,90)]
    case .square: [(0,4,0), (4,4,-90), (0,0,0), (1,1,90), (4,0,180), (1,1,0), (1,1,90)]
    }
    let center: (Double, Double) = switch self {
    case .bird: (-0.5, -1)
    case .boat: (3, -1)
    case .fish: (1.8, 0.7)
    case .peaks: (0, -2.25)
    case .house: (3.25, -0.25)
    case .cat: (2, 1.5)
    case .square: (2, 2)
    }
    return placements.map { Pose(x: $0.0 - center.0, y: $0.1 - center.1, degrees: $0.2) }
  }

  // Render just the seven cuts. The sticker has a small transparent border,
  // independent of window size, display scale, page chrome and current theme.
  @MainActor func sticker() -> CGImage? {
    let points = zip(Self.cuts, layout).flatMap { cut, pose in
      let transform = CGAffineTransform(translationX: pose.x, y: pose.y)
        .rotated(by: pose.degrees * .pi / 180)
      return cut.map { $0.applying(transform) }
    }
    var bounds = CGRect.null
    for point in points { bounds = bounds.union(CGRect(origin: point, size: .zero)) }
    let unit: CGFloat = 32
    let renderer = ImageRenderer(content: PaperIllustration(scene: self, unit: unit)
      .environment(\.colorScheme, .light)
      .offset(x: -bounds.midX * unit, y: -bounds.midY * unit)
      .frame(width: ceil(bounds.width * unit) + 16, height: ceil(bounds.height * unit) + 16))
    renderer.scale = 2
    return renderer.cgImage
  }

  @MainActor func copySticker(to destination: ShotClipboard) async -> ShotClipboard.Result {
    @concurrent func encode(_ image: CGImage) async throws -> Data {
      try Task.checkCancellation()
      return try Flatten.encodePNG(image)
    }
    guard !Task.isCancelled, let image = sticker(), let bytes = try? await encode(image) else { return .failed }
    return destination.commit(bytes)
  }

  func stepped(_ delta: Int) -> Self {
    let list = Self.allCases
    let i = list.firstIndex(of: self) ?? 0
    return list[(i + list.count + delta % list.count) % list.count]
  }
}

struct PaperIllustration: View {
  let scene: PaperScene
  var unit: CGFloat = 20
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.colorScheme) private var scheme

  private static let paper: [(Color, Color)] = [
    (.init(red: 1, green: 0.69, blue: 0.22), .init(red: 0.99, green: 0.34, blue: 0.06)),
    (.init(red: 1, green: 0.51, blue: 0.17), .init(red: 0.82, green: 0.22, blue: 0.06)),
    (.init(red: 1, green: 0.84, blue: 0.40), .init(red: 1, green: 0.55, blue: 0.11)),
    (.init(red: 1, green: 0.81, blue: 0.27), .init(red: 1, green: 0.48, blue: 0.07)),
    (.init(red: 0.97, green: 0.42, blue: 0.18), .init(red: 0.78, green: 0.19, blue: 0.12)),
    (.init(red: 1, green: 0.82, blue: 0.33), .init(red: 0.98, green: 0.44, blue: 0.08)),
    (.init(red: 0.46, green: 0.75, blue: 0.79), .init(red: 0.12, green: 0.47, blue: 0.61)),
  ]

  var body: some View {
    let poses = scene.layout
    ZStack {
      ForEach(PaperScene.cuts.indices, id: \.self) { i in
        let pose = poses[i]
        let colors = Self.paper[i]
        // Rotate about the centroid, never about a far-away corner. The
        // centre travels in a straight line even when turning half a circle.
        let points = PaperScene.cuts[i]
        let center = points.reduce(CGPoint.zero) { old, point in
          CGPoint(x: old.x + point.x / CGFloat(points.count), y: old.y + point.y / CGFloat(points.count))
        }
        let rotated = center.applying(CGAffineTransform(rotationAngle: pose.degrees * .pi / 180))
        let shape = Path { p in
          p.addLines(points.map { CGPoint(x: ($0.x + 4) * unit, y: ($0.y + 4) * unit) })
          p.closeSubpath()
        }
        shape.fill(LinearGradient(colors: [colors.0, colors.1],
          startPoint: .init(x: 0.5, y: 0.34), endPoint: .init(x: 0.72, y: 0.65)))
          .overlay(shape.stroke(scheme == .dark ? Color.studioPanel : .white,
            style: StrokeStyle(lineWidth: contrast == .increased ? 1.6 : max(0.7, unit * 0.062), lineJoin: .round)))
          .frame(width: unit * 8, height: unit * 8)
          .overlay {
            if scene == .fish && i == 5 { eye(1, 0) }
            if scene == .bird && i == 1 { eye(3.05, -0.35) }
            if scene == .cat && i == 5 {
              eye(0.68, -0.1)
              eye(1.32, -0.1)
            }
          }
          .rotationEffect(.degrees(pose.degrees),
            anchor: UnitPoint(x: 0.5 + center.x / 8, y: 0.5 + center.y / 8))
          .offset(x: (pose.x + rotated.x - center.x) * unit, y: (pose.y + rotated.y - center.y) * unit)
      }
    }.frame(width: 12 * unit, height: 7 * unit)
      .allowsHitTesting(false).accessibilityHidden(true)
  }

  private func eye(_ x: CGFloat, _ y: CGFloat) -> some View {
    Circle().fill(Color(red: 0.30, green: 0.14, blue: 0.08))
      .frame(width: unit * 0.20, height: unit * 0.20).offset(x: x * unit, y: y * unit)
  }
}

struct SidebarBird: View {
  let model: Model
  @State private var hovering = false
  @State private var opened = false
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.clayQuiet) private var quiet

  var body: some View {
    Button { opened.toggle() } label: {
      Bird().frame(width: 34, height: 34)
        .rotationEffect(.degrees(hovering && !reduce && !quiet ? -8 : 0), anchor: .bottom)
        .animation(reduce || quiet ? nil : .snappy(duration: 0.28), value: hovering)
        .contentShape(Rectangle())
    }.buttonStyle(.plain).onHover { hovering = $0 }
      .accessibilityLabel("七巧板").accessibilityHint("看看七块纸还能拼成什么")
      .help("七块纸，还能拼成什么？")
      .popover(isPresented: $opened, arrowEdge: .trailing) {
        PaperAlbum(start: PaperScene(tool: model.tab)) { model.copyDestination }
      }
  }
}

struct PaperAlbum: View {
  @State private var scene: PaperScene
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.clayQuiet) private var quiet
  private let pasteboard: () -> NSPasteboard
  @State private var receipt: String?
  @State private var copying: Task<Void, Never>?

  init(start: PaperScene, pasteboard: @escaping () -> NSPasteboard = { .general }) {
    _scene = State(initialValue: start)
    self.pasteboard = pasteboard
  }

  private func step(_ n: Int) {
    copying?.cancel()
    receipt = nil
    scene = scene.stepped(n)
  }

  private func copySticker() {
    copying?.cancel()
    let destination = ShotClipboard(pasteboard())
    copying = Task { [scene] in
      let result = await scene.copySticker(to: destination)
      guard !Task.isCancelled else { return }
      switch result {
      case .copied: receipt = "已复制透明贴纸"
      case .changed: receipt = "剪贴板已更新，未覆盖"
      case .failed: receipt = "复制失败，请重试"
      }
      do { try await Task.sleep(for: .seconds(2)) } catch { return }
      receipt = nil
      copying = nil
    }
  }

  private var artwork: some View {
    Button { step(1) } label: {
      ZStack {
        PaperSky(scene: scene)
        PaperIllustration(scene: scene)
          .animation(reduce || quiet ? nil : .spring(duration: 0.54, bounce: 0.09), value: scene)
      }.frame(width: 288, height: 178)
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityLabel(Text(scene.rawValue + "，" + scene.caption))
      .accessibilityHint("换个拼法")
      .help(Text(scene.caption + " 点按换个拼法。"))
  }

  private var copyButton: some View {
    Button(action: copySticker) {
      Image(systemName: "doc.on.doc").font(.system(size: 13, weight: .medium))
        .foregroundStyle(Color.studioDetail).frame(width: 30, height: 30)
        .background(Color.studioPanel.opacity(0.85), in: Circle()).contentShape(Circle())
    }.buttonStyle(.plain).padding(6)
      .accessibilityLabel(Text("复制「" + scene.rawValue + "」为透明贴纸"))
      .accessibilityValue(Text(receipt ?? ""))
      .help("复制透明贴纸，粘贴到聊天或文稿")
  }

  var body: some View {
    VStack(spacing: 10) {
      ZStack(alignment: .topTrailing) {
        artwork
        copyButton
      }
      HStack {
        arrow(-1)
        Spacer()
        VStack(spacing: 6) {
          Text(receipt ?? scene.rawValue).font(.system(size: 15, weight: .semibold))
            .tracking(receipt == nil ? 2 : 0)
          HStack(spacing: 5) {
            ForEach(PaperScene.allCases, id: \.self) { page in
              Capsule().fill(page == scene ? Color.studioAccent : Color.studioDetail.opacity(0.30))
                .frame(width: page == scene ? 13 : 4, height: 4)
            }
          }
        }.accessibilityElement(children: .ignore)
          .accessibilityLabel(receipt ?? "\(scene.rawValue)，第 \((PaperScene.allCases.firstIndex(of: scene) ?? 0) + 1) 幅，共七幅")
        Spacer()
        arrow(1)
      }.padding(.horizontal, 8)
    }.padding(12).onDisappear { copying?.cancel() }
  }

  private func arrow(_ n: Int) -> some View {
    Button { step(n) } label: {
      Image(systemName: n == 1 ? "chevron.right" : "chevron.left").font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Color.studioDetail).frame(width: 34, height: 34)
        .background(Color.studioDetail.opacity(0.09), in: Circle()).contentShape(Circle())
    }.buttonStyle(.plain)
      .keyboardShortcut(n == 1 ? .rightArrow : .leftArrow, modifiers: [])
      .accessibilityLabel(n == 1 ? "下一幅" : "上一幅")
  }
}

private struct PaperSky: View {
  let scene: PaperScene
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    let dark = scheme == .dark
    let tint: Color = dark ? .white : .init(red: 0.12, green: 0.44, blue: 0.59)
    ZStack {
      LinearGradient(colors: [Color.cyan.opacity(dark ? 0.14 : 0.13),
        .orange.opacity(dark ? 0.08 : 0.06)], startPoint: .top, endPoint: .bottom)
      Canvas { context, size in
        var dots = Path()
        for row in 0...8 {
          for col in 0...14 {
            dots.addEllipse(in: CGRect(x: CGFloat(10 + 19 * col), y: CGFloat(12 + 19 * row), width: 1.3, height: 1.3))
          }
        }
        context.fill(dots, with: .color(tint.opacity(0.18)))
        if scene == .boat || scene == .fish || scene == .peaks {
          var ripples = Path()
          for (x, y, width) in [(54, 152, 46), (43, 159, 21), (186, 152, 51), (209, 159, 14), (119, 165, 38)] {
            ripples.addRoundedRect(in: CGRect(x: x, y: y, width: width, height: 2), cornerSize: CGSize(width: 1, height: 1))
          }
          context.fill(ripples, with: .color(tint.opacity(0.33)))
        }
        if scene == .fish {
          for (x,y,r) in [(220,61,4),(227,46,7),(216,30,3)] {
            context.stroke(Path(ellipseIn: CGRect(x: x, y: y, width: 2*r, height: 2*r)),
              with: .color(tint.opacity(0.42)), lineWidth: 1.3)
          }
        } else if scene != .peaks {
          let sun = CGRect(x: scene == .boat || scene == .bird ? 45 : 211, y: 30, width: 27, height: 27)
          if dark {
            let moon = Path(ellipseIn: sun).subtracting(Path(ellipseIn: sun.offsetBy(dx: 7, dy: -5)))
            context.fill(moon, with: .color(.white.opacity(0.77)))
            for (x, y, r) in [(23.0, -10.0, 3.0), (-17, 23, 2), (13, 14, 1.5)] {
              let cx = sun.midX + x, cy = sun.midY + y
              var star = Path()
              star.move(to: CGPoint(x: cx - r, y: cy))
              star.addLine(to: CGPoint(x: cx + r, y: cy))
              star.move(to: CGPoint(x: cx, y: cy - r))
              star.addLine(to: CGPoint(x: cx, y: cy + r))
              context.stroke(star, with: .color(.white.opacity(0.66)), lineWidth: 1)
            }
          } else {
            context.fill(Path(ellipseIn: sun), with: .color(.orange.opacity(0.42)))
            context.stroke(Path(ellipseIn: sun.insetBy(dx: -5, dy: -5)), with: .color(tint.opacity(0.16)), lineWidth: 1)
          }
        }
      }.accessibilityHidden(true)
    }
  }
}
