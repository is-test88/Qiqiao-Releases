import SwiftUI

struct CycleRows: View {
  let owner: WindowCycle
  let layout: CycleLayout
  let style: CycleStyle
  @State private var icons = Icons()
  @State private var thumbnails: [UUID: CGImage] = [:]
  @Environment(\.cyclePalette) private var colors

  // A panel owns one frozen list. Cache both hits and misses only until that panel closes.
  @MainActor private final class Icons {
    private var images: [pid_t: NSImage?] = [:]

    func image(for row: Target) -> NSImage? {
      if let cached = images[row.pid] { return cached }
      guard row.pid > 0 else { return nil }
      let app = NSRunningApplication(processIdentifier: row.pid)
      let icon = row.bundle.isEmpty || app?.bundleIdentifier == row.bundle ? app?.icon : nil
      // Long searches can page through hundreds of processes. Retain only a
      // small working set, including misses, rather than every app icon seen.
      if images.count >= 24 { images.removeAll(keepingCapacity: true) }
      images.updateValue(icon, forKey: row.pid)
      return icon
    }
  }

  private enum Marker: String {
    case hidden = "已隐藏"
    case minimized = "已最小化"
    case fullScreen = "全屏"

    var symbol: String {
      switch self {
      case .hidden: "eye.slash.fill"
      case .minimized: "minus.circle.fill"
      case .fullScreen: "arrow.up.left.and.arrow.down.right"
      }
    }
  }

  private struct DisplayKey: Hashable {
    let title: String
    let progress: String?
  }

  private struct Entry: Identifiable {
    let row: Target
    let position: Int
    let group: (index: Int, count: Int)?
    let progress: String?
    let name: String
    let detail: String
    let markers: [Marker]

    var id: UUID { row.id }
    var title: String { row.appOnly || detail.isEmpty ? name : detail }
    var displayKey: DisplayKey {
      DisplayKey(title: title, progress: progress)
    }
    var description: String {
      var parts = [name]
      if !detail.isEmpty && detail != name { parts.append(detail) }
      if let group { parts.append("同应用第\(group.index)个窗口，共\(group.count)个") }
      parts.append(contentsOf: markers.map(\.rawValue))
      return parts.joined(separator: " · ")
    }

    init(row: Target, position: Int, group: (index: Int, count: Int)?) {
      self.group = group
      progress = group.map { "\($0.index)/\($0.count)" }
      self.row = row
      self.position = position
      let app = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
      name = app.isEmpty ? (row.bundle.isEmpty ? "未命名应用" : row.bundle) : app
      detail = row.detail.trimmingCharacters(in: .whitespacesAndNewlines)
      var states: [Marker] = []
      if row.hidden { states.append(.hidden) }
      if row.minimized { states.append(.minimized) }
      if !row.appOnly && row.fullScreen == true { states.append(.fullScreen) }
      markers = states
    }
  }

