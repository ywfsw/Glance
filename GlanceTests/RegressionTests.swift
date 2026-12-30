import AppKit
import SwiftUI
import Testing

@testable import Glance

@MainActor @Test func closingPreferencesReleasesContent() throws {
  let delegate = Delegate()
  let window = NSWindow(contentViewController: NSHostingController(rootView: Text("设置")))
  window.isReleasedWhenClosed = false
  window.delegate = delegate
  delegate.preferences = window
  let frame = window.frame
  window.close()
  #expect(delegate.preferences == nil)
  #expect(window.contentViewController == nil)
  #expect(delegate.preferencesFrame == frame)
}

@MainActor @Test func appearanceOverrides() {
  #expect(AppAppearance.system.appearance == nil)
  #expect(AppAppearance.light.appearance?.name == .aqua)
  #expect(AppAppearance.dark.appearance?.name == .darkAqua)
}

@MainActor @Test func copyExact() {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let text = "  \n\t中文、🫧 e\u{301}  \n"
  #expect(Delegate.copy(text, to: board))
  #expect(board.string(forType: .string)?.utf8.elementsEqual(text.utf8) == true)
}
@Test func interrupted() async {
  let stream = AsyncStream<String> { c in
    c.yield("data: {\"choices\":[{\"delta\":{\"content\":\"a\"}}]}")
    c.finish()
  }
  await #expect(throws: Failure.self) { try await Service.parse(stream) { _ in } }
}
@Test func cancelled() async {
  let t = Task { try await Service.parse(AsyncStream<String> { _ in }) { _ in } }
  t.cancel()
  await #expect(throws: CancellationError.self) { try await t.value }
}
@Test func clearAll() async throws {
  let h = History(memory: true)
  for _ in 0..<3 {
    try await h.save(
      Record(
        id: UUID(), action: .summary, created: Date(), updated: Date(), model: "m",
        turns: [Turn(role: "user", content: "hi")]))
  }
  try await h.delete(nil)
  #expect(try await h.list().isEmpty)
  #expect(try await h.messageCount() == 0)
}
@MainActor @Test func expandedPanelIsDraggableAndResizable() {
  let d = UserDefaults.standard
  let oldW = d.object(forKey: "panelWidth")
  let oldH = d.object(forKey: "panelHeight")
  defer {
    if let oldW { d.set(oldW, forKey: "panelWidth") } else { d.removeObject(forKey: "panelWidth") }
    if let oldH { d.set(oldH, forKey: "panelHeight") } else { d.removeObject(forKey: "panelHeight") }
  }
  d.removeObject(forKey: "panelWidth")
  d.removeObject(forKey: "panelHeight")

  let delegate = Delegate()
  let panel = Panel(
    contentRect: CGRect(x: 100, y: 100, width: 200, height: 40),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  delegate.panel = panel
  #expect(!panel.isMovableByWindowBackground)
  delegate.expand(Text("Test"))
  #expect(panel.interactive)
  #expect(panel.isMovable)
  #expect(panel.isMovableByWindowBackground)
  #expect(panel.styleMask.contains(.resizable))
  delegate.reset()

  d.set(520.0, forKey: "panelWidth")
  d.set(360.0, forKey: "panelHeight")
  let panel2 = Panel(
    contentRect: CGRect(x: 100, y: 100, width: 200, height: 40),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  delegate.panel = panel2
  delegate.expand(Text("Test 2"))
  #expect(panel2.frame.width == 520)
  #expect(panel2.frame.height == 360)
  delegate.reset()
}
@MainActor @Test func menuBarOmitsToolbarToggle() {
  let delegate = Delegate()
  let menu = NSMenu()
  delegate.menuNeedsUpdate(menu)
  let titles = menu.items.map(\.title)
  #expect(!titles.contains { $0.contains("划词工具栏") })
  #expect(titles.contains("历史记录"))
  #expect(titles.contains("设置…"))
  #expect(titles.contains("退出 Glance"))
}
@Test func multipleCustomProviders() {
  let suite = UserDefaults(suiteName: "GlanceProviderTests")!
  suite.removePersistentDomain(forName: "GlanceProviderTests")
  let p1 = CustomProvider(name: "DeepSeek", baseURL: "https://api.deepseek.com/v1", model: "deepseek-chat")
  let p2 = CustomProvider(name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1", model: "openai/gpt-4o")
  CustomProvider.saveAll([p1, p2], defaults: suite)
  CustomProvider.setActiveID(p2.id, defaults: suite)
  let loaded = CustomProvider.loadAll(defaults: suite)
  #expect(loaded.count == 2)
  #expect(loaded[0].name == "DeepSeek")
  #expect(loaded[1].name == "OpenRouter")
  #expect(CustomProvider.active(defaults: suite)?.id == p2.id)
  suite.removePersistentDomain(forName: "GlanceProviderTests")
}
