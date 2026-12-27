import SwiftUI

struct ClipMigrationView: View {
  let model: Model
  let flow: ClipMigration
  let close: () -> Void

  private var persistence: String {
    let storage = model.historyStorage
    if flow.exporting && !storage.error.isEmpty { return "仅导出当前记录和收藏板，原存档不变" }
    if !storage.enabled { return "本机历史未保存，退出即清空" }
    if storage.locked || !storage.error.isEmpty { return "本机历史保存异常，请检查设置" }
    return "本机已开启历史加密保存"
  }

  private func leave() {
    guard !flow.busy else { return }
    flow.reset()
    close()
  }

  var body: some View {
    VStack(spacing: 7) {
      HStack(spacing: 10) {
        if !flow.applied {
          Button(action: leave) { Label("返回", systemImage: "chevron.left") }.disabled(flow.busy)
        }
        Label(
          flow.applied ? "迁移完成" : flow.exporting ? "加密导出" : flow.archive == nil ? "导入剪贴板" : "合并预览",
          systemImage: flow.exporting ? "lock.doc" : "square.and.arrow.down"
        )
        .font(.headline).accessibilityAddTraits(.isHeader)
        Spacer()
        if flow.restoredFolder != nil {
          Button {
            flow.reveal()
          } label: {
            Label("查看恢复文件夹", systemImage: "folder")
          }.fixedSize().disabled(flow.busy)
            .accessibilityHint("在访达中显示已恢复附件所在的文件夹")
        }
        Text(persistence).fixedSize()
      }
      ClayScroll {
        VStack(alignment: .leading, spacing: 7) {
          if flow.applied {
            Label(flow.message.isEmpty ? "已完成" : flow.message, systemImage: "checkmark.circle.fill")
              .font(.headline).fixedSize(horizontal: false, vertical: true)
            if let preview = flow.preview, !flow.exporting { summary(preview) }
          } else if flow.exporting {
            exportFields
          } else if let archive = flow.archive {
            HStack(spacing: 10) {
              scope(archive.boards)
              fileName
              Button("重选文件…") { flow.choose() }.fixedSize()
            }
            if let preview = flow.preview { summary(preview) }
          } else {
            importFields
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(4).disabled(flow.busy)
      }
      if flow.applied {
        HStack {
          if flow.canUndo {
            Text(
              flow.restoredFolder == nil
                ? "仅在此页且本机历史未变时可撤销。"
                : "历史未变时可在此页撤销合并，已恢复的文件会保留。")
            Spacer()
            Button("撤销合并") { flow.undo(model) }.fixedSize()
              .accessibilityHint("仅恢复合并前的本机历史，不删除已恢复的附件")
          } else {
            Spacer()
          }
          Button("完成", action: leave).buttonStyle(ClayButton(primary: true))
        }.disabled(flow.busy)
      } else {
        HStack(spacing: 10) {
          if flow.busy { ProgressView().controlSize(.small).accessibilityLabel("处理中") }
          Text(feedback).lineLimit(2).help(feedback).accessibilityLabel(feedback)
            .frame(maxWidth: .infinity, alignment: .leading)
          primary.buttonStyle(ClayButton(primary: true)).fixedSize().disabled(flow.busy)
        }.frame(minHeight: 30).layoutPriority(1)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .font(.system(size: 12)).foregroundStyle(Color.ink).buttonStyle(ClayButton())
    .onExitCommand(perform: leave)
    .onChange(of: flow.archive != nil) { _, loaded in
      if loaded && !flow.applied && flow.preview == nil { flow.plan(model) }
    }
    .onChange(of: model.historyGeneration) { _, _ in flow.checkRevision(model) }
    .onChange(of: model.historyStorage.enabled) { _, _ in flow.checkRevision(model) }
    .onChange(of: flow.message) { _, message in
      if !message.isEmpty { AccessibilityNotification.Announcement(message).post() }
    }
  }

  private var feedback: String {
    if !flow.message.isEmpty { return flow.message }
    if flow.busy { return "正在处理，请稍候…" }
    if flow.exporting {
      if flow.password.utf8.count > 1024 { return "密码太长，请缩短到 1024 字节以内。" }
      if !flow.password.isEmpty && flow.password.allSatisfy({ $0.isWhitespace }) {
        return "密码不能全是空白字符。"
      }
      if !flow.confirmation.isEmpty && !flow.password.utf8.elementsEqual(flow.confirmation.utf8) {
        return "两次输入的密码不一致"
      }
      if flow.password.count < 12 { return "密码至少 12 个字符。请妥善保管，忘记后无法恢复导出文件。" }
      return "请妥善保管密码，忘记后无法恢复导出文件。"
    }
    if flow.archive != nil {
      if !flow.importNote.isEmpty { return flow.importNote + " 确认后合并。" }
      if flow.restoreCount > 0 {
        return "将在所选目录下新建文件夹，恢复 \(flow.restoreCount) 个附件。撤销只恢复历史，文件会保留。"
      }
      return "确认后才会合并。超出本机容量时整批不导入。"
    }
    return "只导入可信来源的文件。解锁后可选择收藏板并预览。"
  }

  @ViewBuilder private var primary: some View {
    if flow.exporting {
      Button("选择保存位置…") { flow.save(model) }
        .disabled(
          flow.password.count < 12 || flow.password.utf8.count > 1024
            || flow.password.allSatisfy({ $0.isWhitespace })
            || !flow.password.utf8.elementsEqual(flow.confirmation.utf8))
    } else if flow.archive != nil {
      if let result = flow.preview {
        Button(flow.restoreCount > 0 ? "选位置并合并…" : "确认合并") { flow.apply(model) }
          .disabled(result.added == 0 && result.newBoards == 0)
      } else {
        Button("重新预览") { flow.plan(model) }
      }
    } else if flow.fileName.isEmpty {
      Button("从数据库导入…") { flow.chooseDatabase() }
      Button("七巧备份…") { flow.choose() }
    } else {
      Button("解锁并预览") { flow.unlock() }.disabled(flow.password.isEmpty)
    }
  }

  private var fileName: some View {
    Label(flow.fileName, systemImage: "doc").lineLimit(1).truncationMode(.middle)
      .frame(maxWidth: .infinity, alignment: .leading).help(flow.fileName)
  }

  @ViewBuilder private var exportFields: some View {
    @Bindable var flow = flow
    HStack(spacing: 10) {
      scope(model.history.boards)
      AttachmentSelection(model: model, flow: flow)
    }
    Text("默认只保存文件位置。只打包你选择授权的附件，切换范围会清空选择。")
      .font(.caption).fixedSize(horizontal: false, vertical: true)
    HStack(spacing: 12) {
      password("设置密码（至少 12 个字符）", $flow.password)
      password("再次输入密码", $flow.confirmation)
    }
  }

  @ViewBuilder private var importFields: some View {
    @Bindable var flow = flow
    if flow.fileName.isEmpty {
      Label("选择七巧加密备份或兼容的数据库副本", systemImage: "lock.doc").font(.headline)
      Text("可以导入全部记录或指定收藏板。未打包的文件只保留原位置，换机后可能无法打开。")
        .fixedSize(horizontal: false, vertical: true)
    } else {
      HStack {
        fileName
        Button("重选文件…") { flow.choose() }.fixedSize()
      }.clayRow()
      password("输入导出时设置的密码", $flow.password)
    }
  }

  private func password(_ label: String, _ text: Binding<String>) -> some View {
    HStack {
      Image(systemName: "lock").accessibilityHidden(true)
      SecureField(label, text: text).textFieldStyle(.plain).accessibilityLabel(label)
    }.padding(.horizontal, 10).frame(height: 32).bed(11)
  }

  private func scope(_ boards: [ClipBoard]) -> some View {
    let name =
      flow.boardID == nil
      ? "全部记录和收藏板"
      : boards.first { $0.id == flow.boardID }?.name ?? "请重新选择"
    return Menu {
      Picker(
        "来源范围",
        selection: Binding<UUID?>(
          get: { flow.boardID },
          set: { next in
            guard !flow.busy, next != flow.boardID else { return }
            if flow.exporting { flow.clearFiles() }
            flow.boardID = next
            if !flow.exporting { flow.plan(model) }
          })
      ) {
        Text("全部记录和收藏板").tag(nil as UUID?)
        ForEach(boards) { board in Text(verbatim: board.name).tag(Optional(board.id)) }
      }.pickerStyle(.inline)
    } label: {
      Label(name, systemImage: "folder").lineLimit(1).truncationMode(.middle)
    }.clayMenu().frame(width: 204)
      .accessibilityLabel(flow.exporting ? "导出范围" : "导入来源范围")
      .accessibilityValue(name).help(name)
  }

  private func summary(_ result: ClipMerge) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 16) {
        Text("新增 \(result.added) 条记录").fontWeight(.semibold)
        if result.newBoards > 0 { Text("新建 \(result.newBoards) 个收藏板") }
        if result.duplicates > 0 { Text("跳过 \(result.duplicates) 条重复记录") }
        if result.expired > 0 { Text("跳过 \(result.expired) 条过期记录") }
      }.accessibilityElement(children: .combine)
      if result.conflicts > 0 {
        Label("跳过 \(result.conflicts) 条冲突记录，保留本机内容。", systemImage: "exclamationmark.triangle")
      }
      if result.files > 0 {
        Label("\(result.files) 条记录关联了本机文件，未附带的文件换机后可能无法打开。", systemImage: "paperclip")
      }
    }.frame(maxWidth: .infinity, alignment: .leading).clayRow()
  }
}

private struct AttachmentSelection: View {
  let model: Model
  let flow: ClipMigration

  var body: some View {
    let references = flow.referenceCount(model)
    let selected = flow.attachmentCount
    let size = ByteCountFormatter.string(
      fromByteCount: Int64(flow.attachmentBytes), countStyle: .file)
    let status = selected == 0 ? "\(references) 个文件位置" : "已选 \(selected) 个附件，共 \(size)"
    Text(status).monospacedDigit().lineLimit(1).help(status).accessibilityLabel(status)
    Spacer(minLength: 0)
    Button(selected == 0 ? "选择附件…" : "继续添加…") { flow.pickFiles(model) }
      .fixedSize().disabled(references == 0)
      .accessibilityHint("选择允许打包进加密备份的外部文件，未选择的只记录文件位置")
    if selected > 0 {
      Button("清空选择") { flow.clearFiles() }.fixedSize()
        .accessibilityHint("只记录文件位置，不会删除原件")
    }
  }
}
