import Cocoa

/// One open todo, as a server that follows the todo convention lists it.
struct RemoteTodo: Equatable {
    let id: String
    let title: String
    let parentID: String?
    /// The section of the server's list it's in, when the server sends sections.
    var sectionID: String? = nil
}

/// One section of the server's todo list.
struct TodoSection: Codable, Equatable {
    let id: String
    let title: String
}

enum CompletionOutcome {
    case completed
    /// The list on the server moved on (already done elsewhere, changed, gone): reload it.
    case stale(String)
    case failed(String)
}

/// A todo typed in Quotepad, with the steps typed under it.
struct NewTodo: Codable, Equatable {
    var title: String
    var children: [String] = []
    /// Typed under this existing todo. `add_todo` can't attach to an existing todo, so it's added on its own.
    var parentID: String?

    init(title: String, children: [String] = [], parentID: String? = nil) {
        self.title = title
        self.children = children
        self.parentID = parentID
    }

    private enum CodingKeys: String, CodingKey { case title, children, parentID }

    init(from decoder: Decoder) throws {
        // Drafts saved before steps existed hold plain titles.
        if let title = try? decoder.singleValueContainer().decode(String.self) {
            self.init(title: title)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(title: try container.decode(String.self, forKey: .title),
                  children: try container.decodeIfPresent([String].self, forKey: .children) ?? [],
                  parentID: try container.decodeIfPresent(String.self, forKey: .parentID))
    }
}

/// The connected MCP server. A server that offers the three tools of the todo convention
/// (`list_todos`, `add_todo`, `complete_todo`) gets the todo tab and the `/t` command.
@MainActor
final class TodoService {
    static let shared = TodoService()
    static let didChange = Notification.Name("Quotepad.todoServiceDidChange")
    /// userInfo key: true when a browser sign-in just finished.
    static let justConnectedKey = "justConnected"
    static let conventionTools: Set<String> = ["list_todos", "add_todo", "complete_todo"]

    enum State: Equatable {
        case disconnected
        case connecting
        case connected
        /// Signed out by the server (token revoked or expired): the user has to sign in again.
        case needsSignIn
        /// Couldn't reach or read the server; retried on the next use.
        case unavailable(String)
    }

    private(set) var state: State = .disconnected
    private var client: MCPClient?
    private var connectTask: Task<Void, Never>?
    private var prepareTask: Task<Void, Error>?

    var serverURL: String? { Settings.shared.mcpServerURL }
    var serverTitle: String? { Settings.shared.mcpServerTitle }
    /// What the todo tab is called: the server's short name.
    var serverName: String? { Settings.shared.mcpServerName ?? serverTitle }
    /// Remembered from the last successful connection, so the tab stays put while offline.
    var supportsTodos: Bool { serverURL != nil && Settings.shared.mcpSupportsTodos }

    /// Optional arguments of the todo convention, used only when the server's tool schemas list them.
    enum Option: String {
        /// `list_todos {"focus": true}`: only today's focus list, with `focusDate` in the result.
        case focus
        /// `add_todo` items with `parentId`: a step of an existing top-level todo.
        case parentID = "parentId"
        /// `add_todo` items with `focus` (and `now`): the new todo also goes in today's focus.
        case addToFocus = "add_todo.focus"
        /// `add_todo` items with `sectionId`: the new todo goes in that section.
        case addToSection = "add_todo.sectionId"
        /// `list_todos {"sectionId": "…"}`: only that section's todos, for a list the server cuts off.
        case listSection = "list_todos.sectionId"
    }

    func supports(_ option: Option) -> Bool { Settings.shared.mcpTodoOptions.contains(option.rawValue) }

    /// The todo tab shows today's focus list.
    var listsFocus: Bool { supports(.focus) && Settings.shared.todoListFocus }

    /// The section chosen in Settings; nil for all of them, and with today's focus.
    var selectedSection: TodoSection? {
        guard !listsFocus else { return nil }
        return Settings.shared.mcpTodoSections?.first { $0.id == Settings.shared.todoSectionID }
    }

