import SwiftUI

struct ManualSeamView: View {
  let previous: CGImage
  let next: CGImage
  let preview: CGImage?
  @Binding var delta: Int
  let distances: [Int]
  let crowded: Bool
  let onApply: () -> Void
  let onCancel: () -> Void

  private var limit: Int { max(1, previous.height / 2) }
  private var current: Int { min(limit, max(1, delta)) }
  private var canApply: Bool { preview != nil && delta == current }

  var body: some View {
    VStack(spacing: 10) {
      HStack {
        Label("手动对齐长截图", systemImage: "rectangle.split.1x2").font(.headline)
        Spacer()
        Text("调整滚动距离，让两侧箭头之间的内容自然衔接。").font(.system(size: 12))
      }.frame(height: 28)
      HStack(spacing: 12) {
        thumbnail(previous, title: "上一帧")
        thumbnail(next, title: "当前帧")
      }.frame(height: 64)
      seam.frame(height: 180)
      HStack(spacing: 12) {
        Text("滚动距离").font(.system(size: 13, weight: .medium))
        nudge(-1)
        slider
        nudge(1)
        Text("\(current) 像素").monospacedDigit().frame(width: 86, alignment: .trailing)
      }.frame(height: 36)
      HStack(spacing: 12) {
        if distances.isEmpty {
          Text(crowded ? "相似区域过多，请拖动滑块对齐" : "左右方向键可微调 1 像素")
            .font(.system(size: 12))
        } else if distances.count == 1, let value = distances.first {
          Button(current == value ? "正在预览 \(value) 像素" : "预览 \(value) 像素") {
            adjust(value)
          }.buttonStyle(ClayButton())
            .disabled(current == value)
            .panelHint("跳到相似位置，不会自动应用")
          Text("位置相似，请核对有无重复或遗漏").font(.system(size: 12))
        } else {
          jump(back: true)
          Text("相似位置 · \(distances.count) 处").font(.system(size: 12, weight: .medium))
          jump(back: false)
          Text("请核对有无重复或遗漏").font(.system(size: 12))
        }
        Spacer()
        Button("取消", action: onCancel).buttonStyle(ClayButton()).keyboardShortcut(.cancelAction)
        Button("应用", action: onApply).buttonStyle(ClayButton(primary: true))
          .keyboardShortcut(.defaultAction).disabled(!canApply)
      }.frame(height: 32)
    }
    .padding(20).frame(width: 600, height: 420)
    .foregroundStyle(Color.ink)
    .background {
      RoundedRectangle(cornerRadius: 24, style: .continuous)
        .fill(Color.studioPanel)
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Color.studioLine, lineWidth: 0.5))
    }
  }

  private func thumbnail(_ image: CGImage, title: String) -> some View {
    HStack {
      Text(title).font(.system(size: 12, weight: .medium))
      Image(decorative: image, scale: 1).resizable().scaledToFit()
        .frame(maxWidth: .infinity, maxHeight: 52)
    }.clayRow()
      .accessibilityElement(children: .ignore).accessibilityLabel(title + "缩略图")
      .accessibilityValue("\(image.width) × \(image.height) 像素")
  }

  @ViewBuilder private var seam: some View {
    if let preview {
      // The two equally tall strips meet at mid-height. Keep markers outside the image.
      HStack(spacing: 4) {
        marker("arrowtriangle.right.fill")
        Image(decorative: preview, scale: 1).resizable().scaledToFit()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        marker("arrowtriangle.left.fill")
      }.padding(8).bed(16)
        .accessibilityElement(children: .ignore).accessibilityLabel("接缝预览")
        .accessibilityValue("上半部分为已拼画面，下半部分为当前帧，各 \(min(96, previous.height / 4)) 行")
    } else {
      Label("暂无接缝预览，请调整滚动距离或取消。", systemImage: "photo")
        .frame(maxWidth: .infinity, maxHeight: .infinity).bed(16)
    }
  }

  private func marker(_ symbol: String) -> some View {
    Image(systemName: symbol).font(.system(size: 13, weight: .bold))
      .foregroundStyle(Color.clayWarning)
      .frame(width: 14).accessibilityHidden(true)
  }

  private func nudge(_ step: Int) -> some View {
    Button {
      adjust(current + step)
    } label: {
      Image(systemName: step < 0 ? "minus" : "plus").frame(width: 12)
    }.buttonStyle(ClayButton())
      .accessibilityLabel(step < 0 ? "减少一个像素" : "增加一个像素").panelHint(step < 0 ? "减少一个像素" : "增加一个像素")
      .keyboardShortcut(step < 0 ? .leftArrow : .rightArrow, modifiers: [])
      .disabled(step < 0 ? current == 1 : current == limit)
  }

  private func jump(back: Bool) -> some View {
    // The keyboard shortcut can retain an earlier action closure. Resolve
    // the next position from the live binding on every press.
    func destination() -> Int? {
      back ? distances.last { $0 < current } : distances.first { $0 > current }
    }
    let target = destination()
    let title = back ? "上一个相似位置" : "下一个相似位置"
    return Button {
      if let value = destination() { adjust(value) }
    } label: {
      Image(systemName: back ? "chevron.left" : "chevron.right")
    }.buttonStyle(ClayIconButton())
      .keyboardShortcut(back ? .leftArrow : .rightArrow, modifiers: .option)
      .accessibilityLabel(title)
      .accessibilityValue(target.map { "\($0) 像素" } ?? "已到边界")
      .panelHint(title + (back ? "（⌥←）" : "（⌥→）"))
      .disabled(target == nil)
  }

  private func adjust(_ requested: Int) {
    let value = min(limit, max(1, requested))
    if value != delta { delta = value }
  }

  private var slider: some View {
    GeometryReader { proxy in
      let travel = max(1, proxy.size.width - 18)
      let offset = travel * CGFloat(current - 1) / CGFloat(max(1, limit - 1))
      ZStack(alignment: .leading) {
        Capsule().fill(Color.shadowClay.opacity(0.22)).frame(height: 7)
        Capsule().fill(Color.honey.gradient).frame(width: offset + 9, height: 7)
        Circle().fill(Color.cream.gradient).overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
          .frame(width: 18, height: 18).shadow(color: .shadowClay.opacity(0.55), radius: 2, y: 1)
          .offset(x: offset)
      }.frame(height: 32).contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0).onChanged { event in
            let fraction = min(1, max(0, (event.location.x - 9) / travel))
            adjust(1 + Int((fraction * CGFloat(limit - 1)).rounded()))
          })
    }.frame(height: 32)
      .accessibilityElement(children: .ignore).accessibilityLabel("滚动距离")
      .accessibilityValue("\(current) 像素，最多 \(limit) 像素")
      .accessibilityAdjustableAction { direction in
        adjust(current + (direction == .increment ? 1 : -1))
      }
  }
}
