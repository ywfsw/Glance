import SwiftUI

struct Turn: Identifiable, Sendable {
  var id = UUID()
  var role: String
  var content: String
  var status = "complete"
  var date = Date()
  var search: SearchInfo?
  var progress = ""
}
@MainActor @Observable final class Chat {
  var id = UUID()
  var created = Date()
  var model = ""
  let action: Action
  var turns: [Turn]
  var draft = ""
  var error = ""
  var pinned = false
  var persist = UserDefaults.standard.object(forKey: "history") as? Bool != false
  var task: Task<Void, Never>?
  init(_ action: Action, _ text: String) {
    self.action = action
    turns = [Turn(role: "user", content: text)]
  }
  func stop() {
    guard let task else { return }
    task.cancel()
    self.task = nil
    turns[turns.count - 1].status = "stopped"
    save()
  }
  func save() {
    guard persist, UserDefaults.standard.object(forKey: "history") as? Bool != false else {
      persist = false
      return
    }
    let r = Record(
      id: id, action: action, created: created, updated: Date(), model: model, turns: turns)
    Writes.enqueue { [weak self] in
      guard UserDefaults.standard.object(forKey: "history") as? Bool != false else { return }
      do { try await History.shared.save(r) } catch { self?.error = "保存历史失败" }
    }
  }
  func generate(retry: Bool = false) {
    guard task == nil else { return }
    guard let service = AIBackend.current else {
      error = "请先配置 AI 服务"
      return
    }
    model = service.model
    if retry {
      if turns.last?.role == "assistant" { turns.removeLast() }
    } else if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      turns.append(Turn(role: "user", content: draft))
      draft = ""
    } else if turns.count > 1 {
      return
    }
    error = ""
    let prompt =
      turns.count == 1
      ? action.prompt : "你是知识助手。首条用户消息是原始选文，最初任务为\(action.rawValue)。现在自然回答最新追问，不受首轮格式限制。"
    let messages =
      [["role": "system", "content": prompt]]
      + turns.filter { !$0.content.isEmpty }.map { ["role": $0.role, "content": $0.content] }
    let index = turns.count
    turns.append(Turn(role: "assistant", content: "", status: "streaming"))
    save()
    let search = action == .ask
    task = Task { [weak self] in
      do {
        try await service.stream(
          messages, search: search,
          update: { [weak self] event in
            if search { await self?.update(event, index) }
          }
        ) { [weak self] part in await self?.append(part, index) }
        guard !Task.isCancelled else { return }
        self?.turns[index].status = "complete"
      } catch {
        guard !Task.isCancelled else { return }
        self?.turns[index].status = "failed"
        self?.error = (error as? LocalizedError)?.errorDescription ?? "网络连接失败或超时"
      }
      self?.task = nil
      self?.save()
    }
  }
  private func update(_ event: SearchEvent, _ index: Int) {
    guard !Task.isCancelled else { return }
    switch event {
    case .searching: turns[index].progress = "正在搜索互联网…"
    case .organizing: turns[index].progress = "正在整理搜索结果…"
    case .offline: turns[index].search = SearchInfo()
    case .finished(let searched, let citations):
      turns[index].search = SearchInfo(searched: searched, citations: citations)
    }
  }
  private func append(_ part: String, _ index: Int) {
    if !Task.isCancelled {
      if !turns[index].progress.isEmpty { turns[index].progress = "" }
      turns[index].content += part
    }
  }
}
struct ChatView: View {
  @Bindable var chat: Chat
  let history: () -> Void
  let close: () -> Void
  var resize: (CGFloat) -> Void = { _ in }
  @State private var expanded = false
  @State private var follow = true
  var body: some View {
    VStack(spacing: 12) {
      HStack {
        HStack {
          Label(chat.action.rawValue, systemImage: chat.action.icon).font(.headline)
          Spacer()
        }.contentShape(Rectangle()).overlay { WindowDragArea() }
        Button("历史记录", systemImage: "clock.arrow.circlepath", action: history).labelStyle(.iconOnly)
        Button {
          chat.pinned.toggle()
        } label: {
          Image(systemName: chat.pinned ? "pin.fill" : "pin")
        }.help("固定窗口")
        Button("关闭", systemImage: "xmark", action: close).labelStyle(.iconOnly)
      }.buttonStyle(.borderless)
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(chat.turns) { turn in
              if turn.role == "user" {
                Text(verbatim: turn.content).foregroundStyle(.secondary).lineLimit(
                  turn.id == chat.turns.first?.id && !expanded ? 3 : nil
                ).textSelection(.enabled)
                if turn.id == chat.turns.first?.id
                  && (turn.content.count > 65 || turn.content.contains("\n"))
                {
                  Button(expanded ? "收起" : "展开原文") { expanded.toggle() }.buttonStyle(.link)
                }
              } else {
                if turn.status == "streaming", !turn.progress.isEmpty {
                  Text(turn.progress).font(.caption).foregroundStyle(.secondary)
                } else if turn.search?.searched == false {
                  Text("未联网，基于模型知识回答").font(.caption).foregroundStyle(.secondary)
                }
                if turn.status == "streaming" {
                  Text(verbatim: turn.content).font(.system(size: 14)).lineSpacing(5).textSelection(
                    .enabled
                  ).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                  Answer(text: turn.search?.marked(turn.content) ?? turn.content).frame(
                    maxWidth: .infinity, alignment: .leading)
                  if let info = turn.search, !info.citations.isEmpty {
                    SourceList(sources: info.sources)
                  }
                }
                HStack {
                  if !turn.content.isEmpty {
                    Button("复制回答", systemImage: "doc.on.doc") {
                      let b = NSPasteboard.general
                      b.clearContents()
                      b.setString(turn.content, forType: .string)
                    }
                  }
                  if turn.id == chat.turns.last?.id && chat.task == nil {
                    Button("重新生成", systemImage: "arrow.clockwise") { chat.generate(retry: true) }
                  }
                  if turn.status == "failed" { Text("生成失败") }
                  if turn.status == "stopped" { Text("已停止") }
                }.buttonStyle(.borderless).font(.caption)
              }
            }
            if !chat.error.isEmpty { Text(chat.error).foregroundStyle(.red) }
            Color.clear.frame(height: 1).id("end")
          }.frame(maxWidth: .infinity, alignment: .leading).onGeometryChange(for: Int.self) {
            Int($0.size.height / 24)
          } action: { lines in
            resize(CGFloat(lines) * 24 + 160)
          }
        }.onScrollGeometryChange(for: Bool.self) {
          $0.contentSize.height - $0.visibleRect.maxY < 32
        } action: { _, near in
          follow = near
        }.onChange(of: chat.turns.last?.content) {
          if follow { proxy.scrollTo("end", anchor: .bottom) }
        }
      }
      HStack(alignment: .bottom) {
        TextField("继续提问…", text: $chat.draft, axis: .vertical).lineLimit(1...5).textFieldStyle(
          .plain
        ).onKeyPress(keys: [.return], phases: .down) { press in
          if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
            if editor.hasMarkedText() { return .ignored }
            if press.modifiers.contains(.shift) {
              editor.insertNewlineIgnoringFieldEditor(nil)
              return .handled
            }
          }
          guard press.modifiers.isEmpty else { return .ignored }
          chat.generate()
          return .handled
        }.onSubmit { chat.generate() }.padding(9).background(
          .quaternary, in: RoundedRectangle(cornerRadius: 12))
        Button(
          chat.task == nil ? "发送" : "停止", systemImage: chat.task == nil ? "arrow.up" : "stop.fill"
        ) { if chat.task == nil { chat.generate() } else { chat.stop() } }.labelStyle(.iconOnly)
          .buttonBorderShape(.circle).controlSize(.large)
          .buttonStyle(.glass).foregroundStyle(.primary).disabled(
            chat.task == nil && chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity).background {
      WindowDragArea()
    }.background(.background, in: RoundedRectangle(cornerRadius: 20))
  }
}
struct WindowDragArea: NSViewRepresentable {
  func makeNSView(context: Context) -> DragNSView { DragNSView() }
  func updateNSView(_ nsView: DragNSView, context: Context) {}
  final class DragNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
      window?.performDrag(with: event)
    }
  }
}
struct Answer: View {
  let text: String
  var body: some View {
    let blocks = text.components(separatedBy: "```")
    VStack(alignment: .leading, spacing: 6) {
      ForEach(blocks.indices, id: \.self) { i in
        if i % 2 == 1 {
          Text(verbatim: blocks[i]).font(.system(.body, design: .monospaced)).padding(8).background(
            .quaternary, in: RoundedRectangle(cornerRadius: 8))
        } else {
          Text(
            (try? AttributedString(
              markdown: blocks[i],
              options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
              ?? AttributedString(blocks[i]))
        }
      }
    }.font(.system(size: 14)).textSelection(.enabled).lineSpacing(5)
  }
}
