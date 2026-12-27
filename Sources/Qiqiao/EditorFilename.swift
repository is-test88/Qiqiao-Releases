import SwiftUI

@MainActor @Observable final class EditorFilename {
  static let preferenceKey = "capture.filename.v1"
  static let standard = "七巧截图 {日期} {时间}"
  private let fields: [(String, String)]
  private(set) var pattern: String
  private var lastSuggestion: String?
  private(set) var manual = false
  var onEdit: ((Bool) -> Void)?

  init(
    pattern: String = EditorFilename.standard, date: Date = Date(), timeZone: TimeZone = .current
  ) {
    // Freeze the instant on opening the panel so preview, format changes and save agree.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    func two(_ component: Int?) -> String { String(format: "%02d", component ?? 0) }
    let year = String(format: "%04d", parts.year ?? 0)
    let month = two(parts.month)
    let day = two(parts.day)
    let hour = two(parts.hour)
    let minute = two(parts.minute)
    let second = two(parts.second)
    fields = [
      ("{日期}", [year, month, day].joined(separator: "-")),
      ("{时间}", [hour, minute, second].joined(separator: "-")),
      ("{年}", year), ("{月}", month), ("{日}", day),
      ("{时}", hour), ("{分}", minute), ("{秒}", second),
    ]
    self.pattern = pattern
    if stem == nil { self.pattern = Self.standard }
  }

  var stem: String? {
    guard pattern.utf8.count <= 512,
      pattern.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    else { return nil }
    var result = pattern.trimmingCharacters(in: .whitespaces)
    for (key, value) in fields { result = result.replacingOccurrences(of: key, with: value) }
    guard !result.isEmpty, result.utf8.count <= 240,
      !result.hasPrefix("."), !result.hasSuffix("."),
      result.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\\{}")) == nil,
      !["png", "jpg", "jpeg", "heic"].contains((result as NSString).pathExtension.lowercased())
    else { return nil }
    return result
  }

  func edit(_ value: String) {
    pattern = value
    if stem != nil { onEdit?(false) }
  }

  func apply() { if stem != nil { onEdit?(true) } }

  // Only an explicit Apply may overwrite a name the user typed into the system panel.
  func suggestion(current: String, format: ShelfImages.Format, force: Bool = false) -> String? {
    guard let stem else { return nil }
    if !force, let previous = lastSuggestion, previous != current {
      manual = true
      return nil
    }
    let next = EditorExport.filename(stem, format: format)
    lastSuggestion = next
    manual = false
    return next
  }

  func changedFormat(current: String, format: ShelfImages.Format) -> String {
    if current == lastSuggestion, let previous = lastSuggestion {
      lastSuggestion = EditorExport.filename(previous, format: format)
    } else {
      manual = true
    }
    return EditorExport.filename(current, format: format)
  }
}

struct EditorFilenameControls: View {
  let filename: EditorFilename
  let format: ShelfImages.Format
  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        Text("文件名模板").bold()
        TextField("输入名称或插入日期", text: Binding(get: { filename.pattern }, set: filename.edit))
          .textFieldStyle(.plain).padding(.horizontal, 9).frame(height: 30).bed(10)
          .accessibilityLabel("文件名模板，不含扩展名")
          .help("保存时记住模板。手动修改上方文件名只对本次生效")
        Menu("插入") {
          ForEach(["日期", "时间", "年", "月", "日", "时", "分", "秒"], id: \.self) { field in
            Button(field) { filename.edit(filename.pattern + "{" + field + "}") }
          }
        }.clayMenu().fixedSize().help("在模板末尾添加日期或时间")
        Button("恢复默认") { filename.edit(EditorFilename.standard) }
      }
      HStack {
        if let stem = filename.stem {
          let preview = EditorExport.filename(stem, format: format)
          Text("预览").foregroundStyle(.secondary)
          Text(verbatim: preview).lineLimit(1).truncationMode(.middle).help(preview)
          Spacer()
          Button("应用到文件名") { filename.apply() }.help("替换上方手动填写的文件名")
        } else {
          Text("请检查模板长度、日期字段和特殊字符，无需填写扩展名。")
            .font(.caption).foregroundStyle(Color(red: 0.65, green: 0.18, blue: 0.05))
        }
      }.frame(height: 28)
      Text("已保留手动填写的文件名").font(.caption)
        .opacity(filename.manual ? 1 : 0).accessibilityHidden(!filename.manual)
    }.buttonStyle(ClayButton())
  }
}
