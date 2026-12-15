import Foundation

enum DividerHover: Int, CaseIterable, Sendable {
  case off = 0, quick = 300, normal = 600, slow = 1000, deliberate = 1500

  var title: String {
    switch self {
    case .off: "关闭"
    case .quick: "0.3 秒"
    case .normal: "0.6 秒"
    case .slow: "1 秒"
    case .deliberate: "1.5 秒"
    }
  }

  // The caller must also verify the tracking area belongs to the collapsed divider.
  func eligible(
    layout: BarLayout, left: CGRect?, right: CGRect?, pointer: CGPoint,
    pressed: Bool, modified: Bool, menu: Bool
  ) -> Bool {
    self != .off && !pressed && !modified && !menu
      && layout.containsBlank(pointer, left: left, right: right)
  }
}

extension BarLayout {
  // Geometry only. The caller checks that the event belongs to the collapsed divider.
  func containsBlank(_ point: CGPoint, left: CGRect?, right: CGRect?) -> Bool {
    guard point.x.isFinite, point.y.isFinite, reachable(left: left, right: right),
      divider.width >= screen.width,
      point.x >= max(divider.minX, screen.minX), point.x < divider.maxX - 24,
      point.y >= divider.minY, point.y <= divider.maxY
    else { return false }
    // reachable verifies the restore button is on screen and both strips are valid.
    // Include the top edge. Menu-bar windows can extend below the auxiliary strips.
    guard let left, let right else { return true }
    return (left.minX <= point.x && point.x < left.maxX)
      || (right.minX <= point.x && point.x < right.maxX)
  }
}