    static func options(in schemas: [String: [String: Any]]) -> [Option] {
        func properties(_ schema: Any?) -> [String: Any] {
            (schema as? [String: Any])?["properties"] as? [String: Any] ?? [:]
        }
        var options: [Option] = []
        if properties(schemas["list_todos"])["focus"] != nil { options.append(.focus) }
        if properties(schemas["list_todos"])["sectionId"] != nil { options.append(.listSection) }
        let item = (properties(schemas["add_todo"])["items"] as? [String: Any])?["items"]
        if properties(item)["parentId"] != nil { options.append(.parentID) }
        if properties(item)["focus"] != nil { options.append(.addToFocus) }
        if properties(item)["sectionId"] != nil { options.append(.addToSection) }
        return options
    }

    /// Connects to the saved server in the background at launch.
    func start() {
        guard let server = serverURL else { return }
        guard CredentialStore.load(server) != nil else { update(.needsSignIn); return }
        Task { try? await ensureReady() }
    }

    /// Browser sign-in to a new server, replacing the current one.
    func connect(to input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), OAuth.isSecureWebURL(url) else {
            update(.unavailable(MCPError.invalidURL.localizedDescription))
            return
        }
        connectTask?.cancel()
        update(.connecting)
        connectTask = Task {
            do {
                let credentials = try await OAuth.connect(endpoint: url)
                try Task.checkCancellation()
                let old = serverURL
                if let old, old != trimmed { CredentialStore.delete(old) }
                CredentialStore.save(credentials, for: trimmed)
                Settings.shared.mcpServerURL = trimmed
                client = nil
                if old != trimmed { forgetSections() }
                try await ensureReady()
                update(.connected, justConnected: true)
            } catch {
                // Cancelled: a newer connect or a disconnect took over and set the state.
                if !Task.isCancelled { update(.unavailable(error.localizedDescription)) }
            }
        }
    }

    func disconnect() {
        connectTask?.cancel()
        if let server = serverURL { CredentialStore.delete(server) }
        Settings.shared.mcpServerURL = nil
        Settings.shared.mcpServerTitle = nil
        Settings.shared.mcpServerName = nil
        Settings.shared.mcpSupportsTodos = false
        Settings.shared.mcpTodoOptions = []
        client = nil
        forgetSections()
        update(.disconnected)
    }

    // MARK: - Todo convention

    struct Listing {
        var todos: [RemoteTodo]
        /// Listed as today's focus.
        let isFocus: Bool
        /// With focus: the day (yyyy-MM-dd) the server's focus list was picked for; nil if never.
        let focusDate: String?
        /// The list's sections, in order; nil if the server sends none.
        var sections: [TodoSection]? = nil
        /// The server left todos out because the list is too long.
        var truncated = false
    }

    /// `focus`: today's focus or the main list, whichever Settings says.
    func listTodos(focus: Bool? = nil) async throws -> Listing {
        try await ensureReady()
        let server = serverURL
        let focus = focus ?? listsFocus
        let result = try await call("list_todos", focus ? ["focus": true] : ["includeBacklog": false])
        if result.isError { throw MCPError.rpc(result.text) }
        var listing = try Self.listing(from: result.structured, isFocus: focus)
        if !focus && server == serverURL { remember(listing.sections) }
        if !focus, listing.truncated, supports(.listSection),
           let section = listing.sections?.first(where: { $0.id == Settings.shared.todoSectionID }) {
            // The chosen section may be in the part that was left out.
            let rest = try await call("list_todos", ["includeBacklog": false, "sectionId": section.id])
            if rest.isError { throw MCPError.rpc(rest.text) }
            let ids = Set(listing.todos.map(\.id))
            listing.todos += try Self.listing(from: rest.structured, isFocus: false).todos.filter { !ids.contains($0.id) }
        }
        return listing
    }

    static func listing(from structured: [String: Any], isFocus: Bool) throws -> Listing {
        guard let items = structured["todos"] as? [[String: Any]] else {
            throw MCPError.rpc(String(localized: "The server didn't send a todo list (todos)"))
        }
        let todos: [RemoteTodo] = items.compactMap { item in
            guard let id = item["id"] as? String, let title = item["title"] as? String else { return nil }
            return RemoteTodo(id: id, title: title, parentID: item["parentId"] as? String, sectionID: item["sectionId"] as? String)
        }
        let sections: [TodoSection]? = (structured["sections"] as? [[String: Any]])?.compactMap { section in
            guard let id = section["id"] as? String, let title = section["title"] as? String else { return nil }
            return TodoSection(id: id, title: title)
        }
        return Listing(todos: todos, isFocus: isFocus, focusDate: structured["focusDate"] as? String, sections: sections,
                       truncated: structured["truncated"] as? Bool ?? false)
    }

