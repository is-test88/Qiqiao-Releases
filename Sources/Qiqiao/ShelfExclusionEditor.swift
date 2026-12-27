import SwiftUI

struct ShelfExclusionEditor: View {
  let exclusions: ShelfExclusions
  let clipboard: Bool
  let finish: () -> Void
  @State private var draft = ""
  @State private var feedback = ""
  @State private var confirming = false

  init(exclusions: ShelfExclusions, clipboard: Bool = false, finish: @escaping () -> Void) {
    self.exclusions = exclusions
    self.clipboard = clipboard
    self.finish = finish
  }

  private var trimmed: String {
    draft.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func add(_ id: String, manual: Bool) {
    if exclusions.identifiers.contains(where: { $0.caseInsensitiveCompare(id) == .orderedSame }) {
      feedback = "已在忽略列表中"
    } else if exclusions.add(id) {
      if manual { draft = "" }
      feedback = "已添加，更改立即生效"
    } else {
      feedback = "未添加，请检查应用标识"
    }
  }

  @Environment(\.studio) private var studio

  var body: some View {
    VStack(spacing: 7) {
      HStack {
        Text(feedback).font(WorkspaceType.detail).lineLimit(1)
        Spacer()
        if !confirming {
          Button("完成", action: finish).buttonStyle(ClayButton(primary: true))
        }
      }
      if exclusions.invalid {
        recovery
      } else {
        HStack {
          runningMenu
          TextField("或输入应用标识", text: $draft)
            .textFieldStyle(.plain).accessibilityLabel("应用标识").help("例如 com.apple.finder")
            .onSubmit { if !trimmed.isEmpty { add(trimmed, manual: true) } }
            .padding(.horizontal, 10).frame(height: 28).bed(11)
          Button("添加应用") { add(trimmed, manual: true) }
            .buttonStyle(ClayButton()).disabled(trimmed.isEmpty)
        }
        Text(
          clipboard
            ? "按前台应用判断来源。所列应用和来源未知的内容不会自动记录，已有历史保留。"
            : "设置后，从所列应用拖动或无法判断来源时，暂存架不会自动出现。仍可手动拖入。"
        ).font(WorkspaceType.detail).foregroundStyle(Color.studioDetail)
          .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        entries.frame(height: studio ? nil : 80)
      }
    }.padding(.horizontal, 12).padding(.vertical, studio ? 14 : 0)
      .background(studio ? Color.studioPanel : .clear, in: RoundedRectangle(cornerRadius: 12))
      .frame(maxHeight: studio ? .infinity : nil, alignment: .top)
      .foregroundStyle(Color.ink)
  }

  private var runningMenu: some View {
    Menu("从运行中的应用添加") {
      ForEach(
        NSWorkspace.shared.runningApplications.filter {
          $0.activationPolicy == .regular && !$0.isTerminated && $0.bundleIdentifier != nil
            && $0.processIdentifier != NSRunningApplication.current.processIdentifier
        }.sorted {
          ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "")
            == .orderedAscending
        }, id: \.processIdentifier
      ) { app in
        if let id = app.bundleIdentifier {
          Button(app.localizedName ?? id) { add(id, manual: false) }
            .disabled(
              exclusions.identifiers.contains { $0.caseInsensitiveCompare(id) == .orderedSame })
        }
      }
    }.clayMenu().fixedSize()
  }

  @ViewBuilder private var entries: some View {
    if !exclusions.identifiers.isEmpty {
      ClayScroll {
        LazyVStack(spacing: 4) {
          ForEach(exclusions.identifiers, id: \.self) { id in
            HStack {
              Text(id).lineLimit(1).truncationMode(.middle).help(id)
              Spacer()
              Button("移除") {
                exclusions.remove(id)
                feedback = "已移除，更改立即生效"
              }.buttonStyle(ClayButton()).accessibilityLabel("移除 " + id).panelHint("移除 " + id)
            }.padding(.vertical, 4)
          }
        }
      }
    }
  }

  private var recovery: some View {
    VStack(spacing: 10) {
      Text(
        clipboard
          ? "忽略列表无法读取，自动记录已暂停。重置会清空列表，之后需手动开启自动记录。"
          : "忽略列表无法读取，已暂停自动唤出。重置会清空列表，已开启的触发方式将恢复。")
      if confirming {
        HStack {
          Button("取消") { confirming = false }.buttonStyle(ClayButton())
          Button(clipboard ? "确认清空列表" : "确认清空并恢复") {
            exclusions.clear()
            confirming = false
            feedback = clipboard ? "已重置，需手动开启自动记录" : "忽略列表已重置"
          }.buttonStyle(ClayButton(primary: true))
        }
      } else {
        Button("重置忽略列表…") { confirming = true }.buttonStyle(ClayButton())
      }
    }.frame(maxWidth: .infinity).frame(height: 115)
  }
}
