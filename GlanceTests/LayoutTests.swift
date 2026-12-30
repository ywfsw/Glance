import SwiftUI
import Testing

@testable import Glance

@MainActor @Test func layout() throws {
  for a in Action.allCases {
    #expect(NSImage(systemSymbolName: a.icon, accessibilityDescription: nil) != nil)
  }
  let toolbar = Toolbar { _ in }
  let size = NSHostingView(rootView: toolbar).fittingSize
  #expect((40...46).contains(size.height))
  #expect(size.width < 420)
  let chat = Chat(.translate, "Select. Ask. Done.")
  chat.turns.append(Turn(role: "assistant", content: "选中文字，随即提问。"))
  let view = VStack(spacing: 18) {
    toolbar
    ChatView(chat: chat, history: {}, close: {}).frame(width: 420, height: 260)
  }.padding(20).background(Color.gray.opacity(0.3))
  for mode in [NSAppearance.Name.aqua, .darkAqua] {
    let host = NSHostingView(rootView: view)
    let w = NSWindow(
      contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: .borderless,
      backing: .buffered, defer: false)
    w.appearance = NSAppearance(named: mode)
    w.contentView = host
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])?.write(
      to: URL(filePath: NSTemporaryDirectory() + mode.rawValue + "GlanceLayout.png"))
  }
}
