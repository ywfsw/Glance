import Foundation
import Testing

@testable import Glance

@Test func gestures() {
  #expect(!Selection.triggered(.zero, .zero, 1))
  for count in [2, 3] { #expect(Selection.triggered(.zero, .zero, count)) }
  #expect(Selection.triggered(.zero, CGPoint(x: 10, y: 1), 1))
}
@Test func placement() {
  let frame = CGRect(x: -1200, y: -100, width: 1200, height: 800)
  let size = CGSize(width: 300, height: 42)
  for x in [-1199, -5] {
    let origin = Selection.origin(CGRect(x: x, y: 680, width: 4, height: 10), size, frame)
    #expect(frame.contains(CGRect(origin: origin, size: size)))
    #expect(origin.y == 628)
  }
}
