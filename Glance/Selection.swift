import AppKit
import ApplicationServices

struct Selection: Sendable {
  let text: String
  let bounds: CGRect?
  static func triggered(_ start: CGPoint, _ end: CGPoint, _ clicks: Int) -> Bool {
    clicks >= 2 || hypot(start.x - end.x, start.y - end.y) >= 4
  }
  static func origin(_ a: CGRect, _ s: CGSize, _ f: CGRect) -> CGPoint {
    let y = a.maxY + 10 + s.height <= f.maxY ? a.maxY + 10 : a.minY - 10 - s.height
    return CGPoint(
      x: max(f.minX, min(a.midX - s.width / 2, f.maxX - s.width)),
      y: max(f.minY, min(y, f.maxY - s.height)))
  }
}
actor Reader {
  func read(_ pid: pid_t) -> Selection? {
    guard !Task.isCancelled, pid != getpid() else { return nil }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.15)
    func get(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
      var v: CFTypeRef?
      guard !Task.isCancelled, AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success
      else { return nil }
      return v
    }
    guard let focus = get(app, kAXFocusedUIElementAttribute),
      CFGetTypeID(focus) == AXUIElementGetTypeID()
    else { return nil }
    let e = focus as! AXUIElement
    AXUIElementSetMessagingTimeout(e, 0.15)
    guard get(e, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
      get(e, "AXProtectedContent") as? Bool != true,
      let text = get(e, kAXSelectedTextAttribute) as? String,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    var v: CFTypeRef?
    var rect = CGRect.zero
    if let range = get(e, kAXSelectedTextRangeAttribute),
      AXUIElementCopyParameterizedAttributeValue(
        e, kAXBoundsForRangeParameterizedAttribute as CFString, range, &v) == .success, let v,
      CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetValue(v as! AXValue, .cgRect, &rect),
      !rect.isEmpty, !rect.isInfinite
    {
      return Selection(text: text, bounds: rect)
    }
    return Selection(text: text, bounds: nil)
  }
}
