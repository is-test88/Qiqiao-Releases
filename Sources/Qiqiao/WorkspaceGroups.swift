import SwiftUI

/// Keep long status messages and newly revealed controls reachable at the smallest window size.
struct WorkspacePage<Content: View>: View {
  @ViewBuilder var content: () -> Content

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22, content: content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5).padding(.horizontal, 4)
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
  let spacing: CGFloat
  @ViewBuilder var content: () -> Content

  init(_ title: String, spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
    self.title = title
    self.spacing = spacing
    self.content = content
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 12) {
        Text(title).font(WorkspaceType.section).foregroundStyle(Color.studioInk)
          .accessibilityAddTraits(.isHeader).layoutPriority(1)
        Rectangle().fill(Color.studioLine).frame(height: 1).accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: spacing, content: content)
        .font(WorkspaceType.row)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
