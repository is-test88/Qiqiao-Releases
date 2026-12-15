// Test-only producer. Offer HTML lazily, as a spreadsheet application can do.
import AppKit

let args = CommandLine.arguments
let rows = Int(args[1])!, columns = Int(args[2])!
let value = args[3]
let board = NSPasteboard.withUniqueName()
final class Provider: NSObject, NSPasteboardItemDataProvider {
  nonisolated func pasteboard(
    _ pasteboard: NSPasteboard?, item: NSPasteboardItem,
    provideDataForType type: NSPasteboard.PasteboardType
  ) {
    let args = CommandLine.arguments
    let row = "<tr>" + String(repeating: "<td>\(args[3])</td>", count: Int(args[2])!) + "</tr>"
    let table = "<table>" + String(repeating: row, count: Int(args[1])!) + "</table>"
    precondition(item.setData(Data(table.utf8), forType: type))
    FileHandle.standardOutput.write(Data("html\n".utf8))
  }
}
let provider = Provider()
let item = NSPasteboardItem()
let prefix = String(repeating: value + "\t", count: columns - 1)
let text: String
if value == "mixed" {
  var table = ""
  table.reserveCapacity(rows * columns * 6)
  for row in 0..<rows {
    for col in 0..<columns {
      let cell = row == rows - 1 && col == columns - 1 ? "97" : String(10000 + (row * 31 + col * 17) % 90000)
      table += cell
      table += col == columns - 1 ? "\r\n" : "\t"
    }
  }
  text = table
} else {
  text = String(repeating: prefix + value + "\r\n", count: rows - 1) + prefix + "97\r\n"
}
precondition(item.setData(Data(text.utf8), forType: .string))
if args[4] == "true" { precondition(item.setDataProvider(provider, forTypes: [.html])) }
precondition(board.writeObjects([item]))
FileHandle.standardOutput.write(Data((board.name.rawValue + "\n").utf8))
let published = board.changeCount
let deadline = Date().addingTimeInterval(60)
while Date() < deadline && getppid() != 1 && board.changeCount == published {
  RunLoop.current.run(until: Date().addingTimeInterval(0.02))
}
