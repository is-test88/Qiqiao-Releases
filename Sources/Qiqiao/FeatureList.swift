import SwiftUI

struct FeatureBrowser: View {
  let model: Model
  let items: [Feature]
  let open: (Feature) -> Void
  @State private var group: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let group {
        HStack {
          Button { self.group = nil } label: {
            Label("全部功能", systemImage: "chevron.left")
          }.buttonStyle(ClayButton())
          Text(group).font(.headline).accessibilityAddTraits(.isHeader)
        }
        FeatureList(model: model, items: items.filter {
          ($0.module?.rawValue ?? "通用设置") == group
        }, highlighted: nil, open: open)
      } else {
        Text("全部功能").font(.headline).accessibilityAddTraits(.isHeader)
        LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 10) {
          ForEach(Module.allCases.map(\.rawValue) + ["通用设置"], id: \.self) { name in
            let module = Module(rawValue: name)
            Button { group = name } label: {
              HStack {
                Image(systemName: module?.symbol ?? "gearshape")
                  .foregroundStyle(module?.tint ?? Color.studioDetail).frame(width: 24)
                Text(name)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
              }.padding(12).frame(minHeight: 60).background(Color.studioPanel, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(name)
          }
        }
        Spacer(minLength: 0)
      }
    }
  }
}

struct FeatureList: View {
  let model: Model
  let items: [Feature]
  let highlighted: String?
  let open: (Feature) -> Void

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 4) {
          ForEach(items) { item in
            Button { open(item) } label: {
              HStack(spacing: 12) {
                Image(systemName: item.module?.symbol ?? "gearshape")
                  .foregroundStyle(item.module?.tint ?? Color.studioDetail)
                  .frame(width: 26).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                  Text(item.title).font(.system(size: 14, weight: .medium))
                  Text(item.guidance(model)).font(.callout).foregroundStyle(Color.studioDetail)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if let action = item.shortcutAction, let key = model.shortcut.activeLabel(for: action) {
                  Text(key).font(WorkspaceType.detail).monospacedDigit().foregroundStyle(Color.studioDetail)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Color.studioDetail.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                    .fixedSize()
                }
                if let module = item.module, item.title != module.rawValue {
                  Text(module.rawValue).font(WorkspaceType.detail).foregroundStyle(Color.studioDetail).fixedSize()
                }
                Image(systemName: item.id == highlighted ? "return" : "chevron.right")
                  .font(.system(size: 11, weight: .semibold)).frame(width: 14)
                  .foregroundStyle(item.id == highlighted ? Color.studioAccent : Color.studioDetail)
                  .accessibilityHidden(true)
              }
              .padding(.horizontal, 12).padding(.vertical, 9)
              .background(item.id == highlighted ? Color.studioAccent.opacity(0.12) : Color.studioPanel,
                          in: RoundedRectangle(cornerRadius: 9))
              .contentShape(Rectangle())
              .overlay {
                if item.id == highlighted {
                  RoundedRectangle(cornerRadius: 9).strokeBorder(Color.studioAccent, lineWidth: 1.5)
                }
              }
            }.buttonStyle(SoftPress(raised: false)).id(item.id)
              .accessibilityIdentifier("feature." + item.id)
              .accessibilityHint(item.actionHint)
              .help(item.actionHint)
              .accessibilityAddTraits(item.id == highlighted ? .isSelected : [])
          }
        }.padding(3)
      }.onChange(of: highlighted, initial: true) { _, id in
        if let id { proxy.scrollTo(id) }
      }.onChange(of: items.first?.id) { _, first in
        if let first, highlighted == nil { proxy.scrollTo(first, anchor: .top) }
      }
    }
  }
}

extension Feature.Route {
  var composition: ShelfComposition.Output? {
    self == .pdf ? .pdf : self == .collage ? .collage : nil
  }
}

extension Model {
  /// Keep a search-initiated export separate from all existing shelves.
  func chooseImages(for route: Feature.Route) {
    guard !imageJob.active else { select(.shelf); say("请先完成当前图片操作"); return }
    guard acceptsShelfFiles, !shelfActionRunner.busy, !shelfTrash.busy, !imageJob.active else { say("暂存架正忙，请稍后重试"); return }
    let picker = NSOpenPanel()
    picker.allowedContentTypes = [.image]
    picker.allowsMultipleSelection = true
    picker.prompt = "选择图片"
    picker.message = route == .collage ? "请选择至少两张图片，稍后可调整顺序。" : "将导出副本，原图不变。"
    picker.level = .floating
    guard picker.runModal() == .OK, !picker.urls.isEmpty else { return }
    guard acceptsShelfFiles, !shelfActionRunner.busy, !shelfTrash.busy, !imageJob.active else { say("暂存架正忙，请稍后重试"); return }
    guard route != .collage || picker.urls.count >= 2 else { say("拼图需要至少两张图片"); return }
    select(.shelf)
    var inputs = Shelf(urls: picker.urls)
    for url in picker.urls { inputs.accesses[url] = ShelfAccess(url) }
    imageJob.begin(picker.urls, shelf: inputs, output: route.composition)
  }
}
