import ServiceManagement
import SwiftUI

extension Action {
  static func ordered(_ value: String) -> [Action] {
    let list = value.split(separator: "|").compactMap { Action(rawValue: String($0)) }
    return Set(list) == Set(allCases) && list.count == allCases.count ? list : allCases
  }
  static var visible: [Action] {
    let d = UserDefaults.standard
    return ordered(d.string(forKey: "order") ?? "").filter {
      d.object(forKey: $0.rawValue) as? Bool != false
    }
  }
}

struct ActionRow: View {
  let action: Action
  @AppStorage var shown: Bool
  init(_ a: Action) {
    action = a
    _shown = AppStorage(wrappedValue: true, a.rawValue)
  }
  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "line.3.horizontal").foregroundStyle(.secondary).font(.system(size: 12))
      Image(systemName: action.icon).frame(width: 18).foregroundStyle(.secondary)
      Text(action.rawValue).font(.system(size: 13, weight: .medium))
      Spacer()
      Toggle("", isOn: $shown).labelsHidden().toggleStyle(.switch).controlSize(.small)
    }
  }
}

struct CustomProvider: Identifiable, Codable, Equatable, Sendable {
  var id: UUID = UUID()
  var name: String
  var baseURL: String
  var model: String

  private static let listKey = "customProviders"
  private static let activeKey = "activeCustomProviderID"

  static func loadAll(defaults: UserDefaults = .standard) -> [CustomProvider] {
    if let data = defaults.data(forKey: listKey),
      let list = try? JSONDecoder().decode([CustomProvider].self, from: data)
    {
      return list
    }
    let legacyBase = defaults.string(forKey: "base") ?? ""
    let legacyModel = defaults.string(forKey: "model") ?? ""
    guard !legacyBase.isEmpty || !legacyModel.isEmpty else { return [] }
    let migrated = CustomProvider(
      name: URLComponents(string: legacyBase)?.host ?? "自定义供应商",
      baseURL: legacyBase,
      model: legacyModel)
    if let legacyService = try? Service(legacyBase, legacyModel),
      let legacyKey = try? legacyService.key(), !legacyKey.isEmpty,
      let newService = try? Service(legacyBase, legacyModel, account: migrated.id.uuidString)
    {
      _ = try? newService.key(legacyKey)
    }
    saveAll([migrated], defaults: defaults)
    setActiveID(migrated.id, defaults: defaults)
    return [migrated]
  }

  static func saveAll(_ providers: [CustomProvider], defaults: UserDefaults = .standard) {
    if let data = try? JSONEncoder().encode(providers) {
      defaults.set(data, forKey: listKey)
    }
  }

  static func activeID(defaults: UserDefaults = .standard) -> UUID? {
    defaults.string(forKey: activeKey).flatMap(UUID.init(uuidString:))
  }

  static func setActiveID(_ id: UUID?, defaults: UserDefaults = .standard) {
    if let id {
      defaults.set(id.uuidString, forKey: activeKey)
    } else {
      defaults.removeObject(forKey: activeKey)
    }
  }

  static func active(defaults: UserDefaults = .standard) -> CustomProvider? {
    let all = loadAll(defaults: defaults)
    guard !all.isEmpty else { return nil }
    if let id = activeID(defaults: defaults), let found = all.first(where: { $0.id == id }) {
      return found
    }
    return all.first
  }
}

extension Service {
  static var current: Service? {
    guard let p = CustomProvider.active() else { return nil }
    return try? Service(p.baseURL, p.model, account: p.id.uuidString)
  }
}

private enum SettingsSection: String, CaseIterable, Identifiable {
  case general = "通用"
  case toolbar = "工具栏"
  case providers = "供应商"
  case data = "数据"
  case about = "关于"
  var id: Self { self }
  var icon: String {
    switch self {
    case .general: "gearshape"
    case .toolbar: "capsule"
    case .providers: "sparkles"
    case .data: "externaldrive"
    case .about: "info.circle"
    }
  }
}

@MainActor @Observable final class SettingsState {
  var accountName: String?
  struct Draft {
    let id: UUID?
    let name, base, model, key: String
  }
  var draft: Draft?
  private(set) var loginStatus = SMAppService.mainApp.status
  private(set) var updating = false
  private(set) var loginError: String?