    /// Reads the list for its sections alone (Settings, before the todo tab was opened).
    func refreshSections() {
        guard supportsTodos, !listsFocus else { return }
        Task { _ = try? await listTodos() }
    }

    /// Kept so Settings can offer them; a chosen section that's gone means all of them again.
    private func remember(_ sections: [TodoSection]?) {
        let settings = Settings.shared
        let changed = settings.mcpTodoSections != sections
        if settings.mcpTodoSections == nil, sections != nil, !supports(.addToSection) {
            client = nil // the server gained sections since the handshake: read its tool schemas again
        }
        settings.mcpTodoSections = sections
        if let sections, let chosen = settings.todoSectionID, !sections.contains(where: { $0.id == chosen }) {
            settings.todoSectionID = nil
        }
        if changed { update(state) }
    }

    private func forgetSections() {
        Settings.shared.mcpTodoSections = nil
        if Settings.shared.todoSectionID != nil { Settings.shared.todoSectionID = nil }
    }

    func addTodo(_ title: String) async throws {
        _ = try await add([["title": title]])
    }

    /// Sends new todos, their steps as `children`, in batches the convention allows; stops at the first failure.
    /// With `focus` (and a server that takes it), new top-level todos also go in today's focus.
    /// With `sectionID` (and a server that takes it), new top-level todos go in that section.
    /// Returns how many of `items` went out whole, what the server couldn't do with the added ones, and the error if any.
    func addTodos(_ items: [NewTodo], focus: Bool = false, sectionID: String? = nil) async -> (sent: Int, notice: String?, error: Error?) {
        var sent = 0
        var notice: String?
        var batch: [[String: Any]] = []
        var batchItems = 0
        let underParent = supports(.parentID)
        let toFocus = focus && supports(.addToFocus)
        let section = supports(.addToSection) ? sectionID : nil
        for item in items {
            let pieces = Self.payload(for: item, underParent: underParent, focus: toFocus, sectionID: section)
            if !batch.isEmpty && batch.count + pieces.count > Self.addBatchSize {
                do { notice = try await add(batch) ?? notice } catch { return (sent, notice, error) }
                sent += batchItems
                batch = []
                batchItems = 0
            }
            if pieces.count > Self.addBatchSize { // many steps for one existing todo: several calls
                for start in stride(from: 0, to: pieces.count, by: Self.addBatchSize) {
                    do { notice = try await add(Array(pieces[start..<min(start + Self.addBatchSize, pieces.count)])) ?? notice } catch { return (sent, notice, error) }
                }
                sent += 1
                continue
            }
            batch += pieces
            batchItems += 1
        }
        if !batch.isEmpty {
            do { notice = try await add(batch) ?? notice } catch { return (sent, notice, error) }
            sent += batchItems
        }
        return (sent, notice, nil)
    }

    private static let addBatchSize = 10
    private static let maxChildren = 10

    /// One `add_todo` item with its steps; steps past the limit go in as todos of their own.
    /// Typed under an existing todo (and the server takes `parentId`), it and its own steps all become
    /// steps of that todo: steps are one level deep.
    /// With `focus`, the todo itself (not a step) also goes in today's focus.
    /// With `sectionID`, every top-level todo that goes out gets it; one with a `parentId` never does.
    static func payload(for item: NewTodo, underParent: Bool, focus: Bool = false, sectionID: String? = nil) -> [[String: Any]] {
        if underParent, let parent = item.parentID {
            return ([item.title] + item.children).map { ["title": $0, "parentId": parent] }
        }
        var first: [String: Any] = ["title": item.title]
        if focus { first["focus"] = true }
        let children = item.children.prefix(maxChildren).map { ["title": $0] }
        if !children.isEmpty { first["children"] = Array(children) }
        let pieces = [first] + item.children.dropFirst(maxChildren).map { ["title": $0] }
        guard let sectionID else { return pieces }
        return pieces.map { $0.merging(["sectionId": sectionID]) { _, new in new } }
    }

    /// Returns what went wrong after the todos were saved, if anything.
    private func add(_ items: [[String: Any]]) async throws -> String? {
        var arguments: [String: Any] = ["items": items]
        // The server picks "today" from the user's own clock and offset.
        if items.contains(where: { $0["focus"] as? Bool == true }) { arguments["now"] = Self.now() }
        let result = try await call("add_todo", arguments)
        guard result.isError else { return nil }
        if Self.savedDespiteError(result) { return String(localized: "Added, but not to today's focus") }
        throw MCPError.rpc(result.text.isEmpty ? String(localized: "Couldn't add the todo") : result.text)
    }

