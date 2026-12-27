// A floating control, a freshly painted attachment or a hover state may
// invalidate an entire scanline. Match small neighborhoods independently.
// Keep the x coordinate in the descriptor: scrolling is strictly vertical.
extension ScanLines {
  // WindowServer can report a complete frame while a vertical tile still
  // shows the previous viewport. A good match elsewhere would advance the
  // canvas twice when that tile catches up. Measure the independent evidence
  // per column, ignoring flat backgrounds, edge controls and local repaints.
  func movingColumns(to next: ScanLines, by shift: Int, previously moving: UInt64) throws -> UInt64 {
    let overlap = height - abs(shift)
    guard overlap >= 48 else { return 0 }
    let margin = min(height / 8, overlap / 5)
    let span = overlap - 2 * margin
    let start = margin + max(0, -shift)
    var advanced: UInt64 = 0, stalled: UInt64 = 0
    for x in 2..<(Self.columns - 2) {
      var changed = 0, aligned = 0, held = 0, zones = 0
      for row in 0..<span {
        let i = (start + row) * Self.columns + x
        let old = Int(pixels[i]), shifted = Int(pixels[i + shift * Self.columns])
        guard abs(old - shifted) >= 12 else { continue }
        let actual = Int(next.pixels[i])
        changed += 1
        if abs(actual - shifted) <= 3 { aligned += 1 }
        if abs(actual - old) <= 3 { held += 1 }
        zones |= 1 << (row * 4 / span)
      }
      guard changed >= max(8, span / 40), zones.nonzeroBitCount >= 3 else { continue }
      if aligned * 10 >= changed * 9 { advanced |= 1 << x }
      if held * 10 >= changed * 9 { stalled |= 1 << x }
    }
    // A fixed sidebar has never moved. A stale interior tile may be visible
    // even on the very first step if content advances on both sides of it.
    if advanced != 0 {
      let interior = (UInt64.max << advanced.trailingZeroBitCount) & (UInt64.max >> advanced.leadingZeroBitCount)
      let suspect = stalled & (moving | interior)
      // Space between two glyphs can leave an uninformative column.
      if suspect.nonzeroBitCount >= 2 { throw StitchError.ambiguous }
    }
    return advanced
  }

  private func patches() throws -> [UInt64: Int] {
    let n = Self.columns
    var index = [UInt64: Int](minimumCapacity: height)
    for y in 4..<(height - 4) {
      if y.isMultiple(of: 128) { try Task.checkCancellation() }
      for x in stride(from: 2, through: n - 10, by: 6) {
        let center = y * n + x
        var change = 0
        for k in center..<(center + 8) {
          change += abs(Int(pixels[k]) - Int(pixels[k - n]))
        }
        guard change >= 24 else { continue }
        var sum = 0
        for dy in [-4, -1, 0, 1, 4] {
          let i = center + dy * n
          for k in i..<(i + 8) { sum += Int(pixels[k]) }
        }
        let mean = sum / 40
        var key = UInt64(x)
        for dy in [-4, -1, 0, 1, 4] {
          let i = center + dy * n
          for k in i..<(i + 8) { key = (key << 1) | (pixels[k] > mean ? 1 : 0) }
        }
        if index.updateValue(center, forKey: key) != nil { index[key] = -1 }
      }
    }
    return index
  }