  func refreshLogin() {
    guard !updating else { return }
    let status = SMAppService.mainApp.status
    if status != loginStatus { loginError = nil }
    loginStatus = status
  }

  func setLogin(_ enabled: Bool) {
    guard !updating else { return }
    updating = true
    loginError = nil
    Task {
      let service = SMAppService.mainApp
      do {
        if enabled {
          // A moved build can leave an orphaned main-app registration.
          if service.status == .notFound {
            do { try await service.unregister() } catch {
              guard service.status != .requiresApproval else { throw error }
            }
          }
          do { try service.register() } catch let error as NSError
            where error.domain == "SMAppServiceErrorDomain"
            && error.code == kSMErrorAlreadyRegistered && service.status == .notRegistered
          {
            // The app may have moved from a development build to Applications.
            try await service.unregister()
            try service.register()
          }
        } else {
          try await service.unregister()
        }
      } catch {
        if service.status != .requiresApproval && (service.status == .enabled) != enabled {
          if service.status == .notFound && (error as NSError).code == 1 {
            loginError = "系统拒绝注册。请在登录项中移除旧版 Glance 后重试。"
          } else {
            loginError = "登录项更新失败（\((error as NSError).code)）：\(error.localizedDescription)"
          }
        }
      }
      updating = false
      loginStatus = service.status
      if loginStatus == .notFound && loginError == nil {
        loginError = "未找到登录项，请检查系统登录项中是否有旧版 Glance"
      }
      if enabled && loginStatus == .notRegistered && loginError == nil {
        loginError = "未能注册登录项，请检查系统设置"
      }
    }
  }
}

enum AppAppearance: String {
  case system, light, dark

  static let key = "appAppearance"

  @MainActor var appearance: NSAppearance? {
    switch self {
    case .system: nil
    case .light: NSAppearance(named: .aqua)
    case .dark: NSAppearance(named: .darkAqua)
    }
  }
}

struct Preferences: View {
  @AppStorage(AppAppearance.key) private var appearance = AppAppearance.system
  let change: @MainActor @Sendable (Bool) -> Void
  let access: ToolbarAccess
  @AppStorage("history") var history = true
  @AppStorage("order") var order = ""
  let state: SettingsState
  @State private var confirm = false
  @State private var test: Task<Void, Never>?
  @AppStorage("useChatGPT") var useChatGPT = AIBackend.usesChatGPT
  @AppStorage("chatGPTConnected") var connected = false
  @AppStorage("chatGPTModel") var selectedModel = ""
  @AppStorage(ChatGPTAuth.Catalog.key) private var catalogData: Data?
  private var models: [ChatGPTAuth.Model] { ChatGPTAuth.Catalog.read(catalogData) }
  private var accountName: String? { state.accountName }
  @State private var accountTask: Task<Void, Never>?
  @State private var accountMessage = ""
  @State private var customProviders: [CustomProvider] = []
  @State private var activeProviderID: UUID?
  @State private var message = ""
  @State private var selectedSection: SettingsSection = .general
  @State private var showCustomForm = false
  @State private var editingID: UUID?
  @State private var draftName = ""
  @State private var draftBase = ""
  @State private var draftModel = ""
  @State private var draftKey = ""

  private func updateAccount(_ operation: ChatGPTAuth.Operation) {
    guard accountTask == nil else { return }
    accountMessage = "正在连接 ChatGPT…"
    if case .login = operation { accountMessage = "请在浏览器中完成登录" }
    accountTask = Task {
      do {
        let name = try await ChatGPTAuth.shared.account(operation)
        guard !Task.isCancelled else { return }
        state.accountName = name
        if name != nil {
          _ = try await ChatGPTAuth.shared.models()
          guard !Task.isCancelled else { return }
        }
        accountMessage = ""
      } catch {
        guard !Task.isCancelled else { return }
        accountMessage =
          (error as? LocalizedError)?.errorDescription ?? "无法连接 ChatGPT，请检查网络和钥匙串权限"
      }
      accountTask = nil
    }
  }

  private func cancelRequests() {
    test?.cancel()
    test = nil
    accountTask?.cancel()
    accountTask = nil
    accountMessage = ""
    message = ""
  }

