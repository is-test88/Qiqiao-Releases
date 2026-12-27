import SwiftUI

extension EditorColor {
  fileprivate var swatch: Color {
    Color(
      .sRGB, red: Double(red) / 255, green: Double(green) / 255,
      blue: Double(blue) / 255, opacity: Double(alpha) / 255)
  }
}

struct ClipColorSwatch: View {
  static let nativeHint = "原生颜色已转为 8 位 sRGB。按原格式复制可保留颜色和 HEX，复制纯文本只保留 HEX。"
  let color: EditorColor
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
    ZStack {
      if color.alpha < 255 {
        TransparencyTiles(minimumSide: 5).fill(.gray.opacity(0.38)).background(.white).clipped()
      }
      color.swatch
    }.clipShape(shape)
      // White and black samples must remain visible on matching surfaces.
      .overlay(shape.strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
      .accessibilityElement(children: .ignore).accessibilityLabel("颜色 " + color.text(.hex))
      .help(color.text(.hex) + "\n" + color.text(.rgb))
  }
}

struct ClipColorControls: View {
  @Binding var draft: ClipDraft
  @GestureState private var preview: EditorColor?
  var body: some View {
    let color = preview ?? draft.color
    HStack(spacing: 14) {
      if let color {
        ClipColorSwatch(color: color).frame(width: 38, height: 38)
        ForEach(ClipColor.Channel.allCases, id: \.self) { channel in
          VStack(spacing: 2) {
            HStack {
              Text(channel.rawValue)
              Spacer()
              Text(String(channel.read(color))).monospacedDigit()
            }.font(.caption)
            track(channel, color)
          }
        }
      } else {
        Text("支持 #RGB、#RGBA、#RRGGBB、#RRGGBBAA、rgb() 和 rgba()")
          .font(.caption).foregroundStyle(Color.clayCaption)
        Spacer()
      }
    }.frame(height: 40)
  }

  private func track(_ channel: ClipColor.Channel, _ color: EditorColor) -> some View {
    let value = channel.read(color)
    let base = channel == .alpha ? color : ClipColor.Channel.alpha.setting(255, in: color)
    func commit(_ updated: EditorColor) { draft.replace(updated.text(draft.colorFormat)) }
    return GeometryReader { proxy in
      let width = max(1, proxy.size.width - 14)
      let updated: (CGFloat) -> EditorColor = { x in
        channel.setting(Int(((x - 7) * 255 / width).rounded()), in: color)
      }
      ZStack(alignment: .leading) {
        Capsule().fill(
          LinearGradient(
            colors: [
              channel.setting(0, in: base).swatch,
              channel.setting(255, in: base).swatch,
            ], startPoint: .leading, endPoint: .trailing)
        )
        .frame(height: 9).background(.white, in: Capsule()).overlay(
          Capsule().strokeBorder(.black.opacity(0.15)))
        Circle().fill(.white).overlay(Circle().strokeBorder(.black.opacity(0.45), lineWidth: 1))
          .frame(width: 14, height: 14)
          .offset(x: width * CGFloat(value) / 255)
      }.frame(height: 20).contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0)
            .updating($preview) { event, state, _ in state = updated(event.location.x) }
            .onEnded { commit(updated($0.location.x)) })
    }.frame(height: 20)
      .accessibilityElement(children: .ignore).accessibilityLabel(channel.rawValue)
      .accessibilityValue("\(value) / 255")
      .accessibilityAdjustableAction { direction in
        commit(channel.setting(value + (direction == .increment ? 1 : -1), in: color))
      }
  }
}