  func featureOffset(to other: ScanLines) throws -> Int? {
    guard height == other.height else { throw StitchError.changedSize }
    // Flat scanlines have no horizontal structure. The existing vertical
    // matcher can compare these directly without building patch indexes.
    let n = Self.columns
    guard (0..<height).contains(where: { row in
      let i = row * n
      return (3..<(n - 2)).contains { pixels[i + $0] != pixels[i + 2] }
    }) else { return nil }
    let a = try patches(), b = try other.patches()
    // A repeated patch is not a landmark. Ignore stationary chrome and
    // require support at multiple heights for the same signed displacement.
    var votes = [Int: Int]()
    for (key, i) in a where i >= 0 {
      guard let j = b[key], j >= 0, i != j else { continue }
      votes[(i - j) / n, default: 0] += 1
    }
    guard let (shift, count) = votes.max(by: { $0.value < $1.value }),
      count >= 12, votes.allSatisfy({ $0.key == shift || $0.value * 4 < count })
    else { return nil }
    let overlap = height - abs(shift)
    guard overlap >= max(72, height / 5) else { return nil }
    let margin = min(height / 8, overlap / 5)
    var rows = Set<Int>(), columns = Set<Int>()
    for (key, i) in a where i >= 0 {
      guard let j = b[key], j >= 0, i - j == shift * n else { continue }
      let y = min(i, j) / n
      if y >= margin && y < overlap - margin {
        rows.insert(y)
        columns.insert(i % n)
      }
    }
    guard rows.count >= 8, let first = rows.min(), let last = rows.max(),
      last - first >= max(20, overlap / 12) else { return nil }

    // Independently verify the proposed motion against the unquantized
    // overlap. Blank space must not outvote a mismatch in a text block.
    var aligned = 0, changed = 0
    for y in margin..<(overlap - margin) {
      let i = (y + max(0, shift)) * n, j = (y + max(0, -shift)) * n
      for x in 2..<(n - 2) {
        let p = Int(pixels[i + x]), q = Int(other.pixels[j + x])
        let da = p - Int(pixels[i + x - n]), db = q - Int(other.pixels[j + x - n])
        guard max(abs(da), abs(db)) >= 8 else { continue }
        if abs(p - q) <= 12 && abs(da - db) <= 16 { aligned += 1 }
        else { changed += 1 }
      }
    }
    if aligned >= 40 && aligned > changed * 2 { return shift }
    // A virtualized list may replace one entire message mid-scroll. Trust
    // the remaining text only when many distinct neighborhoods agree across
    // both axes and the raw pixels independently support that displacement.
    guard count >= 100, rows.count >= 32, columns.count >= 3,
      aligned >= 200, aligned * 2 > changed else { return nil }
    return shift
  }
}

extension ScanLines {
  // Binary landmarks lose the small differences between cards with the
  // same layout. Keep exact grayscale slices only for this last attempt.
  // Repeated rows (including dividers) cannot vote for a displacement.
  private func distinctRows() throws -> [ArraySlice<UInt8>: Int] {
    let n = Self.columns
    var index = [ArraySlice<UInt8>: Int](minimumCapacity: height)
    for y in 0..<height {
      if y.isMultiple(of: 128) { try Task.checkCancellation() }
      let row = pixels[(y * n + 2)..<((y + 1) * n - 2)]
      guard let first = row.first, row.contains(where: { abs(Int(first) - Int($0)) >= 12 }) else { continue }
      if index.updateValue(y, forKey: row) != nil { index[row] = -1 }
    }
    return index
  }

  func distinctRowOffset(to other: ScanLines) throws -> Int? {
    guard height == other.height else { throw StitchError.changedSize }
    let a = try distinctRows(), b = try other.distinctRows()
    var votes = [Int: Int]()
    var stationary = 0
    for (key, y) in a where y >= 0 {
      guard let z = b[key], z >= 0 else { continue }
      if y == z {
        stationary += 1
        continue
      }
      votes[y - z, default: 0] += 1
    }
    guard let (shift, count) = votes.max(by: { $0.value < $1.value }),
      count >= 24, stationary * 2 < count, votes.allSatisfy({ $0.key == shift || $0.value * 4 < count })
    else { return nil }
    let overlap = height - abs(shift)
    guard overlap >= max(96, height / 3) else { return nil }
    let edge = min(height / 8, overlap / 5)
    let span = overlap - 2 * edge
    var support = 0, zones = 0
    for (key, y) in a where y >= 0 {
      guard let z = b[key], z >= 0, y - z == shift else { continue }
      let row = min(y, z) - edge
      guard row >= 0, row < span else { continue }
      support += 1
      zones |= 1 << (row * 4 / span)
    }
    guard support >= 16, zones.nonzeroBitCount >= 3 else { return nil }
    // A badge may repaint, but all differences must fit inside one narrow
    // strip. Require broad texture outside any isolated moving widget.
    let n = Self.columns
    var changed = 0, left = n, right = -1
    var texture: UInt64 = 0
    for y in edge..<(overlap - edge) {
      if y.isMultiple(of: 128) { try Task.checkCancellation() }
      let i = (y + max(0, shift)) * n, j = (y + max(0, -shift)) * n
      var mismatch = false
      for x in 2..<(n - 2) where pixels[i + x] != other.pixels[j + x] {
        mismatch = true
        left = min(left, x)
        right = max(right, x)
      }
      if mismatch {
        changed += 1
      } else {
        for x in 2..<(n - 2) where abs(Int(pixels[i + x]) - Int(pixels[i + x - n])) > 12 {
          texture |= 1 << x
        }
      }
      guard right - left + 1 <= n / 8, changed * 3 <= span else { return nil }
    }
    guard texture.nonzeroBitCount >= n / 3 else { return nil }
    return shift
  }
}