  private func openCustomForm(editing provider: CustomProvider? = nil) {
    editingID = provider?.id
    draftName = provider?.name ?? ""
    draftBase = provider?.baseURL ?? ""
    draftModel = provider?.model ?? ""
    if let provider,
      let service = try? Service(provider.baseURL, provider.model, account: provider.id.uuidString),
      let existingKey = try? service.key()
    {
      draftKey = existingKey
    } else {
      draftKey = ""
    }
    message = ""
    withAnimation(.easeOut(duration: 0.16)) { showCustomForm = true }
  }

  private var activeCustomProvider: CustomProvider? {
    guard let id = activeProviderID else { return customProviders.first }
    return customProviders.first(where: { $0.id == id }) ?? customProviders.first
  }

  private func activateCustomProvider(_ provider: CustomProvider) {
    activeProviderID = provider.id
    CustomProvider.setActiveID(provider.id)
    useChatGPT = false
  }

  private func deleteCustomProvider(_ provider: CustomProvider) {
    UserDefaults.standard.removeObject(forKey: AIBackend.thinkingKey(provider.id.uuidString))
    if let service = try? Service(provider.baseURL, provider.model, account: provider.id.uuidString)
    {
      _ = try? service.key("")
    }
    customProviders.removeAll { $0.id == provider.id }
    CustomProvider.saveAll(customProviders)
    if editingID == provider.id {
      withAnimation(.easeOut(duration: 0.16)) { showCustomForm = false }
      editingID = nil
    }
    if activeProviderID == provider.id {
      activeProviderID = customProviders.first?.id
      CustomProvider.setActiveID(activeProviderID)
      if activeProviderID == nil { useChatGPT = true }
    }
  }

  var body: some View {
    HStack(spacing: 0) {
      sidebar
      Divider()
      mainContent
    }
    .frame(minWidth: 640, minHeight: 480)
    .onDisappear {
      state.draft =
        showCustomForm
        ? SettingsState.Draft(
          id: editingID, name: draftName, base: draftBase, model: draftModel, key: draftKey) : nil
      cancelRequests()
    }
    .onChange(of: useChatGPT) { cancelRequests() }
    .onAppear {
      if let draft = state.draft {
        editingID = draft.id
        draftName = draft.name
        draftBase = draft.base
        draftModel = draft.model
        draftKey = draft.key
        state.draft = nil
        showCustomForm = true
        selectedSection = .providers
      }
      customProviders = CustomProvider.loadAll()
      activeProviderID = CustomProvider.active()?.id
    }
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 8) {
        Image(nsImage: NSApp.applicationIconImage)
          .resizable()
          .scaledToFit()
          .frame(width: 30, height: 30)
          .accessibilityHidden(true)
        Text("Glance").font(.system(size: 13, weight: .semibold))
      }
      .padding(.horizontal, 8)
      .padding(.top, 4)