    /// An error that still lists what was `added`: the todos are on the server, only putting them in focus failed.
    static func savedDespiteError(_ result: MCPToolResult) -> Bool {
        result.isError && (result.structured["added"] as? [Any])?.isEmpty == false
    }

    /// The call broke off without the server's answer, so it may have been carried out.
    static func mayHaveArrived(_ error: Error) -> Bool {
        switch error {
        case let error as URLError:
            return ![.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost].contains(error.code)
        case MCPError.http(let code): return code >= 500
        case MCPError.badResponse: return true
        default: return false
        }
    }

    /// The current time in ISO 8601 with the local UTC offset (e.g. 2026-12-05T10:00:00+09:00).
    static func now(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        return formatter.string(from: date)
    }

    func completeTodo(id: String) async -> CompletionOutcome {
        do {
            let result = try await call("complete_todo", ["itemId": id])
            switch (result.isError, result.structured["status"] as? String) {
            case (_, "already_done"): return .stale(String(localized: "That todo is already done"))
            case (false, _): return .completed
            case (true, "not_found"), (true, "conflict"): return .stale(String(localized: "It changed on another device, so the list was reloaded"))
            default: return .failed(result.text.isEmpty ? String(localized: "Couldn't complete it") : result.text)
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// A short, readable reason for a failed call.
    static func message(for error: Error) -> String {
        if let urlError = error as? URLError,
           [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .timedOut].contains(urlError.code) {
            return String(localized: "Can't reach the server (offline?)")
        }
        return error.localizedDescription
    }

    // MARK: - Plumbing

    private func call(_ tool: String, _ arguments: [String: Any]) async throws -> MCPToolResult {
        try await ensureReady()
        guard let client else { throw MCPError.badResponse }
        do {
            return try await client.callTool(tool, arguments)
        } catch {
            handle(error)
            throw error
        }
    }

    /// Creates the client and runs the MCP handshake once; concurrent callers share it.
    private func ensureReady() async throws {
        if client != nil { return }
        if let prepareTask { return try await prepareTask.value }
        guard let server = serverURL, let url = URL(string: server) else { throw MCPError.unauthorized }
        guard let credentials = CredentialStore.load(server) else {
            update(.needsSignIn)
            throw MCPError.unauthorized
        }
        let task = Task { @MainActor in
            let client = MCPClient(endpoint: url, credentials: credentials)
            client.onCredentialsChange = { CredentialStore.save($0, for: server) }
            try await client.initialize()
            Settings.shared.mcpServerTitle = client.serverTitle ?? url.host
            Settings.shared.mcpServerName = client.serverName ?? client.serverTitle ?? url.host
            Settings.shared.mcpSupportsTodos = Self.conventionTools.isSubset(of: client.toolNames)
            Settings.shared.mcpTodoOptions = Self.options(in: client.toolSchemas).map(\.rawValue)
            self.client = client
        }
        prepareTask = task
        defer { prepareTask = nil }
        do {
            try await task.value
            if state != .connected { update(.connected) }
        } catch {
            handle(error)
            throw error
        }
    }

    private func handle(_ error: Error) {
        switch error {
        case MCPError.unauthorized:
            client = nil
            update(.needsSignIn)
        case is URLError, MCPError.http, MCPError.badResponse:
            client = nil // reconnect (and re-handshake) on the next call
            update(.unavailable(error.localizedDescription))
        default:
            break // a tool's own error: the connection is fine
        }
    }

    private func update(_ state: State, justConnected: Bool = false) {
        self.state = state
        NotificationCenter.default.post(name: Self.didChange, object: self,
                                        userInfo: [Self.justConnectedKey: justConnected])
    }
}

/// `/t buy milk` (or `/ㅅ`, typed with a Korean keyboard) on a note line sends "buy milk" as a todo.
enum TodoCommand {
    static let triggers = ["/t", "/ㅅ"]

    static func title(in line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        for trigger in triggers where trimmed.lowercased().hasPrefix(trigger + " ") {
            let title = trimmed.dropFirst(trigger.count).trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? nil : title
        }
        return nil
    }

    /// What a sent line becomes: struck through, with a check.
    static func sentLine(_ title: String) -> String {
        "~~\(title)~~ ✓"
    }
}
