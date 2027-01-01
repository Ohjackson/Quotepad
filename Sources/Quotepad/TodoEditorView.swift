import Cocoa

/// What the todo tab holds that the server doesn't know yet: todos checked off and new lines.
/// Nothing goes out until ⌘↩, so a stray click is just a mark to take back.
struct TodoDraft: Codable, Equatable {
    var done: [String] = []
    var added: [NewTodo] = []

    var isEmpty: Bool { done.isEmpty && added.isEmpty }
    /// New todos and their steps, each counted.
    var addedCount: Int { added.reduce(0) { $0 + 1 + $1.children.count } }
}

/// The todo tab's text: one `- [ ] title` line per todo, children indented under their parent,
/// then the new lines, then an empty item to type into.
enum TodoSheet {
    struct Line: Equatable {
        let text: String
        /// The server's todo this line shows; nil for a line typed here.
        let id: String?
    }

    static let emptyItem = "- [ ] "

    static func lines(for todos: [RemoteTodo], draft: TodoDraft) -> [Line] {
        let ids = Set(todos.map(\.id))
        let done = Set(draft.done)
        var children: [String: [RemoteTodo]] = [:]
        var roots: [RemoteTodo] = []
        for todo in todos {
            if let parent = todo.parentID, parent != todo.id, ids.contains(parent) {
                children[parent, default: []].append(todo)
            } else {
                roots.append(todo)
            }
        }
        var lines: [Line] = []
        func addNew(_ new: NewTodo, depth: Int) {
            lines.append(Line(text: indent(depth) + emptyItem + oneLine(new.title), id: nil))
            lines += new.children.map { Line(text: indent(depth + 1) + emptyItem + oneLine($0), id: nil) }
        }
        var visited = Set<String>()
        func visit(_ todo: RemoteTodo, depth: Int) {
            guard visited.insert(todo.id).inserted else { return }
            let box = done.contains(todo.id) ? "- [x] " : emptyItem
            lines.append(Line(text: indent(depth) + box + oneLine(todo.title), id: todo.id))
            for child in children[todo.id] ?? [] { visit(child, depth: depth + 1) }
            for new in draft.added where new.parentID == todo.id { addNew(new, depth: depth + 1) }
        }
        for todo in roots { visit(todo, depth: 0) }
        for todo in todos { visit(todo, depth: 0) } // parents that loop back to their children
        for new in draft.added where new.parentID.map({ !visited.contains($0) }) ?? true { addNew(new, depth: 0) }
        lines.append(Line(text: emptyItem, id: nil))
        return lines
    }

    /// Checked lines of server todos are to be completed; filled, unchecked lines typed here are to be added,
    /// the ones indented under a new line as its steps.
    static func draft(from lines: [Line]) -> TodoDraft {
        // A server line's root is the top-level todo it belongs to: new steps go under that one.
        enum Owner { case server(id: String, root: String), new(Int) }
        var draft = TodoDraft()
        var ancestors: [(depth: Int, owner: Owner)] = []
        for line in lines {
            let item = parse(line.text)
            let depth = indentDepth(line.text)
            while let last = ancestors.last, last.depth >= depth { ancestors.removeLast() }
            if let id = line.id {
                if item.checked && !draft.done.contains(id) { draft.done.append(id) }
                var root = id
                if case .server(_, let parentRoot)? = ancestors.last?.owner { root = parentRoot }
                ancestors.append((depth, .server(id: id, root: root)))
                continue
            }
            guard !item.checked, !item.title.isEmpty else { continue }
            switch ancestors.last?.owner {
            case .new(let index)?:
                draft.added[index].children.append(item.title) // steps go one level deep
            case .server(_, let root)?:
                draft.added.append(NewTodo(title: item.title, parentID: root))
            case nil:
                draft.added.append(NewTodo(title: item.title))
            }
            if case .new(let index)? = ancestors.last?.owner {
                ancestors.append((depth, .new(index)))
            } else {
                ancestors.append((depth, .new(draft.added.count - 1)))
            }
        }
        return draft
    }