      VStack(spacing: 2) {
        ForEach(SettingsSection.allCases) { section in
          Button {
            selectedSection = section
          } label: {
            HStack(spacing: 9) {
              Image(systemName: section.icon).frame(width: 16)
              Text(section.rawValue).font(.system(size: 13))
              Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .background(
              selectedSection == section ? Color.accentColor : Color.clear,
              in: RoundedRectangle(cornerRadius: 8)
            )
            .foregroundStyle(selectedSection == section ? Color.white : Color.primary)
          }
          .buttonStyle(.plain)
        }
      }
      Spacer()
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 12)
    .frame(width: 176)
    .background(.background.opacity(0.6))
  }

  private var mainContent: some View {
    VStack(spacing: 0) {
      HStack {
        Text("全部设置").font(.system(size: 13, weight: .semibold))
        Spacer()
        Text("点击左侧导航快速定位").font(.system(size: 11)).foregroundStyle(.secondary)
      }
      .padding(.horizontal, 20)
      .frame(height: 44)
      .background(.background.opacity(0.6))

      Divider()

      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 24) {
            generalSection.id(SettingsSection.general)
            toolbarSection.id(SettingsSection.toolbar)
            providersSection.id(SettingsSection.providers)
            dataSection.id(SettingsSection.data)
            aboutSection.id(SettingsSection.about)
          }
          .padding(24)
        }
        .onChange(of: selectedSection) { _, target in
          withAnimation(.easeInOut(duration: 0.2)) {
            proxy.scrollTo(target, anchor: .top)
          }
        }
      }
    }
  }

  private var generalSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("通用").font(.system(size: 14, weight: .semibold))
      SettingsCard {
        SettingsRow(title: "外观", subtitle: "应用于设置、划词工具栏和浮窗") {
          Picker("外观", selection: $appearance) {
            Text("跟随系统").tag(AppAppearance.system)
            Text("浅色模式").tag(AppAppearance.light)
            Text("深色模式").tag(AppAppearance.dark)
          }
          .labelsHidden().pickerStyle(.menu).controlSize(.small).fixedSize()
          .onChange(of: appearance) { _, value in NSApp.appearance = value.appearance }
        }
        Divider()
        SettingsRow(
          title: "开机自动启动",
          subtitle: state.loginStatus == .requiresApproval
            ? "请在系统设置中允许 Glance 登录时打开" : state.loginError ?? "登录 macOS 后自动在菜单栏静默运行"
        ) {
          if state.loginStatus == .requiresApproval || state.loginError != nil {
            Button("打开登录项") { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(.link)
          }
          Toggle(
            "开机自动启动", isOn: Binding(get: { state.loginStatus == .enabled }, set: state.setLogin)
          )
          .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(state.updating)
          .accessibilityIdentifier("launchAtLogin")
        }
        Divider()
        SettingsRow(
          title: "划词时显示工具栏",
          subtitle: access.state == .needsPermission
            ? "尚未获得辅助功能权限" : access.state == .active ? "已获得辅助功能权限" : "需要系统辅助功能权限"
        ) {
          HStack(spacing: 10) {
            if access.state == .needsPermission {
              Button("打开系统设置") {
                if let url = URL(
                  string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                {
                  NSWorkspace.shared.open(url)
                }
              }.buttonStyle(.link).font(.system(size: 12))
            }
            Toggle("", isOn: Binding(get: { access.requested }, set: change))
              .labelsHidden().toggleStyle(.switch).controlSize(.small)
          }
        }
        Divider()
        SettingsRow(title: "保存历史记录", subtitle: "仅保存在本地，不上传或同步") {
          Toggle("", isOn: $history).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
      }
    }
  }

  private var toolbarSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("工具栏").font(.system(size: 14, weight: .semibold))
        Spacer()
        Text("拖拽调整顺序，开关控制是否显示").font(.system(size: 11.5)).foregroundStyle(.secondary)
      }
      SettingsCard {
        let items = Action.ordered(order)
        ForEach(Array(items.enumerated()), id: \.element.id) { index, a in
          if index > 0 { Divider() }
          ActionRow(a)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .draggable(a.rawValue)
            .dropDestination(for: String.self) { dropped, _ in
              guard let name = dropped.first, let source = Action(rawValue: name) else {
                return false
              }
              var list = Action.ordered(order)
              guard let idx = list.firstIndex(of: a) else { return false }
              list.removeAll { $0 == source }
              list.insert(source, at: idx)
              order = list.map(\.rawValue).joined(separator: "|")
              return true
            }
        }
      }
    }
  }

  private var providersSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("供应商").font(.system(size: 14, weight: .semibold))
        Spacer()
        Button(showCustomForm ? "收起自定义供应商" : "+ 自定义供应商") {
          if showCustomForm {
            withAnimation(.easeOut(duration: 0.16)) { showCustomForm = false }
          } else {
            openCustomForm()
          }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Color.accentColor)
        .font(.system(size: 12.5, weight: .medium))
      }

      // Active provider summary banner
      SettingsCard {
        HStack(spacing: 12) {
          Image(systemName: useChatGPT ? "bubble.left.and.text.bubble.right" : "server.rack")
            .font(.system(size: 14))
            .frame(width: 28, height: 28)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))

          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Text(useChatGPT ? "ChatGPT" : (activeCustomProvider?.name ?? "自定义供应商"))
                .font(.system(size: 13, weight: .medium))
              Circle()
                .fill(
                  (useChatGPT ? connected : (activeCustomProvider != nil))
                    ? Color.green : Color.secondary.opacity(0.4)
                )
                .frame(width: 7, height: 7)
            }
            if useChatGPT {
              Text(connected ? "当前默认 · \(accountName ?? "已登录 ChatGPT")" : "当前默认 · 尚未登录")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            } else if let active = activeCustomProvider {
              Text("\(active.baseURL) · \(active.model)")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            } else {
              Text("尚未添加自定义供应商")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }
          }

          Spacer()

          if useChatGPT {
            if accountTask != nil {
              Button("取消") { cancelRequests() }.controlSize(.small)
            } else if connected {
              if !models.isEmpty {
                Picker("", selection: $selectedModel) {
                  ForEach(models, id: \.slug) { Text($0.display_name).tag($0.slug) }
                }
                .labelsHidden()
                .frame(maxWidth: 150)
              } else {
                Button(selectedModel.isEmpty ? "加载模型" : selectedModel) { updateAccount(.status) }
                  .controlSize(.small).help("加载可用模型").accessibilityIdentifier("loadModels")
              }
              Button("刷新", systemImage: "arrow.clockwise") { updateAccount(.status) }
                .labelStyle(.iconOnly)
                .controlSize(.small)
                .help("检查登录状态")
              Button("退出") { updateAccount(.logout) }.controlSize(.small)
            } else {
              Button("登录 ChatGPT") { updateAccount(.login) }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
          } else {
            if let active = activeCustomProvider {
              Button("编辑") { openCustomForm(editing: active) }.controlSize(.small)
            }
            Button("切回 ChatGPT") { useChatGPT = true }.controlSize(.small)
          }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        if useChatGPT || activeCustomProvider != nil {
          let key = AIBackend.thinkingKey(useChatGPT ? nil : activeCustomProvider?.id.uuidString)
          Divider()
          let model = useChatGPT ? models.first { $0.slug == selectedModel } : nil
          ThinkingRow(key: key, model: model).id(key)
        }
      }

      // Subscription group
      HStack(spacing: 8) {
        Text("订阅").font(.system(size: 12.5, weight: .semibold))
        Text("登录即可，无需密钥").font(.system(size: 11.5)).foregroundStyle(.secondary)
      }
      .padding(.top, 2)

      LazyVGrid(
        columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
        spacing: 10
      ) {
        Button {
          useChatGPT = true
          if !connected && accountTask == nil { updateAccount(.login) }
        } label: {
          HStack(spacing: 10) {
            Image(systemName: "bubble.left.and.text.bubble.right")
              .font(.system(size: 14))
              .frame(width: 28, height: 28)
              .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 5) {
                Text("ChatGPT").font(.system(size: 13, weight: .medium))
                if connected {
                  Circle().fill(Color.green).frame(width: 7, height: 7)
                }
              }
              Text("OpenAI 官方订阅授权").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Text(connected ? "已连接" : "登录")
              .font(.system(size: 11, weight: .medium))
              .padding(.horizontal, 8)
              .padding(.vertical, 3)
              .background(
                connected ? Color.green.opacity(0.15) : Color.secondary.opacity(0.15),
                in: Capsule()
              )
              .foregroundStyle(connected ? Color.green : Color.secondary)
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 11)
          .background(.background, in: RoundedRectangle(cornerRadius: 12))
          .overlay(
            RoundedRectangle(cornerRadius: 12)
              .strokeBorder(
                (useChatGPT && connected) ? Color.green.opacity(0.45) : Color.primary.opacity(0.08),
                lineWidth: 1)
          )
        }
        .buttonStyle(.plain)
      }

      if !accountMessage.isEmpty {
        Text(accountMessage).font(.system(size: 11.5)).foregroundStyle(.secondary)
      } else if useChatGPT && connected, let url = URL(string: "https://chatgpt.com/settings/usage")
      {
        Link("查看 ChatGPT 用量", destination: url).font(.system(size: 11.5))
      }

      if !customProviders.isEmpty {
        HStack(spacing: 8) {
          Text("自定义供应商").font(.system(size: 12.5, weight: .semibold))
          Text("已添加 \(customProviders.count) 个").font(.system(size: 11.5)).foregroundStyle(
            .secondary)
        }
        .padding(.top, 2)

        SettingsCard {
          ForEach(Array(customProviders.enumerated()), id: \.element.id) { index, provider in
            if index > 0 { Divider() }
            let isActive = !useChatGPT && activeCustomProvider?.id == provider.id
            HStack(spacing: 10) {
              Image(systemName: "server.rack")
                .font(.system(size: 13))
                .frame(width: 26, height: 26)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
              VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                  Text(provider.name).font(.system(size: 13, weight: .medium))
                  if isActive {
                    Text("使用中")
                      .font(.system(size: 10.5, weight: .medium))
                      .padding(.horizontal, 6)
                      .padding(.vertical, 2)
                      .background(Color.green.opacity(0.15), in: Capsule())
                      .foregroundStyle(Color.green)
                  }
                }
                Text("\(provider.baseURL) · \(provider.model)")
                  .font(.system(size: 11))
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
              Spacer()
              if !isActive {
                Button("启用") { activateCustomProvider(provider) }.controlSize(.small)
              }
              Button("编辑") { openCustomForm(editing: provider) }.controlSize(.small)
              Button("删除", systemImage: "trash", role: .destructive) {
                deleteCustomProvider(provider)
              }
              .labelStyle(.iconOnly)
              .buttonStyle(.borderless)
              .foregroundStyle(.secondary)
              .help("删除供应商")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
          }
        }
      }

      if showCustomForm {
        customProviderCard
      }
    }
  }

  private var customProviderCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(editingID == nil ? "添加自定义供应商（OpenAI 兼容 API）" : "编辑自定义供应商")
          .font(.system(size: 12.5, weight: .semibold))
        Spacer()
        Text("密钥仅保存在系统钥匙串").font(.system(size: 11)).foregroundStyle(.secondary)
      }

      Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 8) {
        GridRow {
          Text("名称").font(.system(size: 12)).foregroundStyle(.secondary)
          TextField("例如 DeepSeek / OpenRouter", text: $draftName)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12))
        }
        GridRow {
          Text("Base URL").font(.system(size: 12)).foregroundStyle(.secondary)
          TextField("https://api.openai.com/v1", text: $draftBase)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12, design: .monospaced))
        }
        GridRow {
          Text("API Key").font(.system(size: 12)).foregroundStyle(.secondary)
          SecureField("sk-...", text: $draftKey)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12, design: .monospaced))
        }
        GridRow {
          Text("Model").font(.system(size: 12)).foregroundStyle(.secondary)
          TextField("gpt-4.1-mini", text: $draftModel)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12, design: .monospaced))
        }
      }

      if !message.isEmpty {
        Text(message).font(.system(size: 11.5)).foregroundStyle(.secondary)
      }

      HStack {
        Button(test == nil ? "测试连接" : "取消测试") {
          if let test {
            test.cancel()
            self.test = nil
            message = ""
            return
          }
          let probeID = "probe-" + UUID().uuidString
          guard let service = try? Service(draftBase, draftModel, account: probeID) else {
            message = "请检查 Base URL 与 Model"
            return
          }
          if !draftKey.isEmpty {
            _ = try? service.key(draftKey)
          }
          message = "连接中…"
          test = Task {
            defer { _ = try? service.key("") }
            do {
              try await service.stream([["role": "user", "content": "Reply OK"]]) { _ in }
              guard !Task.isCancelled else { return }
              message = "连接成功"
            } catch {
              guard !Task.isCancelled else { return }
              message = (error as? Failure)?.errorDescription ?? "连接失败"
            }
            test = nil
          }
        }
        .controlSize(.small)

        Spacer()

        Button("取消") {
          cancelRequests()
          editingID = nil
          withAnimation(.easeOut(duration: 0.16)) { showCustomForm = false }
        }
        .controlSize(.small)

        Button("保存并启用") {
          let trimmedName = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !trimmedName.isEmpty else {
            message = "请填写供应商名称"
            return
          }
          let providerID = editingID ?? UUID()
          guard let service = try? Service(draftBase, draftModel, account: providerID.uuidString)
          else {
            message = "请检查 Base URL 与 Model"
            return
          }
          do {
            _ = try service.key(draftKey)
            let updated = CustomProvider(
              id: providerID,
              name: trimmedName,
              baseURL: draftBase.trimmingCharacters(in: .whitespacesAndNewlines),
              model: service.model)
            if let idx = customProviders.firstIndex(where: { $0.id == providerID }) {
              customProviders[idx] = updated
            } else {
              customProviders.append(updated)
            }
            CustomProvider.saveAll(customProviders)
            activateCustomProvider(updated)
            editingID = nil
            message = ""
            withAnimation(.easeOut(duration: 0.16)) { showCustomForm = false }
          } catch {
            message = error.localizedDescription
          }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
      }
    }
    .padding(14)
    .background(.background, in: RoundedRectangle(cornerRadius: 12))
    .overlay(
      RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
    )
  }

  private var dataSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("数据").font(.system(size: 14, weight: .semibold))
      SettingsCard {
        SettingsRow(title: "历史对话数据", subtitle: "清空所有已保存的 AI 对话记录") {
          Button("清空历史记录", role: .destructive) { confirm = true }
            .controlSize(.small)
            .confirmationDialog("确定清空所有历史记录？", isPresented: $confirm) {
              Button("清空", role: .destructive) {
                Writes.enqueue {
                  do { try await History.shared.delete(nil) } catch { message = "清空失败" }
                }
              }
            }
        }
      }
    }
  }

  private var appVersion: String {
    let info = Bundle.main.infoDictionary
    let short = info?["CFBundleShortVersionString"] as? String ?? "0.0.1"
    let build = info?["CFBundleVersion"] as? String ?? "1"
    return "\(short)（Build \(build)）"
  }

  private var aboutSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("关于").font(.system(size: 14, weight: .semibold))
      SettingsCard {
        HStack(spacing: 12) {
          Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .scaledToFit()
            .frame(width: 40, height: 40)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            Text("Glance").font(.system(size: 13, weight: .semibold))
            Text("Select. Ask. Done.").font(.system(size: 11.5)).foregroundStyle(.secondary)
          }
          Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        Divider()
        SettingsRow(title: "版本", subtitle: "当前安装的版本号") {
          Text(appVersion).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
        }
        Divider()
        SettingsRow(title: "开源协议", subtitle: "MIT License · 可自由使用、修改与再分发") {
          if let url = URL(string: "https://github.com/ywfsw/Glance/blob/main/LICENSE") {
            Link("查看许可证", destination: url).font(.system(size: 12))
          }
        }
        Divider()
        SettingsRow(title: "源代码", subtitle: "GitHub 开源仓库，欢迎提交 Issue 与 PR") {
          if let url = URL(string: "https://github.com/ywfsw/Glance") {
            Link("github.com/ywfsw/Glance", destination: url).font(.system(size: 12))
          }
        }
      }
    }
  }
}