  var body: some View {
    let visible = owner.list.visible
    let entries = visible.indices.map { index in
      let row = visible[index]
      return Entry(row: row, position: index + 1, group: owner.list.groupPosition(for: row.id))
    }
    // Window progress disambiguates siblings. Keep an absolute number when even
    // that label collides (e.g. two different apps with the same display name).
    let counts = Dictionary(grouping: entries) { $0.displayKey }.mapValues(\.count)
    let horizontal = style == .icon || layout.cards
    let stack =
      horizontal ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 6))
    stack {
      ForEach(entries) { entry in
        let repeated = counts[entry.displayKey, default: 0] > 1
        let chosen = owner.list.current?.id == entry.id
        let description =
          repeated ? entry.description + " · 第\(entry.position)项" : entry.description
        Button {
          owner.confirm(entry.row)
        } label: {
          if horizontal {
            tile(entry, repeated: repeated)
          } else {
            line(entry, repeated: repeated, chosen: chosen)
          }
        }
        .buttonStyle(CyclePress(chosen: chosen, tile: horizontal, colors: colors))
        .panelHint(horizontal ? "切换到" + description : "")
        .accessibilityLabel(description)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .onContinuousHover { phase in
          if case .active = phase { owner.hover(entry.row) }
        }
      }
    }
    .task(id: entries.map(\.id)) {
      let visibleIDs = Set(entries.prefix(9).map(\.id))
      thumbnails = thumbnails.filter { visibleIDs.contains($0.key) }
      guard let desktop = owner.previewDesktop else { return }
      do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
      let rows = entries.prefix(9).map(\.row).filter { thumbnails[$0.id] == nil && $0.canPreview && !$0.appOnly }
      await desktop.cycleImages(rows) { id, image in
        guard !Task.isCancelled, visibleIDs.contains(id), previewsAllowed else { return }
        thumbnails[id] = image
      }
    }
    // A settled search can stay open without further navigation. Only watch
    // permissions while there are actual thumbnails on the visible page.
    .task(id: !thumbnails.isEmpty) {
      while !Task.isCancelled && !thumbnails.isEmpty {
        guard previewsAllowed else {
          thumbnails.removeAll()
          return
        }
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
      }
    }
    .onDisappear { thumbnails.removeAll() }
  }

  private var previewsAllowed: Bool {
    owner.previewDesktop != nil && UserDefaults.standard.bool(forKey: "cycle.windowImages.v1")
      && AXIsProcessTrusted() && CGPreflightScreenCaptureAccess()
  }

  private func line(_ entry: Entry, repeated: Bool, chosen: Bool) -> some View {
    HStack(spacing: 8) {
      if style == .detail {
        if let image = thumbnails[entry.id] {
          Image(decorative: image, scale: 2).resizable().scaledToFit()
            .frame(width: 58, height: layout.rowHeight - 6).clipShape(RoundedRectangle(cornerRadius: 3))
        } else {
          icon(entry.row, size: layout.iconSize).frame(width: owner.previewDesktop == nil ? layout.iconSize : 58)
        }
        Text(entry.name).fontWeight(.semibold).truncationMode(.middle).layoutPriority(0.5).help(entry.name)
        if !entry.detail.isEmpty && entry.detail != entry.name {
          Text(entry.detail).truncationMode(.middle).help(entry.detail)
            .foregroundStyle(chosen ? colors.selectedInk : colors.secondary)
        }
      } else {
        if repeated && entry.name != entry.title {
          Text(entry.name).font(.caption).foregroundStyle(chosen ? colors.selectedInk : colors.secondary)
            .truncationMode(.middle)
        }
        Text(entry.title).fontWeight(.medium).truncationMode(.middle).layoutPriority(0.5)
      }
      Spacer(minLength: 0)
      if let progress = entry.progress {
        Text(progress).monospacedDigit().modifier(Badge()).fixedSize().accessibilityHidden(true)
      }
      if repeated { Text("#\(entry.position)").monospacedDigit().font(.caption).fixedSize() }
      if !entry.markers.isEmpty {
        ViewThatFits(in: .horizontal) {
          Text(entry.markers.map(\.rawValue).joined(separator: " · ")).fixedSize()
          symbols(entry, width: 12)
        }.font(.caption).layoutPriority(1).accessibilityHidden(true)
      }
    }
    .font(.system(size: layout.fontSize, design: .rounded))
    .lineLimit(1).padding(.leading, 13).padding(.trailing, 10)
    .frame(height: layout.rowHeight).contentShape(Rectangle())
  }

  private func symbols(_ entry: Entry, width: CGFloat) -> some View {
    HStack(spacing: 2) {
      ForEach(entry.markers, id: \.self) { marker in
        Image(systemName: marker.symbol).resizable().scaledToFit()
          .frame(width: width, height: 10)
      }
    }
  }

  private func tile(_ entry: Entry, repeated: Bool) -> some View {
    let count = CGFloat(max(1, layout.capacity))
    let slot = max(1, (layout.size.width - 32 - 6 * (count - 1)) / count)
    let label = layout.rowHeight >= 76 && slot >= 72
    return VStack(spacing: 4) {
      if layout.cards, let image = thumbnails[entry.id] {
        Image(decorative: image, scale: 2).resizable().scaledToFit()
          .frame(width: slot - 16, height: layout.rowHeight - 44)
          .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
      } else {
        icon(entry.row, size: min(layout.iconSize, slot))
          .frame(height: layout.cards ? layout.rowHeight - 44 : nil)
      }
      if label {
        HStack(spacing: 4) {
          if layout.cards, thumbnails[entry.id] != nil { icon(entry.row, size: 16) }
          Text(entry.title).font(.system(size: min(13, layout.fontSize), weight: .medium))
            .lineLimit(1).truncationMode(.middle)
        }.padding(.horizontal, 6)
      }
    }
      .frame(width: slot, height: layout.rowHeight)
      .overlay(alignment: .topTrailing) {
        if let progress = entry.progress {
          Text(repeated ? "#\(entry.position) · \(progress)" : progress)
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            .modifier(Badge()).accessibilityHidden(true)
        } else if repeated {
          Text("\(entry.position)").monospacedDigit().modifier(Badge())
        }
      }
      .overlay(alignment: .topLeading) {
        if !entry.markers.isEmpty {
          // Reserve the capsule padding and gaps inside the fixed icon slot.
          let count = CGFloat(entry.markers.count)
          let width = min(12, max(1, (slot - 12 - 2 * (count - 1)) / count))
          symbols(entry, width: width).modifier(Badge()).padding(.bottom, 4)
            .accessibilityHidden(true)
        }
      }.contentShape(Rectangle())
  }

  private struct Badge: ViewModifier {
    @Environment(\.cyclePalette) private var colors
    func body(content: Content) -> some View {
      content.font(.system(size: 10, weight: .bold, design: .rounded))
        .foregroundStyle(colors.ink).padding(.horizontal, 4).frame(height: 16)
        .background(colors.recessed, in: Capsule())
        .overlay(Capsule().strokeBorder(colors.edge))
        .shadow(color: colors.followsSystem ? .clear : colors.shadow, radius: 1, y: 1)
        .padding(2)
    }
  }

  private func icon(_ row: Target, size: CGFloat) -> some View {
    Group {
      if let icon = icons.image(for: row) {
        Image(nsImage: icon).resizable().scaledToFit()
      } else {
        Image(systemName: row.appOnly ? "app.dashed" : "macwindow").resizable().scaledToFit()
          .padding(size * 0.12)
      }
    }.frame(width: size, height: size).accessibilityHidden(true)
  }
}

// Selection must follow key repeat immediately. The marker also works without colour.
private struct CyclePress: ButtonStyle {
  let chosen: Bool
  let tile: Bool
  let colors: CyclePalette

  func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    configuration.label
      .foregroundStyle(chosen ? colors.selectedInk : colors.ink)
      .background {
        if chosen {
          shape.fill(colors.selection)
            .overlay(
              shape.strokeBorder(
                colors.contrast ? colors.ink : colors.followsSystem ? colors.accent.opacity(0.85) : colors.night ? colors.accent : colors.edge,
                lineWidth: colors.contrast || tile ? 2 : 1)
            )
            .shadow(color: colors.followsSystem ? .clear : colors.shadow, radius: configuration.isPressed ? 0 : 2, y: 1.5)
        } else if configuration.isPressed {
          shape.fill(colors.recessed).overlay(shape.strokeBorder(colors.accent))
        }
      }
      .overlay(alignment: .leading) {
        if chosen && !tile {
          Capsule().fill(colors.followsSystem && !colors.contrast ? colors.accent : colors.selectedInk).frame(width: 3, height: 14)
            .padding(.leading, 5)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
  }
}