    static func parse(_ line: String) -> (checked: Bool, title: String) {
        let text = line as NSString
        guard let match = item.firstMatch(in: line, range: NSRange(location: 0, length: text.length)) else {
            return (false, line.trimmingCharacters(in: .whitespaces))
        }
        let box = match.range(at: 1)
        let checked = box.location != NSNotFound && text.substring(with: box).lowercased() == "x"
        return (checked, text.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces))
    }

    /// Nesting level from the leading tabs (or each 4 spaces).
    static func indentDepth(_ line: String) -> Int {
        var tabs = 0, spaces = 0
        for character in line {
            if character == "\t" { tabs += 1 } else if character == " " { spaces += 1 } else { break }
        }
        return tabs + spaces / 4
    }

    /// The "[ ]" of the task item on the line holding `index`.
    static func box(inLineAt index: Int, of text: NSString) -> NSRange? {
        let line = text.lineRange(for: NSRange(location: min(index, text.length), length: 0))
        return boxPattern.firstMatch(in: text as String, range: line)?.range(at: 1)
    }

    private static let item = try! NSRegularExpression(pattern: #"^[ \t]*(?:[-*+][ \t]+)?(?:\[([ xX])\](?:[ \t]+|$))?(.*)$"#)
    private static let boxPattern = try! NSRegularExpression(pattern: #"^[ \t]*[-*+][ \t]+(\[[ xX]\])"#, options: .anchorsMatchLines)

    private static func indent(_ depth: Int) -> String {
        String(repeating: "\t", count: depth)
    }

    private static func oneLine(_ title: String) -> String {
        title.components(separatedBy: .newlines).joined(separator: " ")
    }
}

/// Clicking a box checks or unchecks it, as an edit that ⌘Z takes back.
final class TodoTextView: NSTextView {
    override func mouseDown(with event: NSEvent) {
        let text = string as NSString
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        guard isEditable, event.clickCount == 1, let box = TodoSheet.box(inLineAt: index, of: text),
              index >= text.lineRange(for: NSRange(location: box.location, length: 0)).location,
              index <= NSMaxRange(box) else {
            super.mouseDown(with: event)
            return
        }
        window?.makeFirstResponder(self)
        let mark = NSRange(location: box.location + 1, length: 1)
        let replacement = text.substring(with: mark) == " " ? "x" : " "
        guard shouldChangeText(in: mark, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: mark, with: replacement) // keeps the line's todo id
        didChangeText()
        undoManager?.setActionName(replacement == "x" ? String(localized: "Check") : String(localized: "Uncheck"))
    }
}

/// The pinned todo tab: the connected server's open todos as a checklist, edited like a note.
/// Checking a box or typing a new line only marks it; ⌘↩ sends the marks, and they survive a restart until then.
@MainActor
final class TodoEditorView: NSView, NSTextViewDelegate {
    /// On a line's text: the id of the server todo the line shows.
    static let idKey = NSAttributedString.Key("QuotepadTodoID")
    private static let draftKey = "todoDraft"

    let textView = TodoTextView(usingTextLayoutManager: true)
    var baseAttributes: () -> [NSAttributedString.Key: Any] = { [:] }
    /// The count or pending marks changed (the tab title shows them).
    var onChange: (() -> Void)?
    var onToast: ((_ title: String, _ detail: String?, _ style: ToastView.Style) -> Void)?

    private let scrollView = NSScrollView()
    private let header = NSTextField(labelWithString: "")
    private let footer = NSTextField(labelWithString: "")
    private let layoutDelegate = MarkdownLayoutDelegate()
    private let undo = UndoManager()

    private var server: String?
    /// The last list from the server; nil until one arrives.
    private var todos: [RemoteTodo]?
    private(set) var draft = TodoDraft()
    private var editedTitles = 0
    private var loading = false
    private var loadError: String?
    private var sending = false
    private var reloadGeneration = 0
    /// What the list had before a send that broke off without an answer.
    struct Unconfirmed {
        let known: Set<String>
        /// Whether `known` is today's focus: only the same kind of list tells what's new in it.
        let isFocus: Bool
    }
    /// Lines that turn up in the next list did arrive, and aren't sent again.
    var unconfirmed: Unconfirmed?
    private var refreshTimer: Timer?
    private static let refreshInterval: TimeInterval = 30
    /// A list arrived mid-composition; shown once the composition ends.
    private var pendingRender = false
    private var pendingListing: (listing: TodoService.Listing, quietly: Bool)?
    /// Marks and new lines on todos outside `listedSection`: kept, and not sent, until they're on screen again.
    private var hiddenDraft = TodoDraft()
    /// Whether `todos` is today's focus list (nil before the first list).
    private var listedFocus: Bool?
    /// The one section `todos` is narrowed to; nil for the whole list.
    private var listedSection: TodoSection?
    /// Every id in the last list, including the ones outside `listedSection`.
    private var listedIDs: Set<String> = []
    /// The last list was cut off, so a todo missing from it may still be open.
    private var listedTruncated = false
    /// The section on screen, or the chosen one before the first list.
    private var shownSection: TodoSection? { listedFocus == nil ? TodoService.shared.selectedSection : listedSection }
    /// Why the focus list is empty, for the footer.
    private var focusNote: String?

    /// Top-level todos only, so a todo with steps counts once.
    var openCount: Int {
        guard let todos else { return 0 }
        let ids = Set(todos.map(\.id))
        return todos.filter { $0.parentID.map { !ids.contains($0) } ?? true }.count
    }

    var hasPending: Bool { !draft.isEmpty }

    override init(frame: NSRect) {
        super.init(frame: frame)
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        addSubview(scrollView)

        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = self
        textView.textColor = .labelColor
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.textContainerInset = NSSize(width: 5, height: 10)
        textView.textLayoutManager?.delegate = layoutDelegate
        scrollView.documentView = textView

        header.font = .systemFont(ofSize: 12, weight: .semibold)
        header.textColor = .secondaryLabelColor
        header.lineBreakMode = .byTruncatingTail
        addSubview(header)

        footer.font = .systemFont(ofSize: 11)
        footer.textColor = .secondaryLabelColor
        footer.lineBreakMode = .byTruncatingTail
        addSubview(footer)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// While the tab is on screen, changes made on other devices show up on their own.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshTimer?.invalidate()
        refreshTimer = nil
        guard window != nil else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshIfIdle() }
        }
    }

    private func refreshIfIdle() {
        guard window?.isVisible == true, !isHidden, !loading, !sending,
              !textView.hasMarkedText(), textView.selectedRange().length == 0 else { return }
        reload(quietly: true)
    }

    override func layout() {
        super.layout()
        let footerHeight: CGFloat = 22
        let headerHeight: CGFloat = 24
        header.frame = NSRect(x: 10, y: bounds.height - headerHeight + 2, width: max(0, bounds.width - 20), height: 16)
        footer.frame = NSRect(x: 10, y: 4, width: max(0, bounds.width - 20), height: 16)
        scrollView.frame = NSRect(x: 0, y: footerHeight, width: bounds.width,
                                  height: max(0, bounds.height - footerHeight - headerHeight))
    }

    func applyFont() {
        textView.font = baseAttributes()[.font] as? NSFont
        restyle()
    }

    /// The look changed, or the choice between today's focus and the whole list, or of its section.
    func settingsChanged() {
        applyFont()
        guard let listedFocus, !isHidden else { return }
        if listedFocus != TodoService.shared.listsFocus || listedSection?.id != TodoService.shared.selectedSection?.id { reload() }
    }

    /// The device's local day, as the app keys its focus list (yyyy-MM-dd).
    static func dayKey(_ date: Date = Date(), calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    // MARK: - Loading

    /// `quietly`: an unchanged list leaves the text (and its undo history) alone.
    func reload(quietly: Bool = false) {
        guard TodoService.shared.supportsTodos, !sending else { return }
        if server != TodoService.shared.serverURL {
            server = TodoService.shared.serverURL
            todos = nil
            listedSection = nil
            listedIDs = []
            listedTruncated = false
            draft = loadDraft()
            hiddenDraft = TodoDraft()
            unconfirmed = nil
            pendingListing = nil
            render()
        }
        reloadGeneration += 1
        let generation = reloadGeneration
        loading = true
        updateFooter()
        Task { [weak self] in
            do {
                let listing = try await TodoService.shared.listTodos()
                guard let self, generation == self.reloadGeneration else { return }
                self.loading = false
                self.loadError = nil
                self.show(listing, quietly: quietly)
            } catch {
                guard let self, generation == self.reloadGeneration else { return }
                self.loading = false
                self.loadError = TodoService.message(for: error)
                self.updateFooter()
            }
        }
    }

    func show(_ listing: TodoService.Listing, quietly: Bool = false) {
        if textView.hasMarkedText() { // the text being composed isn't in the draft yet
            pendingListing = (listing, quietly)
            updateFooter()
            return
        }
        pendingListing = nil
        let before = (todos, listedFocus, listedSection, focusNote, draft)
        dropArrived(in: listing)
        listedFocus = listing.isFocus
        listedSection = listing.isFocus ? nil : listing.sections?.first { $0.id == Settings.shared.todoSectionID }
        listedIDs = Set(listing.todos.map(\.id))
        listedTruncated = listing.truncated
        focusNote = nil
        if listing.isFocus && listing.focusDate != Self.dayKey() {
            // The server's list is from another day: the app hasn't picked today's yet.
            todos = []
            focusNote = String(localized: "Today's focus hasn't been picked yet")
        } else {
            todos = listedSection.map { Self.todos(listing.todos, inSection: $0.id) } ?? listing.todos
            if listing.isFocus && listing.todos.isEmpty { focusNote = String(localized: "Today's focus is empty") }
        }
        settleDraft()
        if quietly, before == (todos, listedFocus, listedSection, focusNote, draft) { updateFooter() } else { render() }
    }

    /// The todos of one section, with everything under them.
    static func todos(_ todos: [RemoteTodo], inSection id: String) -> [RemoteTodo] {
        var kept = Set(todos.filter { $0.sectionID == id }.map(\.id))
        var changed = true
        while changed {
            changed = false
            for todo in todos where !kept.contains(todo.id) {
                if let parent = todo.parentID, kept.contains(parent) {
                    kept.insert(todo.id)
                    changed = true
                }
            }
        }
        return todos.filter { kept.contains($0.id) }
    }

    private func dropArrived(in listing: TodoService.Listing) {
        guard let last = unconfirmed, last.isFocus == listing.isFocus else { return }
        draft.added = Self.removingArrived(from: draft.added, known: last.known, listed: listing.todos,
                                           underParent: TodoService.shared.supports(.parentID))
        unconfirmed = nil
    }

    /// The new lines still to send: the ones whose title shows up as a todo that wasn't `known` are already there.
    /// A line with many steps goes out in several calls, so each part is looked up on its own.
    static func removingArrived(from added: [NewTodo], known: Set<String>, listed: [RemoteTodo], underParent: Bool = true) -> [NewTodo] {
        var arrived = listed.filter { !known.contains($0.id) }
        return added.flatMap { new -> [NewTodo] in
            let parts = TodoService.payload(for: new, underParent: underParent)
            let left = parts.filter { part in
                guard let index = arrived.firstIndex(where: {
                    $0.title == part["title"] as? String
                        && (new.parentID == nil || $0.parentID == nil || $0.parentID == new.parentID)
                }) else { return true }
                arrived.remove(at: index)
                return false
            }
            if left.count == parts.count { return [new] }
            return left.map { part in
                NewTodo(title: part["title"] as? String ?? "",
                        children: (part["children"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String },
                        parentID: new.parentID)
            }
        }
    }

    /// Fits the draft to the list: marks on todos that are gone are dropped, and what belongs to another
    /// section is set aside until that section is on screen.
    private func settleDraft() {
        guard let todos else { return }
        let visible = Set(todos.map(\.id))
        if listedFocus == false { // today's focus doesn't tell what the sections still have
            draft.done += hiddenDraft.done.filter { !draft.done.contains($0) }
            draft.added += hiddenDraft.added
            hiddenDraft = TodoDraft()
            hiddenDraft.done = draft.done.filter { !visible.contains($0) && (listedIDs.contains($0) || listedTruncated) }
            let isHidden = { (new: NewTodo) in new.parentID.map { !visible.contains($0) && self.listedIDs.contains($0) } ?? false }
            hiddenDraft.added = draft.added.filter(isHidden)
            draft.added.removeAll(where: isHidden)
        }
        draft.done = draft.done.filter(visible.contains) // done elsewhere meanwhile
        for index in draft.added.indices where draft.added[index].parentID.map({ !visible.contains($0) }) ?? false {
            draft.added[index].parentID = nil // its todo is gone: added on its own
        }
        saveDraft()
    }

    /// Rebuilds the text from the list and the draft, keeping the caret on the line it was on.
    private func render() {
        if textView.hasMarkedText() { pendingRender = true; return }
        pendingRender = false
        guard let storage = textView.textStorage else { return }
        settleDraft()
        let text = storage.string as NSString
        let caret = min(textView.selectedRange().location, text.length)
        let caretLine = text.lineRange(for: NSRange(location: caret, length: 0))
        let caretText = text.substring(with: caretLine).trimmingCharacters(in: .newlines)
        let column = caret - caretLine.location

        let lines = TodoSheet.lines(for: todos ?? [], draft: draft)
        let result = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            let piece = NSMutableAttributedString(string: line.text)
            if let id = line.id { piece.addAttribute(Self.idKey, value: id, range: NSRange(location: 0, length: piece.length)) }
            result.append(piece)
            if index < lines.count - 1 { result.append(NSAttributedString(string: "\n")) }
        }
        storage.setAttributedString(result)
        undo.removeAllActions()
        editedTitles = 0

        let newText = storage.string as NSString
        var location = newText.length
        if text.length > 0, let match = lines.lastIndex(where: { $0.text == caretText }) {
            let start = lines[..<match].reduce(0) { $0 + ($1.text as NSString).length + 1 }
            location = start + min(column, (caretText as NSString).length)
        }
        textView.setSelectedRange(NSRange(location: location, length: 0))
        restyle()
        updateFooter()
        onChange?()
    }

    // MARK: - Sending

    /// ⌘↩: completes the checked todos and adds the new lines. What fails stays marked for the next try.
    func send() {
        guard !sending, !textView.hasMarkedText() else { return }
        let outgoing = draft
        guard !outgoing.isEmpty else {
            onToast?(String(localized: "Nothing to send"), String(localized: "Check a box or write a new line, then ⌘↩"), .info)
            return
        }
        // Lines typed in today's focus or in a section go there, so they stay on the list they were typed in.
        let (toFocus, section) = (listedFocus == true, shownSection?.id)
        sending = true
        reloadGeneration += 1 // a list on its way could switch the section under the send
        loading = false
        textView.isEditable = false
        updateFooter()
        Task { [weak self] in
            var gone: Set<String> = []
            var failed: [String] = []
            var completed = 0
            var problem: String?
            var outgoing = outgoing
            if let self, let last = self.unconfirmed {
                // The last send got no answer: see what arrived before sending the rest.
                do {
                    let listing = try await TodoService.shared.listTodos(focus: last.isFocus)
                    if listing.isFocus == toFocus {
                        self.show(listing)
                    } else {
                        self.dropArrived(in: listing)
                        self.render()
                    }
                    outgoing = self.draft
                } catch {
                    self.sending = false
                    self.textView.isEditable = true
                    self.updateFooter()
                    self.onToast?(TodoService.message(for: error), String(localized: "⌘↩ again for the rest"), .warning)
                    return
                }
            }
            // Without a whole list from before, an old todo with the same title would pass for a new line.
            let before = self.flatMap { view in
                view.todos == nil || view.listedTruncated ? nil : Unconfirmed(known: view.listedIDs, isFocus: toFocus)
            }
            for id in outgoing.done {
                switch await TodoService.shared.completeTodo(id: id) {
                case .completed:
                    completed += 1
                    gone.insert(id)
                case .stale:
                    gone.insert(id)
                case .failed(let message):
                    failed.append(id)
                    problem = problem ?? message
                }
            }
            let (sentItems, notice, error) = await TodoService.shared.addTodos(outgoing.added, focus: toFocus, sectionID: section)
            let added = outgoing.added.prefix(sentItems).reduce(0) { $0 + 1 + $1.children.count }
            if let error { problem = problem ?? TodoService.message(for: error) }

            guard let self else { return }
            self.sending = false
            self.textView.isEditable = true
            self.draft = TodoDraft(done: failed, added: Array(outgoing.added.dropFirst(sentItems)))
            self.saveDraft()
            if let error, TodoService.mayHaveArrived(error) { self.unconfirmed = before }
            // Off the screen right away, so a failed reload can't leave them to be sent twice.
            if let todos = self.todos {
                let left = Self.removing(gone, from: todos)
                self.listedIDs.subtract(Set(todos.map(\.id)).subtracting(left.map(\.id)))
                self.todos = left
            }
            self.render()

            var parts: [String] = []
            if completed > 0 { parts.append(String(localized: "Done \(completed)")) }
            if added > 0 { parts.append(String(localized: "Added \(added)")) }
            if let problem {
                self.onToast?(problem, (parts.isEmpty ? "" : String(localized: "\(parts.joined(separator: " · ")) sent · ")) + String(localized: "⌘↩ again for the rest"), .warning)
            } else {
                if let notice {
                    self.onToast?(notice, parts.joined(separator: " · "), .warning)
                } else if parts.isEmpty {
                    self.onToast?(String(localized: "Reloaded the list"), String(localized: "It changed on another device"), .info)
                } else {
                    self.onToast?(String(localized: "Sent"), parts.joined(separator: " · "), .success)
                }
            }
            self.reload()
        }
    }

    /// The todos left once `ids` and everything under them are done.
    static func removing(_ ids: Set<String>, from todos: [RemoteTodo]) -> [RemoteTodo] {
        var removed = ids
        var changed = true
        while changed {
            changed = false
            for todo in todos where !removed.contains(todo.id) {
                if let parent = todo.parentID, removed.contains(parent) {
                    removed.insert(todo.id)
                    changed = true
                }
            }
        }
        return todos.filter { !removed.contains($0.id) }
    }

    // MARK: - Editing

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    func textDidChange(_ notification: Notification) {
        guard !textView.hasMarkedText() else { return }
        if pendingRender { render(); return }
        let lines = currentLines()
        var parsed = TodoSheet.draft(from: lines)
        if todos == nil { parsed.done = draft.done } // marks on a list not shown yet
        draft = parsed
        saveDraft()
        let titles = Dictionary((todos ?? []).map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        editedTitles = lines.filter { line in
            line.id.map { titles[$0] != nil && TodoSheet.parse(line.text).title != titles[$0] } ?? false
        }.count
        restyle()
        updateFooter()
        onChange?()
        if let (listing, quietly) = pendingListing { show(listing, quietly: quietly) }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        updateTypingAttributes()
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let range = textView.selectedRange()
            switch Markdown.continuation(in: textView.string as NSString, caret: range.location) {
            case .next(let marker): textView.insertText("\n" + marker, replacementRange: range)
            case .end, .outdent: break // an empty item stays: it's where the next todo goes
            case nil: textView.insertText("\n" + TodoSheet.emptyItem, replacementRange: range)
            }
            return true
        case #selector(NSResponder.insertTab(_:)):
            indentLine(outdent: false)
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            indentLine(outdent: true)
            return true
        default:
            return false
        }
    }

    /// Tab nests a new line under the line above (one level deeper at most); Shift-Tab takes it back out.
    /// A server todo's line keeps its place: moving it isn't something the server can take.
    private func indentLine(outdent: Bool) {
        guard let storage = textView.textStorage else { return }
        let text = storage.string as NSString
        let selection = textView.selectedRange()
        let line = text.lineRange(for: NSRange(location: selection.location, length: 0))
        var hasID = false
        storage.enumerateAttribute(Self.idKey, in: line) { value, _, stop in
            if value != nil { hasID = true; stop.pointee = true }
        }
        guard !hasID else { return }
        let depth = TodoSheet.indentDepth(text.substring(with: line))
        let edit: NSRange
        let replacement: String
        if outdent {
            guard depth > 0 else { return }
            var length = 0
            while length < 4, line.location + length < text.length, text.character(at: line.location + length) == 0x20 { length += 1 }
            if length == 0 || length < 4 && text.character(at: line.location + length) == 0x09 { length += 1 }
            edit = NSRange(location: line.location, length: length)
            replacement = ""
        } else {
            guard line.location > 0 else { return }
            let above = text.lineRange(for: NSRange(location: line.location - 1, length: 0))
            guard depth <= TodoSheet.indentDepth(text.substring(with: above)) else { return }
            edit = NSRange(location: line.location, length: 0)
            replacement = "\t"
        }
        textView.insertText(replacement, replacementRange: edit)
        let shift = (replacement as NSString).length - edit.length
        textView.setSelectedRange(NSRange(location: max(line.location, selection.location + shift), length: selection.length))
    }

    /// The lines with the todo each shows. A line split by Return keeps its todo on the first half only,
    /// or on the second when the first is left empty (Return before the title).
    private func currentLines() -> [TodoSheet.Line] {
        guard let storage = textView.textStorage else { return [] }
        let text = storage.string as NSString
        var seen = Set<String>()
        var lines: [TodoSheet.Line] = []
        var copies: [NSRange] = []
        var lastRange = NSRange(location: 0, length: 0)
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byLines) { line, range, _, _ in
            defer { lastRange = range }
            var lineID: String?
            storage.enumerateAttribute(Self.idKey, in: range) { value, run, _ in
                guard let id = value as? String else { return }
                if lineID == nil, !seen.contains(id) {
                    lineID = id
                } else if lineID == nil, let last = lines.last, last.id == id,
                          TodoSheet.parse(last.text).title.isEmpty, !TodoSheet.parse(line ?? "").title.isEmpty {
                    lineID = id
                    lines[lines.count - 1] = TodoSheet.Line(text: last.text, id: nil)
                    copies.append(lastRange)
                } else if id != lineID {
                    copies.append(run)
                }
            }
            if let lineID { seen.insert(lineID) }
            lines.append(TodoSheet.Line(text: line ?? "", id: lineID))
        }
        for run in copies { storage.removeAttribute(Self.idKey, range: run) }
        return lines
    }

    private func restyle() {
        guard let storage = textView.textStorage, !textView.hasMarkedText() else { return }
        Markdown.style(storage, base: baseAttributes(), numbering: Settings.shared.listNumbering)
        if let layoutManager = textView.textLayoutManager {
            layoutManager.invalidateLayout(for: layoutManager.documentRange)
            layoutManager.textViewportLayoutController.layoutViewport()
        }
        updateTypingAttributes()
    }

    private func updateTypingAttributes() {
        guard !textView.hasMarkedText() else { return }
        textView.typingAttributes = Markdown.typingAttributes(
            at: textView.selectedRange().location, in: textView.string as NSString, base: baseAttributes())
    }

    /// What the list is: today's focus (with the date), one section, or every open todo.
    static func headerText(focus: Bool, section: String? = nil, date: Date = Date()) -> String {
        guard focus else { return section ?? "All Todos" }
        return "Today Focus · " + headerDate.string(from: date)
    }

    /// The day in the user's own language and order (e.g. 12월 5일 토요일, Saturday, December 5).
    private static let headerDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMMdEEEE")
        return formatter
    }()

    private func updateFooter() {
        header.stringValue = Self.headerText(focus: listedFocus ?? TodoService.shared.listsFocus, section: shownSection?.title)
        var parts: [String] = []
        if sending {
            parts.append(String(localized: "Sending…"))
        } else if !draft.isEmpty {
            var counts: [String] = []
            if !draft.done.isEmpty { counts.append(String(localized: "Done \(draft.done.count)")) }
            if !draft.added.isEmpty { counts.append(String(localized: "Added \(draft.addedCount)")) }
            parts.append(String(localized: "⌘↩ to send · ") + counts.joined(separator: " · "))
        } else if loading && todos == nil {
            parts.append(String(localized: "Loading…"))
        } else {
            parts.append(String(localized: "Check boxes or write new lines, then send them with ⌘↩"))
        }
        if editedTitles > 0 { parts.append(String(localized: "Title edits aren't sent")) }
        if draft.added.contains(where: { $0.parentID != nil }) && !TodoService.shared.supports(.parentID) {
            parts.append(String(localized: "Lines under existing todos are added on their own"))
        }
        let cantAddThere = listedFocus == true && !TodoService.shared.supports(.addToFocus)
            || shownSection != nil && !TodoService.shared.supports(.addToSection)
        if cantAddThere && draft.added.contains(where: { $0.parentID == nil }) {
            parts.append(String(localized: "New todos go to the main list"))
        }
        if let focusNote, draft.isEmpty, !sending { parts = [focusNote] }
        if let loadError, !sending { parts.insert("⚠︎ " + loadError, at: 0) }
        footer.stringValue = parts.joined(separator: " · ")
        footer.textColor = draft.isEmpty ? .secondaryLabelColor : .labelColor
    }

    // MARK: - Draft

    private struct StoredDraft: Codable {
        let server: String
        let draft: TodoDraft
    }

    private func loadDraft() -> TodoDraft {
        guard let data = UserDefaults.standard.data(forKey: Self.draftKey),
              let stored = try? JSONDecoder().decode(StoredDraft.self, from: data),
              stored.server == server else { return TodoDraft() }
        return stored.draft
    }

    private func saveDraft() {
        guard let server else { return }
        let draft = TodoDraft(done: draft.done + hiddenDraft.done, added: draft.added + hiddenDraft.added)
        if draft.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.draftKey)
        } else if let data = try? JSONEncoder().encode(StoredDraft(server: server, draft: draft)) {
            UserDefaults.standard.set(data, forKey: Self.draftKey)
        }
    }
}