private struct SettingsCard<Content: View>: View {
  @ViewBuilder let content: Content
  var body: some View {
    VStack(spacing: 0) { content }
      .background(.background, in: RoundedRectangle(cornerRadius: 12))
      .overlay(
        RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
      )
  }
}

private struct ThinkingRow: View {
  @AppStorage private var effort: Thinking

  let model: ChatGPTAuth.Model?
  init(key: String, model: ChatGPTAuth.Model?) {
    self.model = model
    _effort = AppStorage(wrappedValue: Thinking.saved(key), key)
  }

  var body: some View {
    let levels = model?.levels ?? Thinking.standard
    let hint =
      model?.supported_reasoning_levels == nil ? "通用档位，实际支持情况取决于模型" : "根据模型支持的档位显示，Off 使用模型默认行为"
    SettingsRow(title: "Thinking", subtitle: hint) {
      Picker(
        "Thinking", selection: Binding(get: { effort.allowed(in: levels) }, set: { effort = $0 })
      ) {
        ForEach(levels, id: \.self) { level in
          Text(level == .xhigh ? "XHigh" : level.rawValue.capitalized).tag(level)
        }
      }.labelsHidden().pickerStyle(.menu).controlSize(.small).frame(width: 100)
    }
  }
}

private struct SettingsRow<Accessory: View>: View {
  let title: String
  let subtitle: String
  @ViewBuilder let accessory: Accessory
  var body: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.system(size: 13, weight: .medium))
        Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary)
      }
      Spacer()
      accessory
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 11)
  }
}

