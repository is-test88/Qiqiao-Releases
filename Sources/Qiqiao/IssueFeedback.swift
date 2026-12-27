import AppKit
import SwiftUI

struct IssueDraft: Codable, Equatable {
  static let kinds = ["功能异常", "体验建议", "功能需求", "其他"]
  var id = UUID()
  var kind = kinds[0]
  var title = ""
  var detail = ""
  var environment: String? = IssueDraft.system
  var images: [Data] = []

  var hasContent: Bool { !title.isEmpty || !detail.isEmpty || !images.isEmpty }
  var prompt: String {
    switch kind {
    case "体验建议": "哪一步让你停了下来？你希望它怎么做？"
    case "功能需求": "你想完成什么？现在通常怎么做？"
    case "其他": "还有什么想让我们知道的？"
    default: "做了哪几步？原本期待什么，实际发生了什么？"
    }
  }

  var valid: Bool { correction == nil }
  var correction: String? {
    guard Self.kinds.contains(kind) else { return "请选择反馈类型" }
    guard images.count <= FeedbackImage.limit,
      images.allSatisfy({ !$0.isEmpty && $0.count <= FeedbackImage.maxBytes }) else { return "请检查所选截图" }
    if title.utf16.count > 80 { return "请缩短标题" }
    if detail.utf16.count > 3000 { return "请缩短正文" }
    if title.contains(where: \.isNewline) { return "标题只能有一行" }
    if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请填写标题" }
    if detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请补充详细描述" }
    return nil
  }

  static var system: String {
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? "开发版"
    let build = info?["CFBundleVersion"] as? String ?? "本地"
    let os = ProcessInfo.processInfo.operatingSystemVersion
    let arch = NSRunningApplication.current.executableArchitecture == NSBundleExecutableArchitectureARM64
      ? "Apple 芯片" : "x86_64"
    return "七巧 \(version) (\(build))，macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)，\(arch)"
  }
}

struct IssueReceipt: Decodable {
  let number: Int
}

private final class FeedbackTransport: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest,
                  completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

enum IssueService {
  static var endpoint: URL? {
    #if PREVIEW_FIXTURES
    if let port = ProcessInfo.processInfo.environment["QIQIAO_FEEDBACK_TEST_PORT"].flatMap(UInt16.init) {
      return URL(string: "http://127.0.0.1:\(port)/v1/feedback")
    }
    #endif
    #if QIQIAO_STORE
    return nil
    #else
    return URL(string: "https://qiqiao-azx.pages.dev/v1/feedback")
    #endif
  }

  enum Failure: Error { case invalid, busy, limited, unavailable }

  static func receipt(_ status: Int, _ data: Data) throws -> IssueReceipt {
    switch status {
    case 400, 413: throw Failure.invalid
    case 409: throw Failure.busy
    case 429: throw Failure.limited
    case 200:
      guard let receipt = try? JSONDecoder().decode(IssueReceipt.self, from: data),
        receipt.number > 0 else { throw Failure.unavailable }
      return receipt
    default: throw Failure.unavailable
    }
  }

  static func submissionBody(_ draft: IssueDraft) throws -> Data {
    guard draft.valid else { throw Failure.invalid }
    // The publish action belongs to the request, never to a saved draft.
    struct Submission: Encodable {
      let id: UUID
      let kind, title, detail: String
      let environment: String?
      let images: [Data]
      let publish = true
    }
    return try JSONEncoder().encode(Submission(id: draft.id, kind: draft.kind, title: draft.title,
      detail: draft.detail, environment: draft.environment, images: draft.images))
  }

  static func send(_ draft: IssueDraft) async throws -> IssueReceipt {
    guard draft.valid else { throw Failure.invalid }
    guard let endpoint else { throw Failure.unavailable }
    var request = URLRequest(url: endpoint, timeoutInterval: 40)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try submissionBody(draft)
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    let (data, response) = try await session.data(for: request, delegate: FeedbackTransport())
    return try receipt((response as? HTTPURLResponse)?.statusCode ?? 0, data)
  }
}

@MainActor @Observable final class IssueComposer {
  var draft = IssueDraft()
  var sending = false
  var loadingImages = false
  var receipt: IssueReceipt?
  var error: String?

  func submit() async {
    guard !sending, !loadingImages, draft.valid, receipt == nil else { return }
    sending = true
    error = nil
    defer { sending = false }
    do {
      receipt = try await IssueService.send(draft)
      draft = IssueDraft()
    } catch IssueService.Failure.limited {
      error = "发送较频繁，请稍后重试。"
    } catch IssueService.Failure.busy {
      error = "正在核对上次发送的反馈，请稍后重试。"
    } catch IssueService.Failure.invalid {
      error = "请检查字数和特殊字符后重试。"
    } catch {
      self.error = "暂时无法确认发送结果。草稿已保留，请稍后重试。"
    }
  }
}

