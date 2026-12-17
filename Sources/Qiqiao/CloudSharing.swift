#if !QIQIAO_STORE
  import SwiftUI

  @MainActor @Observable final class CloudSharing: NSObject, NSWindowDelegate {
    struct Row: Identifiable {
      let id = UUID()
      let time = Date()
      let name: String
      let provider: CloudProvider
      var result: CloudReceipt
      var note = ""
    }
    private var window: NSWindow?
    private var job: Task<Void, Never>?
    private(set) var rows: [Row] = []
    private(set) var progress = 0.0
    private(set) var status = ""
    var busy: Bool { job != nil }
    func cancel() { job?.cancel() }
    func suspend() {
      cancel()
      window?.close()
    }
    func clear() {
      if !busy {
        rows.removeAll()
        status = ""
      }
    }

    func show(_ model: Model, files: [URL] = [], page: UUID? = nil, revision: UUID? = nil) {
      if let window {
        if files.isEmpty || window.attachedSheet != nil {
          NSApp.activate()
          window.makeKeyAndOrderFront(nil)
          return
        }
        window.close()
      }
      let batch = model.deck.pages.first { $0.id == page }.flatMap {
        ShelfDestination(files, shelf: $0.shelf)
      }
      if !files.isEmpty && batch == nil {
        model.say("文件不可用，请重新选择")
        return
      }
      let panel = Popup(
        contentRect: NSRect(x: 0, y: 0, width: 540, height: 590),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      panel.isReleasedWhenClosed = false
      panel.hidesOnDeactivate = false
      panel.dismissAction = { [weak panel] in panel?.performClose(nil) }
      panel.title = "暂存架 · 云分享"
      panel.delegate = self
      panel.contentMinSize = NSSize(width: 500, height: 420)
      panel.contentView = NSHostingView(
        rootView: CloudPanel(model: model, batch: batch, page: page, revision: revision))
      window = panel
      panel.center()
      NSApp.activate()
      panel.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
      window?.contentView = nil
      window = nil
    }
    func start(
      _ request: CloudRequest, batch: ShelfDestination, model: Model, page: UUID?, revision: UUID?
    ) {
      guard !busy else { return }
      guard revision == model.deck.fileRevision,
        let shelf = model.deck.pages.first(where: { $0.id == page })?.shelf,
        batch.files.count == 1, batch.stillAvailable(in: shelf), !model.shelfTrash.busy,
        !model.shelfActionRunner.busy
      else {
        status = "暂存架已变化或正在操作，请关闭后重新选择"
        return
      }
      let row = Row(
        name: batch.files[0].lastPathComponent, provider: request.service,
        result: CloudReceipt(detail: "等待服务确认"))
      rows.insert(row, at: 0)
      progress = 0
      status = "关窗后继续处理，可在暂存架菜单查看云分享进度"
      job = Task { [self] in
        defer { job = nil }
        do {
          let result = try await request.publish(
            batch,
            progress: { [weak self] fraction in
              Task { @MainActor in
                guard let self, self.busy, self.rows.first?.id == row.id else { return }
                self.progress = max(self.progress, fraction)
              }
            }, staged: { [weak self] receipt in await self?.stage(receipt) })
          rows[0].result = result
          progress = 1
          status = "请查看分享结果，链接需手动复制"
        } catch {
          let reason = (error as? CloudRequest.Failure)?.errorDescription ?? "请先到云端检查分享结果，再决定是否重试"
          status = Task.isCancelled ? "已停止等待，云端可能仍保留副本或分享" : reason
          rows[0].note = status
          if rows[0].result.detail == "等待服务确认" { rows[0].result.detail = "请到云端查看结果" }
        }
      }
    }
    private func stage(_ receipt: CloudReceipt) {
      rows[0].result = receipt
      status = "副本已上传，正在设置分享权限"
    }
    func revoke(_ id: UUID) {
      guard !busy, let index = rows.firstIndex(where: { $0.id == id }),
        let undo = rows[index].result.undo
      else { return }
      status = "正在撤销分享"
      progress = 0
      job = Task {
        defer { job = nil }
        do {
          try await undo()
          rows[index].result = CloudReceipt(detail: "已撤销分享")
          status = "不会收回已下载的副本"
        } catch { status = "已保留记录，请到云端检查是否已撤销" }
      }
    }
  }

  private struct CloudPanel: View {
    let model: Model
    let batch: ShelfDestination?
    let page: UUID?
    let revision: UUID?
    @State private var input = CloudRequest()
    @State private var confirm = false
    @State private var remove: CloudSharing.Row?
    @State private var forget = false
    @State private var copied = ""
    private var cloud: CloudSharing { model.cloudSharing }

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          if let batch {
            Text(batch.files[0].lastPathComponent).font(.headline).lineLimit(2)
            VStack(alignment: .leading, spacing: 9) {
              Picker("服务", selection: Binding(get: { input.service }, set: { service in
                if input.service != service { input = CloudRequest(service: service) }
              })) {
                ForEach(CloudProvider.allCases, id: \.self) { Text($0.rawValue) }
              }
              fields
              Text(input.access).font(.callout)
              Button(input.service == .apple ? "发布临时链接…" : "上传并分享…") { confirm = true }
                .alert("确认交给 " + input.service.rawValue + "？", isPresented: $confirm) {
                  Button("确认分享") {
                    cloud.start(input, batch: batch, model: model, page: page, revision: revision)
                    input = CloudRequest(service: input.service)
                  }
                  Button("取消", role: .cancel) {}
                } message: {
                  Text(
                    batch.files[0].path + "\n" + input.access + "\n" + destination
                      + "\n云端可能保留副本。撤销分享、清除记录或退出七巧后，将清除本机的撤销凭据。")
                }
            }.disabled(cloud.busy)
          }
          if cloud.busy {
            HStack {
              ProgressView(value: cloud.progress)
              Button("停止等待") { cloud.cancel() }
            }
          }
          Text(cloud.status).foregroundStyle(.secondary)
          Divider()
          HStack {
            Text("本次运行的分享记录").font(.headline)
            Spacer()
            Button("清除本机记录…") { forget = true }.disabled(cloud.busy || cloud.rows.isEmpty)
              .alert("清除后无法在这里撤销，云端内容仍会保留", isPresented: $forget) {
                Button("清除", role: .destructive) {
                  cloud.clear()
                  copied = ""
                }
                Button("取消", role: .cancel) {}
              }
          }
          Text(copied.isEmpty ? "退出七巧后分享记录将清空。没有撤销按钮时，请到云端管理。" : copied).font(.caption)
          ForEach(cloud.rows) { row in
            VStack(alignment: .leading, spacing: 5) {
              Text(row.time.formatted() + " · " + row.provider.rawValue + " · " + row.name).bold()
              Text(row.result.detail)
              if !row.note.isEmpty { Text(row.note) }
              HStack {
                if let link = row.result.link {
                  Button("复制链接") {
                    let board = NSPasteboard.general
                    let version = board.clearContents()
                    if board.setString(link.absoluteString, forType: .string),
                      board.changeCount == version
                    {
                      model.markCopy(version: version)
                      copied = "已复制 " + row.name + " 的链接"
                    } else {
                      copied = "剪贴板已变化，请检查链接或重新复制"
                    }
                  }
                }
                if row.result.undo != nil {
                  Button("撤销…") { remove = row }.disabled(cloud.busy)
                }
              }
            }
            Divider()
          }
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
      }.alert(item: $remove) { row in
        let delete = row.provider == .s3 || row.provider == .imgur
        return Alert(
          title: Text(delete ? "删除云端文件？" : "撤销分享并保留云端副本？"),
          message: Text(row.provider.rawValue + " · " + row.name),
          primaryButton: .destructive(Text("确认撤销")) { cloud.revoke(row.id) },
          secondaryButton: .cancel())
      }
    }

    private var destination: String {
      if input.service == .next {
        return input.server
          + (input.recipient.isEmpty && !input.password.isEmpty ? " · 使用链接密码" : "")
      }
      if input.service == .s3, let url = URL(string: input.server) {
        return (url.host ?? "") + url.path
      }
      return input.title
    }

    @ViewBuilder private var fields: some View {
      switch input.service {
      case .apple: Text("仅发布已在 iCloud Drive 的文件，不搬移原件。")
      case .s3:
        SecureField("预签名 PUT 地址", text: $input.server)
        SecureField("同对象 GET 地址", text: $input.readURL)
        SecureField("可选，同对象 DELETE 地址", text: $input.deleteURL)
        Text("仅 AWS S3 SigV4。上传要求对象尚不存在。预签名地址请勿公开。").font(.caption)
      default:
        TextField("分享标题或副本名（可选）", text: $input.title)
        if input.service == .next {
          TextField("Nextcloud HTTPS 根地址", text: $input.server)
            .onChange(of: input.server) { input.token = "" }
          TextField("账号", text: $input.account)
          TextField("接收人账号（留空为公开链接）", text: $input.recipient)
          if input.recipient.isEmpty { SecureField("可选，链接密码", text: $input.password) }
          Picker("有效期", selection: $input.days) {
            ForEach([0, 1, 3, 7, 30], id: \.self) { Text($0 == 0 ? "服务默认" : "\($0) 天") }
          }
        }
        SecureField(
          input.service == .imgur ? "Imgur Client ID" : input.service == .next ? "应用密码" : "本次访问令牌",
          text: $input.token)
        if input.service == .dropbox { Toggle("直接下载链接", isOn: $input.download) }
        Text("仅一份已下载的普通文件，最大 32 MiB。").font(.caption)
      }
    }
  }
#endif