extension Delegate {
  static func savedPanelSize(in visibleFrame: CGRect, defaultHeight: CGFloat) -> CGSize {
    let d = UserDefaults.standard
    let savedW = d.double(forKey: "panelWidth")
    let savedH = d.double(forKey: "panelHeight")
    let w = savedW > 0 ? CGFloat(savedW) : 420
    let h = savedH > 0 ? CGFloat(savedH) : defaultHeight
    return CGSize(
      width: min(max(320, w), visibleFrame.width),
      height: min(max(220, h), visibleFrame.height))
  }

  static func hasSavedPanelSize() -> Bool {
    let d = UserDefaults.standard
    return d.double(forKey: "panelWidth") > 0 && d.double(forKey: "panelHeight") > 0
  }

  func windowDidResize(_ notification: Notification) {
    guard let w = notification.object as? Panel, w === panel, w.interactive, w.inLiveResize else {
      return
    }
    UserDefaults.standard.set(Double(w.frame.width), forKey: "panelWidth")
    UserDefaults.standard.set(Double(w.frame.height), forKey: "panelHeight")
  }

  func windowDidEndLiveResize(_ notification: Notification) {
    guard let w = notification.object as? Panel, w === panel, w.interactive else { return }
    UserDefaults.standard.set(Double(w.frame.width), forKey: "panelWidth")
    UserDefaults.standard.set(Double(w.frame.height), forKey: "panelHeight")
  }