struct IssueFeedbackSheet: View {
  @Bindable var composer: IssueComposer
  let chooseImages: () -> Void
  let copyNumber: (String) -> Bool
  @State private var preview: NSImage?
  @State private var copied: Bool?
  @State private var waiting = false
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let preview {
        Image(nsImage: preview).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
        HStack {
          Button("返回反馈") { self.preview = nil }.keyboardShortcut(.cancelAction)
          Spacer()
        }
      } else if let receipt = composer.receipt {
        let number = "#\(receipt.number)"
        HStack(spacing: 14) {
          VStack(alignment: .leading, spacing: 5) {
            Text("反馈已发送").font(.headline)
            Text("反馈编号 " + number).monospacedDigit().textSelection(.enabled)
          }
          Spacer()
          Button { copied = copyNumber(number) } label: {
            Label(copied == true ? "已复制" : "复制编号", systemImage: copied == true ? "checkmark" : "doc.on.doc")
          }
        }.padding(14).background(Color.studioAccent.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        HStack {
          if copied == false {
            Text("未能复制，请选中编号后按 ⌘C。").font(.callout).foregroundStyle(Color.studioDetail)
          }
          Spacer()
          Button("关闭") { dismiss() }.keyboardShortcut(.defaultAction)
        }
      } else {
        Text("问题反馈").font(.title2.bold())
        Group {
          Picker("反馈类型", selection: $composer.draft.kind) {
            ForEach(IssueDraft.kinds, id: \.self) { Text($0).tag($0) }
          }.pickerStyle(.segmented)
          HStack {
            TextField("反馈标题", text: $composer.draft.title)
              .textFieldStyle(.roundedBorder)
            Text("\(composer.draft.title.utf16.count)/80").font(.caption).foregroundStyle(.secondary)
              .frame(minWidth: 44, alignment: .trailing)
              .opacity(composer.draft.title.utf16.count >= 60 ? 1 : 0)
          }
          HStack {
            Text("详细描述").font(.headline)
            Spacer()
            if composer.draft.detail.utf16.count >= 2800 {
              Text("\(composer.draft.detail.utf16.count)/3000")
                .font(.caption).foregroundStyle(.secondary)
            }
          }
          TextEditor(text: $composer.draft.detail)
            .font(.body).padding(6).scrollContentBackground(.hidden)
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            .overlay(alignment: .topLeading) {
              if composer.draft.detail.isEmpty {
                Text(composer.draft.prompt).foregroundStyle(Color.secondary)
                  .padding(.horizontal, 11).padding(.vertical, 7)
                  .allowsHitTesting(false).accessibilityHidden(true)
              }
            }
            .frame(minHeight: 80, maxHeight: .infinity).accessibilityLabel("反馈正文").accessibilityHint(composer.draft.prompt)
          FeedbackImages(composer: composer, choose: chooseImages) { preview = $0 }
          Toggle("附上运行环境（" + IssueDraft.system + "）", isOn: Binding(
            get: { composer.draft.environment != nil },
            set: { composer.draft.environment = $0 ? IssueDraft.system : nil }))
          if !composer.draft.images.isEmpty {
            Text("发送前请遮挡截图中的个人信息和密码。")
              .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
        }.disabled(composer.sending)
        if let message = composer.error {
          Label(message, systemImage: "exclamationmark.circle")
            .foregroundStyle(Color.studioAccent).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
          Button(composer.draft.hasContent ? "稍后继续" : "取消") { dismiss() }.keyboardShortcut(.cancelAction)
            .help("本次运行期间保留草稿，退出七巧后清除")
          Spacer()
          if composer.sending {
            if waiting { Text("还在等待回执").font(.caption).foregroundStyle(Color.studioDetail) }
            ProgressView().controlSize(.small).accessibilityLabel("正在发送反馈")
          } else if composer.draft.hasContent, let correction = composer.draft.correction {
            Text(correction).font(.callout).foregroundStyle(Color.studioDetail)
          }
          Button(composer.sending ? "正在发送…" : "发送给开发者") {
            Task { await composer.submit() }
          }.buttonStyle(.borderedProminent).disabled(!composer.draft.valid || composer.sending || composer.loadingImages)
        }.disabled(composer.sending || composer.loadingImages)
      }
    }
    .padding(20).frame(width: 540, height: composer.receipt == nil ? 496 : nil)
    .task(id: composer.sending) {
      waiting = false
      guard composer.sending else { return }
      do { try await Task.sleep(for: .seconds(4)) } catch { return }
      if composer.sending && !Task.isCancelled { waiting = true }
    }
    .interactiveDismissDisabled(composer.sending || composer.loadingImages)
  }
}
