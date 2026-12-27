import SwiftUI

/// Keep the hit area and its neighbors in place when the selection changes.
struct SelectAllButton: View {
  let clear: Bool
  var clearTitle = "取消全选"
  let action: () -> Void

  var body: some View {
    let title = clear ? clearTitle : "全选"
    Button(action: action) {
      Text(clearTitle).hidden().overlay { Text(title) }.contentShape(Rectangle())
    }
    .accessibilityLabel(title)
  }
}

struct ClayButton: ButtonStyle {
  var primary = false
  var inline = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 12, weight: .semibold, design: .rounded))
      .padding(.horizontal, 11).frame(minHeight: 28)
      .modifier(ClayPlate(down: configuration.isPressed, active: primary, inline: inline))
  }
}
struct ClayPlate: ViewModifier {
  var down = false
  var active = false
  var inline = false
  var radius: CGFloat = 7
  @Environment(\.isEnabled) var enabled
  @Environment(\.isFocused) var focused
  @State private var hover = false
  @ViewBuilder func body(content: Content) -> some View {
    let plate = RoundedRectangle(cornerRadius: radius, style: .continuous)
    let over = enabled && hover
    content.foregroundStyle(active ? Color.white : Color.studioInk)
      .background {
        plate.fill(active ? Color.studioAction :
          Color.primary.opacity(down ? 0.14 : over ? 0.09 : inline ? 0 : 0.055))
        if active && enabled {
          plate.fill(.black.opacity(down ? 0.22 : over ? 0.08 : 0))
        }
      }
      .overlay {
        if focused {
          plate.strokeBorder(Color.studioAccent, lineWidth: 1.5).padding(-3).allowsHitTesting(false)
        }
      }
      .opacity(enabled ? 1 : 0.5).contentShape(plate).onHover { hover = $0 }
  }
}
// Keep the hit area and accessibility element present even when the plate recedes.
struct ClayIconButton: ButtonStyle {
  var inline = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 13, weight: .semibold))
      .frame(width: 30, height: 26)
      .modifier(ClayPlate(down: configuration.isPressed, inline: inline))
  }
}
struct ClaySwitch: ToggleStyle {
  var hideLabel = false
  var fullWidth = false
  @Environment(\.clayQuiet) var quiet
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.isEnabled) var enabled
  @ViewBuilder func makeBody(configuration: Configuration) -> some View {
    // Native switches lose their tint as soon as the capture panel takes focus.
    Button { configuration.isOn.toggle() } label: {
      HStack(spacing: 8) {
        if !hideLabel { configuration.label }
        if fullWidth { Spacer(minLength: 4) }
        Capsule().fill(configuration.isOn ? Color.studioAction :
          (differentiate || contrast == .increased ? Color.studioSwitchOff : Color.secondary.opacity(0.46)))
          .frame(width: 38, height: 22)
          .overlay(alignment: configuration.isOn ? .leading : .trailing) {
            if differentiate || contrast == .increased {
              Image(systemName: configuration.isOn ? "checkmark" : "minus")
                .font(.system(size: 9, weight: .bold)).foregroundStyle(.white).frame(width: 18)
            }
          }
          .overlay(alignment: configuration.isOn ? .trailing : .leading) {
            Circle().fill(.white).shadow(color: .black.opacity(0.16), radius: 1, y: 1)
              .frame(width: 18, height: 18).padding(2)
          }
          .overlay {
            if contrast == .increased {
              Capsule().strokeBorder(Color.studioDetail, lineWidth: 1)
            }
          }
          .animation(quiet || reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isOn)
      }.frame(minHeight: fullWidth ? 32 : 28).contentShape(Rectangle())
    }.buttonStyle(.plain).opacity(enabled ? 1 : 0.48)
      .accessibilityRepresentation {
        Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
      }
  }
}
extension View {
  // AppKit dims placeholder text a second time. Keep the prompt out of hit testing
  // and remove it while focused so it never overlaps marked input.
  func clayPrompt(_ title: String, visible: Bool) -> some View {
    overlay(alignment: .leading) {
      if visible {
        Text(title).lineLimit(1).foregroundStyle(Color.ink.opacity(0.78))
          .allowsHitTesting(false).accessibilityHidden(true)
      }
    }
  }
}

struct ClaySearch: View {
  let hint: String
  @Binding var query: String
  var focusRequest: UUID? = nil
  @FocusState private var focus: Bool
  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass").foregroundStyle(Color.clayDetail).accessibilityHidden(true)
      TextField(hint, text: $query, prompt: Text(focus ? hint : "")).textFieldStyle(.plain).focused($focus)
        .clayPrompt(hint, visible: query.isEmpty && !focus)
        .onChange(of: focusRequest, initial: true) { _, request in
          if request != nil { focus = true }
        }
      if !query.isEmpty {
        Button {
          query = ""
          focus = true
        } label: {
          Image(systemName: "xmark.circle.fill").frame(width: 26, height: 28)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).panelHint("清除搜索").accessibilityLabel("清除搜索")
      }
    }.font(.system(size: 13)).padding(.horizontal, 10).frame(height: 30)
      .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(
        focus ? Color.studioAccent : .clear, lineWidth: 1.5))
  }
}
struct ClaySegments<Value: Hashable>: View {
  let values: [Value]
  @Binding var selection: Value
  let label: (Value) -> String
  var body: some View {
    HStack(spacing: 3) {
      ForEach(values, id: \.self) { value in
        let on = value == selection
        Button {
          selection = value
        } label: {
          Text(label(value)).font(.system(size: 12, weight: .semibold)).lineLimit(1).frame(
            maxWidth: .infinity
          ).frame(height: 25)
          .foregroundStyle(on ? Color.studioAccent : Color.studioInk)
          .background(on ? Color.studioPanel : .clear, in: RoundedRectangle(cornerRadius: 7))
          .contentShape(Rectangle())
        }.buttonStyle(SoftPress(raised: false))
          .accessibilityAddTraits(on ? .isSelected : [])
      }
    }.padding(3).bed(12)
  }
}
extension View {
  func clayMenu() -> some View {
    menuStyle(.borderlessButton).tint(Color.ink).menuIndicator(.visible).font(.body)
    .padding(.horizontal, 10).frame(height: 28).modifier(ClayPlate())
  }
  func clayRow() -> some View {
    padding(.horizontal, 9).padding(.vertical, 4)
      .background(Color.studioPanel, in: RoundedRectangle(cornerRadius: 9))
  }
}
