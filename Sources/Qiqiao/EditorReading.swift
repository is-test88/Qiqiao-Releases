import SwiftUI

@MainActor @Observable final class EditorReading {
  private(set) var task: Task<Void, Never>?
  private(set) var text = ""
  private(set) var notice = ""
  private(set) var active = false

  func clear() {
    task?.cancel()
    task = nil
    active = false
    text = ""
    notice = ""
  }
  func begin(_ source: CGImage, marks: [Mark]) {
    clear()
    active = true
    task = Task {
      do {
        let output = try await ReadingWorker.run {
          guard let flat = Flatten.image(source, marks: marks) else {
            throw CocoaError(.fileReadTooLarge)
          }
          return try ClipImageReader.Inspection.text.perform(flat).reading.text
        }
        guard !Task.isCancelled else { return }
        text = output
        if output.isEmpty { notice = "没有识别到文字" }
      } catch {
        guard !Task.isCancelled else { return }
        notice = error is ReadingWorker.Failure ? "识别超时，请稍后再试" : "识别失败，请检查图片大小或清晰度"
      }
      task = nil
    }
  }
  func copy(to board: NSPasteboard) {
    guard active, task == nil, !text.isEmpty else { return }
    notice = ReadingSession.write(text, to: board) != nil ? "已复制文字" : "复制失败"
  }
}

struct EditorReadingView: View {
  let session: EditorReading
  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Label("提取文字", systemImage: "text.viewfinder").font(.headline)
        Spacer()
        Text("按当前标注和遮挡识别").font(.caption)
      }
      Group {
        if session.task != nil {
          ProgressView("正在本机识别…").controlSize(.small)
        } else if session.text.isEmpty {
          Text(session.notice)
        } else {
          ClayScroll {
            Text(verbatim: session.text).textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true).frame(
                maxWidth: .infinity, alignment: .leading)
          }
        }
      }.padding(12).frame(maxWidth: .infinity, minHeight: 116, maxHeight: 172).bed(14)
      HStack {
        Text(session.text.isEmpty ? "返回编辑后清除结果" : session.notice).font(.caption)
        Spacer()
        Button(session.task == nil ? "返回编辑" : "取消识别") { session.clear() }.keyboardShortcut(
          .cancelAction)
        Button("复制文字") { session.copy(to: .general) }.buttonStyle(ClayButton(primary: true))
          .disabled(session.text.isEmpty)
      }
    }.padding(18).frame(width: 496)
      .background(
        RoundedRectangle(cornerRadius: 23).fill(Color.cream).shadow(
          color: .shadowClay.opacity(0.4), radius: 12, y: 6)
      )
      .accessibilityElement(children: .contain)
  }
}