  func windowWillClose(_ notification: Notification) {
    guard let w = notification.object as? NSWindow, w === preferences else { return }
    preferencesFrame = w.frame
    w.delegate = nil
    preferences = nil
    w.contentViewController = nil
  }

  @objc func settings() {
    refreshAccess()
    settingsState.refreshLogin()
    if preferences == nil {
      let w = NSWindow(
        contentViewController: NSHostingController(
          rootView: Preferences(
            change: { [weak self] value in
              self?.setEnabled(value)
            }, access: access, state: settingsState)))
      w.title = "Glance 设置"
      w.styleMask = [.titled, .closable, .resizable]
      w.setContentSize(CGSize(width: 720, height: 580))
      w.minSize = CGSize(width: 640, height: 480)
      w.isReleasedWhenClosed = false
      w.delegate = self
      if let frame = preferencesFrame,
        NSScreen.screens.contains(where: { $0.visibleFrame.contains(frame) })
      {
        w.setFrame(frame, display: false)
      } else {
        w.center()
      }
      preferences = w
    }
    NSApp.activate(ignoringOtherApps: true)
    preferences?.makeKeyAndOrderFront(nil)
  }

  func expand(_ view: some View) {
    guard let w = panel, let f = (w.screen ?? NSScreen.main)?.visibleFrame else { return }
    let size = Self.savedPanelSize(in: f, defaultHeight: chat == nil ? 410 : 260)
    let a = w.frame
    let origin = CGPoint(
      x: max(f.minX, min(a.midX - size.width / 2, f.maxX - size.width)),
      y: max(f.minY, min(a.maxY - size.height, f.maxY - size.height)))
    if monitor == nil && outside == nil {
      outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
        [weak self] e in self?.event(e)
      }
    }
    w.interactive = true
    w.becomesKeyOnlyIfNeeded = true
    w.isMovable = true
    w.isMovableByWindowBackground = true
    w.styleMask.insert(.resizable)
    w.minSize = CGSize(width: 320, height: 220)
    w.maxSize = f.size
    w.delegate = self
    let host = NSHostingView(rootView: view)
    host.sizingOptions = []
    host.autoresizingMask = [.width, .height]
    w.contentView = host
    w.setFrame(
      CGRect(origin: origin, size: size), display: true,
      animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    w.orderFrontRegardless()
  }

  func present(_ session: Chat) {
    chat = session
    expand(
      ChatView(
        chat: session, history: { [weak self] in self?.history() },
        close: { [weak self] in self?.reset() },
        resize: { [weak self, weak session] height in
          guard let self, let session, self.chat === session, let w = self.panel,
            !w.inLiveResize, !Self.hasSavedPanelSize(),
            let f = w.screen?.visibleFrame
          else { return }
          var frame = w.frame
          let h = min(max(260, height), min(620, f.height))
          guard h != frame.height else { return }
          frame.origin.y = max(f.minY, frame.maxY - h)
          frame.size.height = h
          w.setFrame(frame, display: true)
        }))
  }
}
