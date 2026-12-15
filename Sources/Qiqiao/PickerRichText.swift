import SwiftUI

struct PickerRichText: View {
  let session: PickerSession
  let source: Clip
  let bytes: Data
  @State private var scroll = NSTextView.scrollableTextView()
  @State private var ready = false
  @State private var error = ""

  private var editor: NSTextView? { scroll.documentView as? NSTextView }

  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Text("编辑富文本副本").font(.headline)
        Button("粗体") { toggle(.boldFontMask) }
        Button("斜体") { toggle(.italicFontMask) }
        Button("下划线") { editor?.underline(nil) }
        Button("删除线", action: strike)
        Menu("段落") {
          Button("左对齐") { editor?.alignLeft(nil) }
          Button("居中") { editor?.alignCenter(nil) }
          Button("右对齐") { editor?.alignRight(nil) }
        }.fixedSize()
        Button("撤销") { editor?.undoManager?.undo() }
        Button("重做") { editor?.undoManager?.redo() }
        Spacer()
        Button("取消") { session.work = nil }
        Button("复制富文本", action: copy).disabled(!ready).keyboardShortcut(.return, modifiers: .command)
      }
      if ready { RichEditor(scroll: scroll) }
      else if error.isEmpty { ProgressView() }
      Text(error.isEmpty ? "保留基础文字样式，不写回原记录" : error).font(.caption)
    }.padding().frame(maxWidth: 920)
    .task {
      do {
        let part = source.parts.first
        let data = try await Self.sanitize(bytes, html: part?[NSPasteboard.PasteboardType.rtf.rawValue] == nil,
          plain: part?[NSPasteboard.PasteboardType.string.rawValue])
        guard !Task.isCancelled, let editor, let rich = NSAttributedString(rtf: data, documentAttributes: nil)
        else { return }
        editor.isRichText = true
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.textStorage?.setAttributedString(rich)
        editor.setAccessibilityLabel("富文本副本")
        ready = true
      } catch {
        guard !Task.isCancelled else { return }
        if let fallback = ClipEditor(copy: source) {
          session.work = .edit(fallback)
          session.model.say("无法保留样式，已转到纯文本编辑")
        } else { self.error = error.localizedDescription }
      }
    }
  }

  @concurrent static func sanitize(_ input: Data, html: Bool = false, plain: Data? = nil) async throws -> Data {
    let bytes = html ? try PickerHTML.rtf(input, plain: plain) : input
    guard let rtf = try ShelfTextPayload.make([.rtf(bytes)], plain: false).rtf else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return rtf
  }

  private func toggle(_ trait: NSFontTraitMask) {
    guard let editor, let storage = editor.textStorage else { return }
    let range = editor.selectedRange()
    guard range.length > 0 else { error = "请先选中文字"; return }
    guard editor.shouldChangeText(in: range, replacementString: nil) else { return }
    let fonts = NSFontManager.shared
    let original = storage.attributedSubstring(from: range)
    let first = original.attribute(.font, at: 0, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 14)
    let remove = fonts.traits(of: first).contains(trait)
    storage.beginEditing()
    original.enumerateAttribute(.font, in: NSRange(location: 0, length: original.length)) { value, run, _ in
      let font = value as? NSFont ?? first
      let changed = remove ? fonts.convert(font, toNotHaveTrait: trait) : fonts.convert(font, toHaveTrait: trait)
      storage.addAttribute(.font, value: changed, range: NSRange(location: range.location + run.location, length: run.length))
    }
    storage.endEditing()
    editor.didChangeText()
    error = ""
  }

  private func strike() {
    guard let editor, let storage = editor.textStorage else { return }
    let range = editor.selectedRange()
    guard range.length > 0 else { error = "请先选中文字"; return }
    guard editor.shouldChangeText(in: range, replacementString: nil) else { return }
    let wasOn = storage.attribute(.strikethroughStyle, at: range.location, effectiveRange: nil) as? NSNumber
    storage.addAttribute(.strikethroughStyle, value: wasOn?.intValue == 1 ? 0 : 1, range: range)
    editor.didChangeText()
    error = ""
  }

  private func copy() {
    guard let editor, !editor.hasMarkedText(), !editor.string.isEmpty,
      editor.string.utf8.count <= 1_048_576,
      let data = editor.rtf(from: NSRange(location: 0, length: editor.string.utf16.count)),
      let clean = try? ShelfTextPayload.make([.rtf(data)], plain: false), let rtf = clean.rtf
    else { error = "请保留 1 MiB 以内的文字与基础样式"; return }
    let plain = Data(clean.text.utf8)
    let clip = Clip(parts: [[NSPasteboard.PasteboardType.string.rawValue: plain,
      NSPasteboard.PasteboardType.rtf.rawValue: rtf]], title: String(clean.text.prefix(180)),
      source: "七巧", size: plain.count + rtf.count)
    if session.model.copyOriginal(clip) { session.work = nil }
    else { error = "复制失败，请重试" }
  }
}

private struct RichEditor: NSViewRepresentable {
  let scroll: NSScrollView
  func makeNSView(context: Context) -> NSScrollView {
    DispatchQueue.main.async { [weak scroll] in scroll?.window?.makeFirstResponder(scroll?.documentView) }
    return scroll
  }
  func updateNSView(_ view: NSScrollView, context: Context) {}
}
