#if !QIQIAO_STORE
  import SwiftUI

  /// Drawn in points, with separate materials for the deck, elastomer grip and machined rollers.
  struct MousePortrait: View {
    let shell: MouseShell
    var awake = true
    var highlighted: LogiButtonSlot?
    var body: some View {
      Canvas { context, size in
        context.scaleBy(x: size.width / 200, y: size.height / 280)
        draw(in: &context)
      }.allowsHitTesting(false)
    }

    private func draw(in c: inout GraphicsContext) {
      typealias P = CGPoint
      func p(_ x: CGFloat, _ y: CGFloat) -> P { P(x: x, y: y) }
      func color(_ v: Int) -> Color {
        Color(
          red: Double(v >> 16) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255
        )
      }
      func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path {
        Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r)
      }
      func curve(_ start: P, _ segments: [(P, P, P)]) -> Path {
        Path { path in
          path.move(to: start)
          for (a, b, d) in segments { path.addCurve(to: d, control1: a, control2: b) }
        }
      }
      func line(_ points: [P]) -> Path { Path { $0.addLines(points) } }
      func shade(_ path: Path, _ colors: [Int], _ a: P, _ b: P) {
        c.fill(
          path,
          with: .linearGradient(Gradient(colors: colors.map(color)), startPoint: a, endPoint: b))
      }
      func edge(_ path: Path, _ width: CGFloat = 1.35) {
        c.stroke(path.offsetBy(dx: 0, dy: 1), with: .color(.white.opacity(0.19)), lineWidth: width)
        c.stroke(path, with: .color(.black.opacity(0.74)), lineWidth: width)
      }
      let s = shell
      let angular = [MouseShell.proteus, .lightspeed, .fusion, .ambidextrous].contains(s)
      let white = [.aurora, .lightspeed, .mini].contains(s)
      let soft = [.pebble, .pop, .silent].contains(s)
      let signature = [.signature520, .signature550, .signature650, .signature750].contains(s)
      let bronze = s == .master || s == .anywhere
      let trim = bronze ? 0xC9A67B : s.gaming ? 0x62D6F7 : 0x9CA5AA
      let deck: [Int]
      switch s {
      case .pebble: deck = [0xC68E89, 0xFFE2D9, 0xEDBEB8, 0xD49C96, 0xAE7975]
      case .pop, .silent: deck = [0x9686CB, 0xECE4FF, 0xCDBCF7, 0xAB97DE, 0x8071A8]
      case .compact: deck = [0x162651, 0x456FA8, 0x294C8C, 0x1A316A, 0x101932]
      default:
        deck =
          white
          ? [0x969DA8, 0xFFFFFF, 0xF0F2F5, 0xD5D9DF, 0x9AA1AC]
          : [0x25292F, 0x646A72, 0x484D55, 0x343940, 0x1B1E24]
      }
      let outline: Path
      if s.masterStyle || s == .performance {
        let wing: CGFloat = s == .master4 ? 5 : s == .master3 ? 10 : 14
        outline = curve(
          p(75, 12),
          [
            (p(101, 8), p(153, 23), p(167, 38)), (p(181, 55), p(179, 117), p(188, 183)),
            (p(197, 255), p(148, 285), p(93, 261)), (p(64, 249), p(wing, 221), p(wing, 199)),
            (p(wing, 180), p(wing + 4, 136), p(27, 120)), (p(37, 111), p(54, 113), p(56, 90)),
            (p(59, 52), p(53, 16), p(75, 12)),
          ])
      } else if s.ball {
        outline = curve(
          p(84, 12),
          [
            (p(143, 5), p(190, 68), p(190, 148)), (p(190, 210), p(151, 268), p(102, 268)),
            (p(53, 267), p(72, 214), p(41, 191)), (p(-5, 167), p(-3, 111), p(37, 85)),
            (p(64, 69), p(50, 19), p(84, 12)),
          ])
      } else if s == .lift {
        outline = curve(
          p(78, 14),
          [
            (p(128, -1), p(167, 58), p(181, 139)),
            (p(202, 254), p(118, 287), p(59, 256)), (p(7, 225), p(18, 141), p(49, 69)),
            (p(40, 47), p(43, 21), p(78, 14)),
          ])
      } else if s.upright {
        outline = curve(
          p(83, 15),
          [
            (p(172, -11), p(193, 79), p(183, 165)), (p(174, 256), p(100, 295), p(42, 249)),
            (p(-9, 208), p(28, 119), p(48, 79)), (p(59, 57), p(51, 25), p(83, 15)),
          ])
      } else if angular {
        let x: CGFloat = s == .ambidextrous ? 31 : 11
        outline = line([
          p(100, 10), p(152, 28), p(172, 57), p(177, 123), p(168, 150), p(175, 208), p(151, 250),
          p(120, 268), p(78, 266), p(53, 241), p(x, 205), p(x + 7, 149), p(30, 118), p(34, 52),
          p(54, 28), p(100, 10),
        ])
      } else {
        let waist: CGFloat =
          s == .diamond ? 9 : soft ? 36 : signature || s == .grip || s == .classic ? 48 : 31
        let top: CGFloat = s == .egg || s == .compact ? 20 : s == .pebble ? 32 : 24
        let foot: CGFloat =
          [.hero, .dex, .marathon, .multi, .mmo, .triathlon].contains(s)
          ? 183 : s == .diamond ? 144 : 169
        let end: CGFloat = s == .diamond ? 259 : 268
        outline = curve(
          p(100, 12),
          [
            (p(157, 12), p(202 - top, 42), p(200 - waist, 129)),
            (p(foot, 183), p(foot + 12, end), p(100, end)), (p(17, end), p(26, 192), p(waist, 129)),
            (p(top, 59), p(top, 12), p(100, 12)),
          ])
      }
      if [.wired, .signature520, .fusion, .classic, .mmo].contains(s) {
        shade(box(96, 0, 8, 25, 3), [0x121417, 0x61656A, 0x131417], p(96, 0), p(104, 0))
      }
      c.drawLayer { layer in
        layer.addFilter(.blur(radius: 6))
        layer.fill(outline.offsetBy(dx: 1, dy: 6), with: .color(.black.opacity(0.28)))
      }
      shade(outline, [0x111418, trim, 0x414950, 0x14161B, trim, 0x262B31], p(0, 0), p(195, 220))
      c.stroke(outline, with: .color(.black.opacity(0.52)), lineWidth: 1)
      let original = c
      c.clip(to: outline)
      let inset: CGFloat = bronze || s == .master2 ? 0.93 : 0.979
      let upper = outline.applying(
        CGAffineTransform(translationX: 100 * (1 - inset), y: 95 * (1 - inset)).scaledBy(
          x: inset, y: inset))
      shade(upper, deck, p(24, 105), p(184, 80))
      c.clip(to: upper)
      c.fill(
        upper,
        with: .radialGradient(
          Gradient(colors: [.white.opacity(0.18), .clear, .black.opacity(soft ? 0.09 : 0.38)]),
          center: p(121, 62), startRadius: 0, endRadius: 205))
      c.stroke(upper, with: .color(.white.opacity(0.26)), lineWidth: 2)
      if s.masterStyle || s == .performance || s.ball || s.upright {
        let x: CGFloat = s.upright ? 101 : s.ball ? 75 : 64
        let grip = curve(
          p(x, 6),
          [
            (p(x - 4, 92), p(x - 17, 167), p(x + 17, 214)),
            (p(x + 40, 244), p(136, 276), p(184, 240)),
          ])
        var panel = grip
        for point in [p(200, 290), p(-10, 290), p(-10, 0)] { panel.addLine(to: point) }
        panel.closeSubpath()
        shade(panel, [0x171A20, 0x4D5259, 0x1C2026, 0x444950], p(0, 135), p(103, 103))
        let clipped = c
        c.clip(to: panel)
        for i in 0..<32 {
          let y = CGFloat(i) * 6
          let rib = curve(
            p(-8, 64 + y),
            [(p(58, 32 + y), p(32 + y * 0.4, 224 + y * 0.26), p(146, 260 + y * 0.26))])
          c.stroke(rib, with: .color(.black.opacity(0.28)), lineWidth: 1.3)
          c.stroke(rib.offsetBy(dx: 0, dy: 1), with: .color(.white.opacity(0.12)), lineWidth: 0.8)
        }
        c = clipped
        edge(grip)
        if s == .master4 {
          let pad = curve(
            p(42, 132),
            [
              (p(17, 126), p(8, 190), p(21, 203)), (p(53, 234), p(57, 220), p(49, 178)),
              (p(45, 155), p(54, 139), p(42, 132)),
            ])
          shade(pad, [0x40454A, 0x1B1E24], p(14, 155), p(51, 192))
          edge(pad)
          for row in 0..<11 {
            for col in 0..<4 {
              c.fill(
                box(25 + CGFloat(col) * 5, 146 + CGFloat(row) * 5, 1.7, 1.7, 1),
                with: .color(.white.opacity(0.22)))
            }
          }
        }
      } else if !soft {
        for mirror in [false, true] {
          let before = c
          if mirror {
            c.translateBy(x: 200, y: 0)
            c.scaleBy(x: -1, y: 1)
          }
          let seam = curve(p(23, 32), [(p(39, 109), p(30, 195), p(65, 265))])
          var grip = seam
          grip.addLine(to: p(0, 280))
          grip.addLine(to: p(0, 0))
          shade(grip, [0x11151A, 0x393F47, 0x111419], p(16, 128), p(57, 128))
          edge(seam)
          for i in 0..<19 {
            let y = CGFloat(i) * 5
            c.stroke(
              line([p(16, 136 + y), p(55, 158 + y)]), with: .color(.white.opacity(0.09)),
              lineWidth: 1)
          }
          c = before
        }
      }
      if s == .lift {
        let band = curve(p(66, 19), [(p(96, 34), p(92, 106), p(110, 147))])
        c.stroke(band, with: .color(.black.opacity(0.4)), lineWidth: 19)
        c.stroke(band, with: .color(color(0x636970)), lineWidth: 17)
      }
      if s.masterStyle {
        let ridge = curve(p(159, 31), [(p(185, 97), p(143, 156), p(179, 219))])
        c.stroke(ridge, with: .color(.black.opacity(0.13)), lineWidth: 2)
        c.stroke(ridge.offsetBy(dx: 1, dy: 0), with: .color(.white.opacity(0.08)), lineWidth: 1)
        let recess = box(104, 29, 30, 90, 13)
        shade(recess, [0x15181D, 0x353A40, 0x474C51], p(108, 30), p(128, 120))
        edge(recess, 0.8)
      }
      let axis = s.point(.middle).x
      let split: CGFloat = s == .master4 ? 99 : soft ? 135 : s.gaming ? 116 : 102
      edge(line([p(axis, 9), p(axis, split)]))
      if !soft && !signature && s != .basic && s != .comfort {
        let start: CGFloat = s.ball ? 80 : s.upright ? 103 : s.masterStyle ? 59 : 31
        let cut =
          s == .master4 || s == .lightspeed
          ? line([p(start, 119), p(180, 91)])
          : curve(
            p(start, 119),
            [
              (p(start + 5, 124), p(axis - 18, 100), p(axis - 15, split)),
              (p(axis - 11, split + 6), p(axis + 13, split + 6), p(axis + 15, split)),
              (p(axis + 18, split - 2), p(167, 123), p(174, 118)),
            ])
        edge(cut)
      }
      if s == .proteus || s == .lightspeed || s == .fusion {
        let rail = line([p(24, 145), p(55, 110), p(69, 17), p(72, 10), p(65, 117), p(26, 167)])
        shade(rail, [0x0A0F16, 0x657383, 0x141921], p(32, 101), p(67, 111))
        edge(rail)
        for y: CGFloat in [46, 77] {
          let key = line([p(37, y + 2), p(57, y - 7), p(53, y + 17), p(34, y + 24), p(37, y + 2)])
          shade(key, [0x77818A, 0x20242A], p(35, y), p(53, y + 14))
          edge(key)
        }
        let clutch = line([p(22, 163), p(43, 149), p(49, 171), p(25, 182), p(22, 163)])
        shade(clutch, [0x5B636B, 0x1B2026], p(25, 149), p(41, 179))
        edge(clutch)
      }
      if angular || s == .egg || s == .mini || s == .aurora {
        let band = curve(p(28, 188), [(p(83, 217), p(132, 217), p(176, 178))])
        edge(band, 5)
        c.stroke(
          band,
          with: .linearGradient(
            Gradient(colors: [.cyan, .blue, .purple, .pink]), startPoint: p(32, 187),
            endPoint: p(172, 188)), lineWidth: 2.2)
      }
      if s == .vertical {
        shade(box(87, 10, 23, 160, 11), [0x767C82, 0xDDE1E2, 0x72767D], p(87, 0), p(110, 0))
        edge(box(90, 133, 17, 32, 8))
      }
      if s.ball {
        let ball = box(10, 100, 66, 66, 33)
        c.stroke(ball, with: .color(.black.opacity(0.7)), lineWidth: 7)
        let colors =
          s == .ergo
          ? [0xECECF2, 0x97979D, 0x54565D, 0x15171E]
          : s == .blueBall
            ? [0x94EFFF, 0x1086CD, 0x035193, 0x071E39] : [0xDFF4FF, 0x7AA4C7, 0x355A80, 0x142137]
        c.fill(
          ball,
          with: .radialGradient(
            Gradient(colors: colors.map(color)), center: p(30, 117), startRadius: 1, endRadius: 51))
        c.fill(box(24, 111, 17, 7, 3), with: .color(.white.opacity(0.54)))
      }
      if s == .multi || s == .mmo {
        for row in 0..<(s == .mmo ? 4 : 2) {
          for col in 0..<3 {
            let key = box(26 + CGFloat(col) * 9, 148 + CGFloat(row) * 12, 8, 10, 2)
            shade(key, [0x656971, 0x202329], p(26, 145), p(52, 188))
            edge(key, 0.8)
          }
        }
      }
      if s == .triathlon || s == .marathon {
        for n in 0..<3 {
          c.fill(
            box(55, 161 + CGFloat(n) * 8, 4, 4, 2),
            with: .color(n == 0 ? .green : .white.opacity(0.4)))
        }
      }
      if signature || s == .pop || s == .anywhere3 || s == .travel || angular {
        let spine = box(axis - 16, 26, 32, 121, 15)
        shade(
          spine, s == .pop ? [0xDCFFE2, 0x7FC8B0] : [0x1A1C20, 0x565C63], p(axis - 13, 42),
          p(axis + 11, 128))
        edge(spine)
      }
      c = original
      func roller(_ slot: LogiButtonSlot, _ width: CGFloat, _ height: CGFloat) {
        let mid = s.point(slot)
        let x = mid.x - width / 2
        let y = mid.y - height / 2
        let well = box(x - 3, y - 4, width + 6, height + 8, width / 2)
        c.fill(well, with: .color(.black.opacity(0.88)))
        edge(well)
        let wheel = box(x, y, width, height, width * 0.39)
        let silver = [0x44494F, 0xFBFBF9, 0x888F99, 0xE7EAE9, 0x555B61]
        shade(wheel, s == .pop ? [0x847122, 0xFFEB6A, 0xE8AE32] : silver, p(x, y), p(x + width, y))
        let saved = c
        c.clip(to: wheel)
        for i in stride(from: y + 2, to: y + height, by: 2.7) {
          c.stroke(
            line([p(x + 1, i), p(x + width - 1, i)]), with: .color(.black.opacity(0.4)),
            lineWidth: 1.15)
        }
        c = saved
      }
      roller(.middle, 17, 39)
      if s.masterStyle {
        shade(box(47, 74, 18, 91, 9), [0x171B21, 0x454950, 0x1C1F24], p(47, 75), p(65, 81))
        roller(.thumbWheel, 12, 25)
      }
      func key(_ slot: LogiButtonSlot, _ w: CGFloat, _ h: CGFloat) {
        let at = s.point(slot)
        let shape = box(at.x - w / 2, at.y - h / 2, w, h, min(6, w / 2))
        shade(
          shape, [0x747981, 0x32363C, 0x1A1D22], p(at.x - w / 2, at.y - h / 2),
          p(at.x + w / 2, at.y + h / 2))
        edge(shape)
      }
      if s.sideKeys {
        key(.forward, 12, 21)
        key(.back, 12, 21)
      }
      if s.hasTopKey { key(.modeShift, 14, 21) }
      if s.masterStyle { key(.gesture, 23, 9) }
      if s == .dex || s == .hero {
        let cheek = curve(p(161, 91), [(p(159, 164), p(134, 191), p(157, 234))])
        edge(cheek, 1)
      }
      if !soft && s != .basic {
        let led = box(axis - 2, 132, 4, 8, 2)
        c.fill(led, with: .color(awake ? Color.mint : Color.orange))
      }
      if let slot = highlighted {
        let at = s.point(slot)
        let focus = box(at.x - 11, at.y - 13, 22, 26, 10)
        c.fill(focus, with: .color(.orange.opacity(0.26)))
        c.stroke(focus, with: .color(.orange), lineWidth: 2)
      }
    }
  }
#endif
