import SwiftUI

enum StudioAppearance: String, CaseIterable {
  case light = "始终浅色", system = "跟随系统", dark = "始终深色"
  static let key = "studio.appearance.v1"

  @MainActor static func apply(_ choice: Self) {
    NSApp.appearance = choice == .system ? nil : NSAppearance(named: choice == .light ? .aqua : .darkAqua)
  }
}

struct StudioAppearancePicker: View {
  @AppStorage(StudioAppearance.key) private var appearance = StudioAppearance.light
  var body: some View {
    Picker("外观", selection: $appearance) {
      ForEach(StudioAppearance.allCases, id: \.self) { Text($0.rawValue) }
    }.pickerStyle(.segmented).labelsHidden()
      .onChange(of: appearance) { _, choice in StudioAppearance.apply(choice) }
  }
}

struct FoldMark: View {
  var size: CGFloat = 14
  var body: some View {
    Path { p in
      p.move(to: .zero)
      p.addLine(to: CGPoint(x: size, y: 0))
      p.addLine(to: CGPoint(x: size, y: size))
      p.closeSubpath()
    }.fill(Color.foldOrange).frame(width: size, height: size)
      .allowsHitTesting(false).accessibilityHidden(true)
  }
}

// Major marks share equal space. Interpolate whole values between them.
struct ScaleStops {
  let values: [Int]
  func position(_ value: Int) -> CGFloat {
    let i = values.lastIndex(where: { $0 <= value }) ?? 0
    guard i < values.count - 1 else { return CGFloat(i) }
    return CGFloat(i) + CGFloat(max(0, value - values[i])) / CGFloat(values[i + 1] - values[i])
  }
  func value(at position: CGFloat) -> Int {
    let x = min(CGFloat(values.count - 1), max(0, position))
    let i = min(Int(x), values.count - 2)
    return values[i] + Int(((x - CGFloat(i)) * CGFloat(values[i + 1] - values[i])).rounded())
  }
}

struct StudioScale: View {
  let name: String
  let labels: [String]
  @Binding var index: Int
  var readout = false
  var marks: [Int]? = nil
  var valueLabel: String? = nil
  var onCommit: (() -> Void)? = nil
  @State private var grabOffset: CGFloat?
  var body: some View {
    let stops = ScaleStops(values: marks ?? Array(labels.indices))
    let inactive = index < stops.values[0]
    VStack(spacing: 1) {
      GeometryReader { proxy in
        let span = max(1, proxy.size.width - 50)
        let unit = span / CGFloat(labels.count - 1)
        let x = stops.position(index) * unit
        ZStack(alignment: .leading) {
          // Batch all ticks in one path without starting a Canvas renderer.
          Path { path in
            let steps = (labels.count - 1) * 10
            for i in 0...steps {
              let h: CGFloat = i % 10 == 0 ? 17 : i % 5 == 0 ? 12 : 7
              let position = span * CGFloat(i) / CGFloat(steps)
              path.addRect(CGRect(x: position, y: (20 - h) / 2, width: 1, height: h))
            }
          }.fill(Color.studioDetail.opacity(0.35)).frame(width: span, height: 20)
          Capsule().fill(Color.studioDetail.opacity(0.26)).frame(width: span, height: 5)
          Capsule().fill(Color.foldOrange.gradient).frame(width: x, height: 5)
          ForEach(0..<labels.count, id: \.self) { i in
            Circle().fill(stops.values[i] <= index ? Color.white : Color.studioDetail)
              .frame(width: 3, height: 3).offset(x: CGFloat(i) * unit - 1.5)
          }
          if !inactive {
            RoundedRectangle(cornerRadius: 6).fill(Color.studioPanel.gradient).frame(
              width: readout ? 50 : 26, height: 21
            )
              .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.studioAccent, lineWidth: 1.4))
              .overlay {
              if readout {
                Text(valueLabel ?? labels[stops.values.firstIndex(of: index) ?? 0]).font(.caption.bold()).foregroundStyle(Color.studioAccent)
              } else {
                HStack(spacing: 3) {
                  ForEach(0..<3) { _ in Capsule().fill(Color.studioAccent).frame(width: 1.5, height: 9) }
                }
              }
              }
            .shadow(color: .black.opacity(0.18), radius: 2, y: 1).offset(x: x - (readout ? 25 : 13))
          }
        }.padding(.horizontal, 25).frame(maxHeight: .infinity)
          .contentShape(Rectangle())
          .gesture(DragGesture(minimumDistance: 0).onChanged { event in
            let delta = event.startLocation.x - 25 - x
            let offset = grabOffset ?? (readout && !inactive && abs(delta) <= 25 ? delta : 0)
            if grabOffset == nil { grabOffset = offset }
            let next = stops.value(at: (event.location.x - 25 - offset) / unit)
            if index != next { index = next }
          }.onEnded { _ in grabOffset = nil; onCommit?() })
          .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue(valueLabel ?? labels[stops.values.firstIndex(of: index) ?? 0])
          .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: index = min(stops.values.last!, index + 1)
            case .decrement: index = inactive ? stops.values.last! : max(stops.values[0], index - 1)
            @unknown default: return
            }
            onCommit?()
          }
      }.frame(height: 26)
      HStack(spacing: 0) {
        ForEach(labels.indices, id: \.self) { i in
          if i > 0 { Spacer(minLength: 1) }
          Button { index = stops.values[i]; onCommit?() } label: {
            VStack(spacing: 4) {
              Capsule().frame(width: 1.5, height: 5).opacity(readout && stops.values[i] == index ? 0 : 1)
              Text(labels[i]).font(.system(size: 12, weight: stops.values[i] == index ? .semibold : .regular))
                .opacity(readout && stops.values[i] == index ? 0 : 1)
            }.frame(width: 50).contentShape(Rectangle())
          }.buttonStyle(.plain)
            .foregroundStyle(stops.values[i] == index ? Color.studioAccent : Color.studioDetail)
            .accessibilityAddTraits(stops.values[i] == index ? .isSelected : [])
        }
      }
    }.frame(maxWidth: .infinity)
  }
}

struct CycleStyleChooser: View {
  @Binding var style: CycleStyle
  let apps: Bool

  var body: some View {
    HStack(spacing: 20) {
      HStack(spacing: 8) {
        ForEach(0..<3) { i in
          HStack(spacing: 6) {
            if style != .title {
              Image(systemName: ["folder.fill", "safari.fill", "calendar"][i])
                .font(.system(size: style == .icon ? 23 : 16))
            }
            if style != .icon {
              VStack(alignment: .leading, spacing: 5) {
                Capsule().frame(width: style == .detail ? 38 : 56, height: 4)
                if style == .detail { Capsule().opacity(0.46).frame(width: 24, height: 3) }
              }
            }
          }.padding(.horizontal, 8).frame(height: 40)
            .foregroundStyle(i == 1 ? Color.studioAccent : Color.studioDetail)
            .background { if i == 1 { StudioGlass(surface: .selection) } }
        }
      }.frame(maxWidth: .infinity).frame(height: 64)
        .background(Color.studioPanel, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.studioLine))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 8) {
        Text("切换器样式 · 示意").font(.callout).foregroundStyle(Color.studioDetail)
        Picker("切换器样式", selection: $style) {
          Text("完整列表").tag(CycleStyle.detail)
          Text(apps ? "仅应用名" : "仅标题").tag(CycleStyle.title)
          Text("仅图标").tag(CycleStyle.icon)
        }.pickerStyle(.segmented).labelsHidden().frame(width: 242)
      }
    }
  }
}
