import SwiftData
import SwiftUI

struct Record: Identifiable, Sendable {
  let id: UUID, action: Action, created: Date, updated: Date, model: String, turns: [Turn]
  var title: String { String((turns.first?.content ?? "").prefix(60)) }
  var section: String {
    Calendar.current.isDateInToday(updated)
      ? "今天" : Calendar.current.isDateInYesterday(updated) ? "昨天" : "更早"
  }
  @MainActor func restore() -> Chat {
    let c = Chat(action, title)
    c.id = id
    c.created = created
    c.model = model
    c.turns = turns.map {
      var t = $0
      if t.status == "streaming" { t.status = "stopped" }
      return t
    }
    return c
  }
}
@Model final class Conversation {
  @Attribute(.unique) var id: UUID
  var action: String
  var title: String
  var selectedText: String
  var model: String
  var createdAt: Date
  var updatedAt: Date
  @Relationship(deleteRule: .cascade) var messages: [Message] = []
  init(_ r: Record) {
    id = r.id
    action = r.action.rawValue
    title = r.title
    selectedText = r.turns.first?.content ?? ""
    model = r.model
    createdAt = r.created
    updatedAt = r.updated
  }
}
@Model final class Message {
  var id: UUID
  var role: String
  var content: String
  var createdAt: Date
  var order: Int
  var generationStatus: String
  var searchData: Data?
  init(_ t: Turn, _ index: Int) {
    id = t.id
    role = t.role
    content = t.content
    createdAt = t.date
    order = index
    generationStatus = t.status
    searchData = t.search.flatMap { try? JSONEncoder().encode($0) }
  }
}
actor History {
  static let shared = History()
  private var container: ModelContainer?
  let memory: Bool
  init(memory: Bool = false) { self.memory = memory }
  func context() throws -> ModelContext {
    if let container { return ModelContext(container) }
    let store = try ModelContainer(
      for: Conversation.self, Message.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: memory, cloudKitDatabase: .none))
    container = store
    return ModelContext(store)
  }
  func save(_ r: Record) throws {
    let c = try context()
    let id = r.id
    let old = try c.fetch(FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == id }))
      .first
    let row = old ?? Conversation(r)
    if old == nil { c.insert(row) }
    row.updatedAt = r.updated
    row.model = r.model
    for message in row.messages { c.delete(message) }
    row.messages = r.turns.enumerated().map { Message($0.element, $0.offset) }
    try c.save()
  }
  func list() throws -> [Record] {
    let c = try context()
    return try c.fetch(
      FetchDescriptor<Conversation>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
    ).compactMap { row in
      guard let a = Action(rawValue: row.action) else { return nil }
      let turns = row.messages.sorted { $0.order < $1.order }.map {
        Turn(
          id: $0.id, role: $0.role, content: $0.content, status: $0.generationStatus,
          date: $0.createdAt,
          search: $0.searchData.flatMap { try? JSONDecoder().decode(SearchInfo.self, from: $0) })
      }
      return Record(
        id: row.id, action: a, created: row.createdAt, updated: row.updatedAt, model: row.model,
        turns: turns)
    }
  }
  func delete(_ id: UUID?) throws {
    let c = try context()
    for row in try c.fetch(FetchDescriptor<Conversation>()) where id == nil || row.id == id {
      c.delete(row)
    }
    try c.save()
  }
  func messageCount() throws -> Int { try context().fetchCount(FetchDescriptor<Message>()) }
}
@MainActor enum Writes {
  static var pending: Task<Void, Never>?
  static func enqueue(_ operation: @escaping @MainActor () async -> Void) {
    let previous = pending
    pending = Task {
      await previous?.value
      await operation()
    }
  }
}
struct HistoryView: View {
  let open: (Chat) -> Void, close: () -> Void
  @State private var rows: [Record] = []
  @State private var query = ""
  @State private var error = ""
  var body: some View {
    VStack {
      HStack {
        HStack {
          Text("历史记录").font(.headline)
          Spacer()
        }.contentShape(Rectangle()).overlay { WindowDragArea() }
        Button("关闭", systemImage: "xmark", action: close).labelStyle(.iconOnly)
      }
      TextField("搜索历史记录", text: $query).textFieldStyle(.roundedBorder)
      if !error.isEmpty { Text(error) }
      List {
        ForEach(["今天", "昨天", "更早"], id: \.self) { section in
          let matches = rows.filter {
            $0.section == section
              && (query.isEmpty
                || $0.turns.contains { $0.content.localizedCaseInsensitiveContains(query) })
          }
          if !matches.isEmpty {
            Section(section) {
              ForEach(matches) { r in
                HStack {
                  Button {
                    open(r.restore())
                  } label: {
                    Label(r.title, systemImage: r.action.icon).lineLimit(1).frame(
                      maxWidth: .infinity, alignment: .leading
                    ).contentShape(Rectangle())
                  }
                  Button("删除", systemImage: "trash") {
                    Writes.enqueue {
                      do {
                        try await History.shared.delete(r.id)
                        rows.removeAll { $0.id == r.id }
                      } catch { self.error = "删除失败" }
                    }
                  }.labelStyle(.iconOnly)
                }
              }
            }
          }
        }
      }.listStyle(.plain)
    }.buttonStyle(.borderless).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
      .background { WindowDragArea() }.background(
        .background, in: RoundedRectangle(cornerRadius: 20)
      )
      .task {
        await Writes.pending?.value
        do { rows = try await History.shared.list() } catch { self.error = "读取历史失败" }
      }
  }
}
extension Delegate {
  @objc func history() {
    chat?.stop()
    chat = nil
    job?.cancel()
    if panel == nil {
      let w = Panel(
        contentRect: CGRect(x: 0, y: 0, width: 420, height: 410),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      w.center()
      w.isOpaque = false
      w.backgroundColor = .clear
      w.level = .floating
      w.hidesOnDeactivate = false
      w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      panel = w
    }
    expand(
      HistoryView(
        open: { [weak self] in self?.present($0) }, close: { [weak self] in self?.reset() }))
  }
}
