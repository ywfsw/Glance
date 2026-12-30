import SwiftUI

@main struct GlanceApp: App {
  @NSApplicationDelegateAdaptor(Delegate.self) var delegate
  var body: some Scene { Settings { EmptyView() } }
}
enum Action: String, CaseIterable, Codable, Identifiable, Sendable {
  case ask = "AI 搜索"
  case translate = "翻译"
  case summary = "总结"
  case copy = "复制"
  var id: Self { self }
  var icon: String {
    switch self {
    case .ask: "sparkle.magnifyingglass"
    case .translate: "translate"
    case .summary: "text.alignleft"
    case .copy: "doc.on.doc"
    }
  }
}
final class Panel: NSPanel {
  var interactive = false
  override var canBecomeKey: Bool { interactive }
}
@MainActor @Observable final class ToolbarAccess {
  enum State { case paused, needsPermission, active }
  private let defaults: UserDefaults
  private(set) var requested: Bool
  private(set) var state: State = .paused
  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    requested = defaults.object(forKey: "enabled") as? Bool ?? true
  }
  func setRequested(_ value: Bool) {
    requested = value
    defaults.set(value, forKey: "enabled")
  }
  func refresh(trusted: Bool) {
    state = requested ? (trusted ? .active : .needsPermission) : .paused
  }
}
@MainActor final class Delegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
  private var item: NSStatusItem?
  let access = ToolbarAccess()
  var outside: Any?
  var chat: Chat?, preferences: NSWindow?
  var preferencesFrame: NSRect?
  lazy var settingsState = SettingsState()
  var monitor: Any?, local: Any?
  var start: CGPoint?
  var job: Task<Void, Never>?
  let reader = Reader()
  var panel: Panel?
  func applicationDidFinishLaunching(_ note: Notification) {
    guard NSClassFromString("XCTestCase") == nil else { return }
    if let id = Bundle.main.bundleIdentifier,
      NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: {
        $0.processIdentifier != getpid()
          && $0.launchDate ?? .distantFuture < NSRunningApplication.current.launchDate
            ?? .distantPast
      })
    {
      NSApp.terminate(nil)
      return
    }
    let appearance = UserDefaults.standard.string(forKey: AppAppearance.key) ?? ""
    NSApp.appearance = (AppAppearance(rawValue: appearance) ?? .system).appearance
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let logo = NSImage(named: "GlanceMenu")
    logo?.isTemplate = true
    logo?.accessibilityDescription = "Glance"
    item?.button?.image = logo
    let menu = NSMenu()
    menu.delegate = self
    item?.menu = menu
    installLocalMonitor()
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(settingsDeactivated(_:)),
      name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
    refreshAccess(prompt: !UserDefaults.standard.bool(forKey: "explained"))
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(sessionResumed),
      name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification,
      object: nil)
  }
  @objc private func sessionResumed() { refreshAccess() }
  @objc private func spaceChanged() { if chat?.pinned != true { reset() } }
  @objc private func settingsDeactivated(_ note: Notification) {
    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
      app.bundleIdentifier == "com.apple.systempreferences"
    else { return }
    refreshAccess()
    if preferences != nil { settingsState.refreshLogin() }
  }
  func applicationDidBecomeActive(_ notification: Notification) {
    if item != nil { refreshAccess() }
    if preferences != nil { settingsState.refreshLogin() }
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    refreshAccess()
    menu.removeAllItems()
    menu.addItem(withTitle: "历史记录", action: #selector(history), keyEquivalent: "").target = self
    menu.addItem(withTitle: "设置…", action: #selector(settings), keyEquivalent: ",").target = self
    menu.addItem(.separator())
    menu.addItem(
      withTitle: "退出 Glance", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
  }
  @objc func toggle() {
    setEnabled(access.state != .active)
  }
  func setEnabled(_ value: Bool) {
    access.setRequested(value)
    refreshAccess(prompt: value)
  }
  func refreshAccess(prompt: Bool = false) {
    access.refresh(trusted: access.requested && AXIsProcessTrusted())
    guard access.state == .active else {
      if let monitor {
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        if panel?.interactive != true { reset() }
      }
      if prompt && access.state == .needsPermission {
        UserDefaults.standard.set(true, forKey: "explained")
        let alert = NSAlert()
        alert.messageText = "允许 Glance 读取选中文字？"
        alert.informativeText = "划词工具栏需要辅助功能权限。授权后离开系统设置，Glance 将自动检测权限。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn,
          let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        {
          NSWorkspace.shared.open(url)
        }
      }
      return
    }
    guard monitor == nil else { return }
    if let outside {
      NSEvent.removeMonitor(outside)
      self.outside = nil
    }
    monitor = NSEvent.addGlobalMonitorForEvents(matching: [
      .leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel,
    ]) { [weak self] e in self?.event(e) }
  }
  private func installLocalMonitor() {
    local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown])
    { [weak self] e in
      guard let self, self.panel != nil || self.job != nil else { return e }
      if let editor = e.window?.firstResponder as? NSTextView, editor.hasMarkedText() { return e }
      if (e.window !== self.panel && self.chat?.pinned != true) || e.keyCodeIfKeyboard == 53 {
        self.reset()
      }
      return e
    }
  }
  func reset() {
    start = nil
    job?.cancel()
    job = nil
    chat?.stop()
    chat = nil
    panel?.orderOut(nil)
    panel?.delegate = nil
    panel?.contentView = nil
    panel = nil
    if let outside {
      NSEvent.removeMonitor(outside)
      self.outside = nil
    }
  }
  func event(_ e: NSEvent) {
    if panel?.interactive == true {
      if e.keyCodeIfKeyboard == 53
        || (chat?.pinned != true
          && [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(e.type))
      {
        reset()
        if access.state == .active && e.type == .leftMouseDown { start = NSEvent.mouseLocation }
      }
      return
    }
    let p = NSEvent.mouseLocation
    guard e.type == .leftMouseUp else {
      reset()
      if e.type == .leftMouseDown { start = p }
      return
    }
    guard let start else { return }
    self.start = nil
    guard Selection.triggered(start, p, e.clickCount),
      let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
    else { return }
    job = Task { [weak self, reader] in
      try? await Task.sleep(for: .milliseconds(24))
      guard !Task.isCancelled, let result = await reader.read(pid), !Task.isCancelled,
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
      else { return }
      self?.show(result, p)
    }
  }
  func show(_ result: Selection, _ p: CGPoint) {
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(p) }) ?? NSScreen.main
    else { return }
    var a = CGRect(origin: p, size: .zero)
    if var b = result.bounds {
      b.origin.y = (NSScreen.screens.first?.frame.maxY ?? 0) - b.maxY
      if b.intersects(screen.frame) { a = b.intersection(screen.frame) }
    }
    guard !Action.visible.isEmpty else { return }
    let w = Panel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel = w
    w.isOpaque = false
    w.backgroundColor = .clear
    w.level = .floating
    w.hidesOnDeactivate = false
    w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    w.animationBehavior =
      NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .none : .utilityWindow
    let host = NSHostingView(
      rootView: Toolbar { [weak self] action in self?.performAction(action, result.text) })
    w.contentView = host
    let size = host.fittingSize
    w.setFrame(
      CGRect(origin: Selection.origin(a, size, screen.visibleFrame), size: size), display: true)
    w.orderFrontRegardless()
  }
  func performAction(_ action: Action, _ text: String) {
    guard action == .copy else {
      guard AIBackend.current != nil else {
        reset()
        settings()
        return
      }
      let session = Chat(action, text)
      present(session)
      session.generate()
      return
    }
    if Self.copy(text, to: .general) { reset() }
  }
  static func copy(_ text: String, to board: NSPasteboard) -> Bool {
    board.clearContents()
    return board.setString(text, forType: .string)
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    reset()
    guard let pending = Writes.pending else { return .terminateNow }
    Task {
      await pending.value
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
  func applicationWillTerminate(_ notification: Notification) {
    reset()
    for token in [monitor, local].compactMap({ $0 }) { NSEvent.removeMonitor(token) }
  }
}
extension NSEvent { var keyCodeIfKeyboard: UInt16? { type == .keyDown ? keyCode : nil } }
struct Toolbar: View {
  let run: (Action) -> Void
  var body: some View {
    HStack(spacing: 1) {
      ForEach(Action.visible) { a in
        Button {
          run(a)
        } label: {
          Label(a.rawValue, systemImage: a.icon).font(.system(size: 13, weight: .medium)).padding(
            .horizontal, 9
          ).frame(height: 32).contentShape(Capsule())
        }.buttonStyle(HoverStyle())
      }
    }.padding(5).glassEffect(.regular, in: Capsule()).fixedSize()
  }
}
struct HoverStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  @Environment(\.colorSchemeContrast) var contrast
  @State private var hover = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.background(
      .primary.opacity(
        configuration.isPressed ? 0.22 : hover ? (contrast == .increased ? 0.16 : 0.09) : 0),
      in: Capsule()
    ).animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: hover).onHover { hover = $0 }
  }
}
