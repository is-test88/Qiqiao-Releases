import SwiftUI

/// Keep long status messages and newly revealed controls reachable at the smallest window size.
struct WorkspacePage<Content: View>: View {
  @Environment(\.featureVisit) private var visit
  @ViewBuilder var content: () -> Content

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 20, content: content)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 5).padding(.horizontal, 4)
      }.task(id: visit?.id) {
        guard let target = visit?.target else { return }
        await Task.yield()
        if !Task.isCancelled { proxy.scrollTo(target, anchor: .center) }
      }
    }
  }
}

enum WorkspaceType {
  static let section = Font.system(size: 15, weight: .semibold)
  static let row = Font.system(size: 13, weight: .medium)
  static let detail = Font.system(size: 12)
}

struct WorkspaceGroup<Content: View>: View {
  let title: String
  let target: FeatureTarget?
  let spacing: CGFloat
  @ViewBuilder var content: () -> Content

  init(_ title: String, target: FeatureTarget? = nil, spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
    self.title = title
    self.target = target
    self.spacing = spacing
    self.content = content
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(title).font(WorkspaceType.section).foregroundStyle(Color.studioInk)
        .accessibilityAddTraits(.isHeader).padding(.leading, 2)
      VStack(alignment: .leading, spacing: max(9, spacing), content: content)
        .font(WorkspaceType.row)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .workspaceSurface()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .featureTarget(target)
  }
}

extension View {
  func workspaceSurface() -> some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    return background(Color.studioPanel, in: shape)
  }
}

/// One toggle owns the entire row, including the gap between its label and switch.
struct StudioToggleRow: View {
  let title: String
  let detail: String?
  @Binding var isOn: Bool

  init(_ title: String, _ detail: String? = nil, isOn: Binding<Bool>) {
    self.title = title
    self.detail = detail
    self._isOn = isOn
  }

  var body: some View {
    Toggle(isOn: $isOn) {
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(WorkspaceType.row)
        if let detail {
          Text(detail).font(WorkspaceType.detail).foregroundStyle(Color.studioDetail)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }.toggleStyle(ClaySwitch(fullWidth: true))
  }
}
