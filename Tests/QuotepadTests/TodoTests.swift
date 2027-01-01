import XCTest
@testable import Quotepad

final class TodoCommandTests: XCTestCase {
    func testTitleAfterTrigger() {
        XCTAssertEqual(TodoCommand.title(in: "/t buy milk"), "buy milk")
        XCTAssertEqual(TodoCommand.title(in: "  /T   buy milk  "), "buy milk")
        XCTAssertEqual(TodoCommand.title(in: "/ㅅ 기획서 쓰기"), "기획서 쓰기")
    }

    func testNotACommand() {
        XCTAssertNil(TodoCommand.title(in: "/t"))
        XCTAssertNil(TodoCommand.title(in: "/t   "))
        XCTAssertNil(TodoCommand.title(in: "/table x"))
        XCTAssertNil(TodoCommand.title(in: "note /t buy milk"))
    }

    func testSentLine() {
        XCTAssertEqual(TodoCommand.sentLine("buy milk"), "~~buy milk~~ ✓")
    }
}

@MainActor
final class SentLineTests: XCTestCase {
    func testFindsWholeLineOnly() {
        let text = "/t buy milk now\n/t buy milk\nend" as NSString
        let range = AppDelegate.wholeLineRange(of: "/t buy milk", in: text)
        XCTAssertEqual(range, NSRange(location: 16, length: 11))
    }

    func testLastLineWithoutNewline() {
        let text = "a\n/t x" as NSString
        XCTAssertEqual(AppDelegate.wholeLineRange(of: "/t x", in: text), NSRange(location: 2, length: 4))
        XCTAssertNil(AppDelegate.wholeLineRange(of: "/t y", in: text))
    }
}

@MainActor
final class MCPParsingTests: XCTestCase {
    func testEventStreamReplyPicksMatchingID() {
        let body = """
        event: message
        data: {"jsonrpc":"2.0","method":"notifications/progress","params":{}}

        event: message
        data: {"jsonrpc":"2.0","id":3,"result":{"tools":[]}}


        """
        let reply = MCPClient.eventStreamReply(Data(body.utf8), id: 3)
        XCTAssertNotNil(reply?["result"])
        XCTAssertNil(MCPClient.eventStreamReply(Data(body.utf8), id: 4))
    }

    func testResourceMetadataFromChallenge() {
        let header = #"Bearer realm="x", resource_metadata="https://example.com/.well-known/oauth-protected-resource/mcp", scope="todos""#
        XCTAssertEqual(OAuth.parameter("resource_metadata", in: header),
                       "https://example.com/.well-known/oauth-protected-resource/mcp")
        XCTAssertNil(OAuth.parameter("error", in: header))
    }

    func testBase64URLHasNoPadding() {
        XCTAssertEqual(OAuth.base64URL(Data([0xfb, 0xff])), "-_8")
    }

    func testOriginDropsPath() {
        XCTAssertEqual(OAuth.origin(of: URL(string: "https://example.com:8443/api/mcp")!).absoluteString,
                       "https://example.com:8443")
    }
}

final class TodoSheetTests: XCTestCase {
    private let todos = [
        RemoteTodo(id: "a", title: "Plan", parentID: nil),
        RemoteTodo(id: "b", title: "Outline", parentID: "a"),
        RemoteTodo(id: "c", title: "Mail", parentID: "gone"),
    ]

    func testLinesNestChildrenAndEndWithAnEmptyItem() {
        let lines = TodoSheet.lines(for: todos, draft: TodoDraft(done: ["b"], added: [
            NewTodo(title: "Step", parentID: "a"), NewTodo(title: "New", children: ["Sub"]),
        ]))
        XCTAssertEqual(lines, [
            .init(text: "- [ ] Plan", id: "a"),
            .init(text: "\t- [x] Outline", id: "b"),
            .init(text: "\t- [ ] Step", id: nil),
            .init(text: "- [ ] Mail", id: "c"),
            .init(text: "- [ ] New", id: nil),
            .init(text: "\t- [ ] Sub", id: nil),
            .init(text: "- [ ] ", id: nil),
        ])
    }

    func testDraftTakesCheckedTodosAndFilledNewLines() {
        let draft = TodoSheet.draft(from: [
            .init(text: "- [x] Plan", id: "a"),
            .init(text: "\t- [ ] Outline", id: "b"),
            .init(text: "- [ ] Buy milk ", id: nil),
            .init(text: "- [x] done here already", id: nil),
            .init(text: "plain line", id: nil),
            .init(text: "- [ ] ", id: nil),
            .init(text: "", id: nil),
        ])
        XCTAssertEqual(draft, TodoDraft(done: ["a"], added: [NewTodo(title: "Buy milk"), NewTodo(title: "plain line")]))
    }

    func testIndentedNewLinesBecomeSteps() {
        let draft = TodoSheet.draft(from: [
            .init(text: "- [ ] Plan", id: "a"),
            .init(text: "\t- [ ] Under plan", id: nil),
            .init(text: "\t\t- [ ] Its step", id: nil),
            .init(text: "- [ ] Trip", id: nil),
            .init(text: "\t- [ ] Pack", id: nil),
            .init(text: "\t\t- [ ] Socks", id: nil),
            .init(text: "    - [ ] Tickets", id: nil),
            .init(text: "- [ ] ", id: nil),
        ])
        XCTAssertEqual(draft.added, [
            NewTodo(title: "Under plan", children: ["Its step"], parentID: "a"),
            NewTodo(title: "Trip", children: ["Pack", "Socks", "Tickets"]),
        ])
        XCTAssertEqual(draft.addedCount, 6)
    }

    func testOldDraftsWithPlainTitlesStillLoad() throws {
        let draft = try JSONDecoder().decode(TodoDraft.self, from: Data(#"{"done":[],"added":["Buy milk"]}"#.utf8))
        XCTAssertEqual(draft.added, [NewTodo(title: "Buy milk")])
    }

    @MainActor
    func testPayloadSplitsStepsPastTheLimit() {
        let item = NewTodo(title: "Trip", children: (1...12).map { "s\($0)" })
        let payload = TodoService.payload(for: item, underParent: true)
        XCTAssertEqual(payload.count, 3)
        XCTAssertEqual((payload[0]["children"] as? [[String: String]])?.count, 10)
        XCTAssertEqual(payload[2]["title"] as? String, "s12")
    }

    @MainActor
    func testStepsOfAnExistingTodoCarryItsIDWhenTheServerTakesIt() {
        let item = NewTodo(title: "Outline", children: ["Intro"], parentID: "a")
        XCTAssertEqual(TodoService.payload(for: item, underParent: true).map { $0["parentId"] as? String }, ["a", "a"])
        XCTAssertEqual(TodoService.payload(for: item, underParent: true).map { $0["title"] as? String }, ["Outline", "Intro"])
        let plain = TodoService.payload(for: item, underParent: false)
        XCTAssertEqual(plain.count, 1)
        XCTAssertNil(plain[0]["parentId"])
    }

    @MainActor
    func testOnlyTheTodoItselfGoesToFocus() {
        let item = NewTodo(title: "Outline", children: ["Intro"])
        let payload = TodoService.payload(for: item, underParent: true, focus: true)
        XCTAssertEqual(payload.count, 1)
        XCTAssertEqual(payload[0]["focus"] as? Bool, true)
        XCTAssertNil((payload[0]["children"] as? [[String: Any]])?[0]["focus"])
        XCTAssertNil(TodoService.payload(for: item, underParent: true)[0]["focus"])
        let step = NewTodo(title: "Intro", parentID: "a")
        XCTAssertNil(TodoService.payload(for: step, underParent: true, focus: true)[0]["focus"])
    }

    @MainActor
    func testNowCarriesTheLocalOffset() {
        let date = ISO8601DateFormatter().date(from: "2026-12-02T16:30:00Z")!
        XCTAssertEqual(TodoService.now(date, timeZone: TimeZone(identifier: "Asia/Seoul")!), "2026-12-03T01:30:00+09:00")
    }

    func testLinesUnderAServerStepGoUnderItsTopLevelTodo() {
        let draft = TodoSheet.draft(from: [
            .init(text: "- [ ] Plan", id: "a"),
            .init(text: "\t- [ ] Outline", id: "b"),
            .init(text: "\t\t- [ ] Intro", id: nil),
        ])
        XCTAssertEqual(draft.added, [NewTodo(title: "Intro", parentID: "a")])
    }

    @MainActor
    func testOptionsComeFromTheToolSchemas() {
        let schemas: [String: [String: Any]] = [
            "list_todos": ["properties": ["includeBacklog": [:], "focus": [:]]],
            "add_todo": ["properties": ["items": ["items": ["properties": ["title": [:], "parentId": [:], "focus": [:]]]]]],
        ]
        XCTAssertEqual(TodoService.options(in: schemas), [.focus, .parentID, .addToFocus])
        XCTAssertEqual(TodoService.options(in: ["list_todos": ["properties": ["includeBacklog": [:]]]]), [])
    }

    @MainActor
    func testSectionOptionComesFromTheToolSchema() {
        let schemas: [String: [String: Any]] = [
            "add_todo": ["properties": ["items": ["items": ["properties": ["title": [:], "sectionId": [:]]]]]],
            "list_todos": ["properties": ["sectionId": [:]]],
        ]
        XCTAssertEqual(TodoService.options(in: schemas), [.listSection, .addToSection])
    }

    @MainActor
    func testListingReadsSectionsWhenSent() throws {
        let todos: [[String: Any]] = [["id": "a", "title": "Plan", "sectionId": "s1"], ["id": "b", "title": "Mail", "sectionId": NSNull()]]
        let listing = try TodoService.listing(from: ["todos": todos, "sections": [["id": "s1", "title": "Work", "tab": "x"],
                                                                                  ["id": "s2", "title": "Empty"]]], isFocus: false)
        XCTAssertEqual(listing.sections, [TodoSection(id: "s1", title: "Work"), TodoSection(id: "s2", title: "Empty")])
        XCTAssertEqual(listing.todos.map(\.sectionID), ["s1", nil])
        let plain = try TodoService.listing(from: ["todos": [["id": "a", "title": "Plan"]]], isFocus: false)
        XCTAssertNil(plain.sections)
        XCTAssertNil(plain.todos[0].sectionID)
    }

    @MainActor
    func testSectionKeepsItsTodosAndEverythingUnderThem() {
        let listed = [
            RemoteTodo(id: "step", title: "Step", parentID: "b"),
            RemoteTodo(id: "a", title: "Plan", parentID: nil, sectionID: "s1"),
            RemoteTodo(id: "b", title: "Outline", parentID: "a"),
            RemoteTodo(id: "c", title: "Mail", parentID: nil, sectionID: "s2"),
            RemoteTodo(id: "d", title: "Loose", parentID: nil),
        ]
        XCTAssertEqual(TodoEditorView.todos(listed, inSection: "s1").map(\.id), ["step", "a", "b"])
        XCTAssertEqual(TodoEditorView.todos(listed, inSection: "none"), [])
    }

    @MainActor
    func testOnlyTopLevelTodosCarryTheSection() {
        let item = NewTodo(title: "Trip", children: (1...12).map { "s\($0)" })
        let payload = TodoService.payload(for: item, underParent: true, sectionID: "s1")
        XCTAssertEqual(payload.map { $0["sectionId"] as? String }, ["s1", "s1", "s1"])
        XCTAssertNil((payload[0]["children"] as? [[String: Any]])?[0]["sectionId"])
        let step = NewTodo(title: "Intro", parentID: "a")
        XCTAssertNil(TodoService.payload(for: step, underParent: true, sectionID: "s1")[0]["sectionId"])
        XCTAssertEqual(TodoService.payload(for: step, underParent: false, sectionID: "s1")[0]["sectionId"] as? String, "s1")
        XCTAssertNil(TodoService.payload(for: item, underParent: true)[0]["sectionId"])
    }

    @MainActor
    func testHeaderNamesTheListedSection() {
        XCTAssertEqual(TodoEditorView.headerText(focus: false), "All Todos")
        XCTAssertEqual(TodoEditorView.headerText(focus: false, section: "Work"), "Work")
        XCTAssertTrue(TodoEditorView.headerText(focus: true, section: "Work").hasPrefix("Today Focus · "))
    }

    @MainActor
    func testDayKeyIsTheLocalDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let date = ISO8601DateFormatter().date(from: "2026-12-02T16:30:00Z")! // 01:30 on Dec 3 in Seoul
        XCTAssertEqual(TodoEditorView.dayKey(date, calendar: calendar), "2026-12-03")
    }

    func testParse() {
        XCTAssertEqual(TodoSheet.parse("\t- [X] Outline").checked, true)
        XCTAssertEqual(TodoSheet.parse("- [ ]").title, "")
        XCTAssertEqual(TodoSheet.parse("* [ ] a [x] b").title, "a [x] b")
    }

    func testBoxIsFoundOnTheLineOnly() {
        let text = "intro\n\t- [ ] Outline" as NSString
        XCTAssertNil(TodoSheet.box(inLineAt: 2, of: text))
        XCTAssertEqual(TodoSheet.box(inLineAt: 10, of: text), NSRange(location: 9, length: 3))
    }

    @MainActor
    func testRemovingTakesChildrenAlong() {
        XCTAssertEqual(TodoEditorView.removing(["a"], from: todos).map(\.id), ["c"])
    }
}

@MainActor
final class TodoEditorTests: XCTestCase {
    private func editor(_ titles: [String]) -> TodoEditorView {
        let view = TodoEditorView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        view.baseAttributes = { [.font: NSFont.systemFont(ofSize: 14)] }
        view.show(listing(titles))
        return view
    }

    private func listing(_ titles: [String]) -> TodoService.Listing {
        TodoService.Listing(todos: titles.map { RemoteTodo(id: "id-" + $0, title: $0, parentID: nil) }, isFocus: false, focusDate: nil)
    }

    private func pressReturn(in view: TodoEditorView, before title: String) {
        let caret = (view.textView.string as NSString).range(of: title).location
        view.textView.setSelectedRange(NSRange(location: caret, length: 0))
        _ = view.textView(view.textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    }

    func testReturnBeforeATitleDoesNotCopyTheTodo() {
        let view = editor(["a", "b"])
        pressReturn(in: view, before: "a")
        XCTAssertEqual(view.draft, TodoDraft())
        view.show(listing(["a", "b"]))
        XCTAssertEqual(view.textView.string, "- [ ] a\n- [ ] b\n- [ ] ")
    }

    func testUndoneReturnKeepsTheTodo() {
        let view = editor(["a", "b"])
        pressReturn(in: view, before: "a")
        view.undoManager(for: view.textView)?.undo()
        XCTAssertEqual(view.textView.string, "- [ ] a\n- [ ] b\n- [ ] ")
        XCTAssertEqual(view.draft, TodoDraft())
    }

    func testQuietReloadOfTheSameListKeepsTheText() {
        let view = editor(["a"])
        view.textView.setSelectedRange(NSRange(location: 6, length: 0))
        view.textView.insertText("x", replacementRange: NSRange(location: 6, length: 0))
        view.show(listing(["a"]), quietly: true)
        XCTAssertTrue(view.textView.string.hasPrefix("- [ ] xa"))
        view.show(listing(["a", "b"]), quietly: true)
        XCTAssertEqual(view.textView.string, "- [ ] a\n- [ ] b\n- [ ] ")
    }

    func testLinesThatArrivedAreNotSentAgain() {
        let listed = [RemoteTodo(id: "1", title: "a", parentID: nil), RemoteTodo(id: "2", title: "b", parentID: nil)]
        // "a" was there before the send, so a new "a" is still to go out; "b" arrived once.
        let left = TodoEditorView.removingArrived(from: [NewTodo(title: "a"), NewTodo(title: "b"), NewTodo(title: "b")],
                                                  known: ["1"], listed: listed)
        XCTAssertEqual(left, [NewTodo(title: "a"), NewTodo(title: "b")])
    }

    func testOnlyTheStepsThatArrivedAreLeftOut() {
        let item = NewTodo(title: "Trip", children: (1...12).map { "s\($0)" }, parentID: "p")
        // The first call took the line and nine steps; the second got no answer.
        let listed = (["Trip"] + (1...9).map { "s\($0)" }).map { RemoteTodo(id: "new-" + $0, title: $0, parentID: "p") }
        XCTAssertEqual(TodoEditorView.removingArrived(from: [item], known: ["p"], listed: listed),
                       ["s10", "s11", "s12"].map { NewTodo(title: $0, parentID: "p") })
        XCTAssertEqual(TodoEditorView.removingArrived(from: [item], known: ["p"], listed: []), [item])
    }

    func testAnotherKindOfListDoesNotTellWhatArrived() {
        let view = editor(["a"])
        view.textView.insertText("milk", replacementRange: view.textView.selectedRange())
        // Sent from today's focus, which didn't have the main list's older "milk".
        view.unconfirmed = .init(known: ["id-a"], isFocus: true)
        view.show(listing(["a", "milk"]))
        XCTAssertEqual(view.draft.added, [NewTodo(title: "milk")])
        view.unconfirmed = .init(known: ["id-a"], isFocus: false)
        view.show(listing(["a", "milk"]))
        XCTAssertEqual(view.draft.added, [])
    }

    func testAListArrivingDuringCompositionKeepsTheText() {
        let view = editor(["a"])
        let text = view.textView
        text.insertText("환", replacementRange: text.selectedRange())
        text.setMarkedText("저", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(text.hasMarkedText())
        view.show(listing(["a", "b"]), quietly: true)
        XCTAssertFalse(text.string.contains("- [ ] b"))
        text.insertText("전", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(text.string, "- [ ] a\n- [ ] b\n- [ ] 환전\n- [ ] ")
        XCTAssertEqual(view.draft.added, [NewTodo(title: "환전")])
    }

    func testSwitchingSectionsKeepsWhatIsNotSent() {
        defer { Settings.shared.todoSectionID = nil }
        let all = TodoService.Listing(todos: [
            RemoteTodo(id: "1", title: "a", parentID: nil, sectionID: "s1"),
            RemoteTodo(id: "2", title: "b", parentID: nil, sectionID: "s2"),
        ], isFocus: false, focusDate: nil, sections: [TodoSection(id: "s1", title: "One"), TodoSection(id: "s2", title: "Two")])
        let view = TodoEditorView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        view.baseAttributes = { [.font: NSFont.systemFont(ofSize: 14)] }
        view.show(all)
        // "- [ ] a\n- [ ] b\n- [ ] ", from the end so the ranges hold
        view.textView.insertText("new", replacementRange: NSRange(location: 22, length: 0))
        view.textView.insertText("\n\t- [ ] step", replacementRange: NSRange(location: 15, length: 0))
        view.textView.insertText("x", replacementRange: NSRange(location: 11, length: 1))
        view.textView.insertText("x", replacementRange: NSRange(location: 3, length: 1))
        let full = view.draft
        XCTAssertEqual(full, TodoDraft(done: ["1", "2"], added: [NewTodo(title: "step", parentID: "2"), NewTodo(title: "new")]))

        Settings.shared.todoSectionID = "s1"
        view.show(all)
        XCTAssertEqual(view.textView.string, "- [x] a\n- [ ] new\n- [ ] ")
        XCTAssertEqual(view.draft, TodoDraft(done: ["1"], added: [NewTodo(title: "new")]))
        view.textView.insertText("!", replacementRange: NSRange(location: 17, length: 0)) // typing leaves the rest alone
        XCTAssertEqual(view.draft, TodoDraft(done: ["1"], added: [NewTodo(title: "new!")]))

        Settings.shared.todoSectionID = nil
        view.show(all)
        XCTAssertEqual(Set(view.draft.done), Set(full.done))
        XCTAssertEqual(Set(view.draft.added.map(\.title)), ["step", "new!"])
        XCTAssertEqual(view.draft.added.first { $0.title == "step" }?.parentID, "2")

        // Done elsewhere while its section was off the screen: the mark goes, the line stays as its own todo.
        Settings.shared.todoSectionID = "s1"
        view.show(all)
        var less = all
        less.todos.removeLast()
        view.show(less)
        XCTAssertEqual(view.draft.done, ["1"])
        XCTAssertEqual(view.draft.added.first { $0.title == "step" }, NewTodo(title: "step"))
    }

    func testErrorAfterSavingCountsAsAdded() {
        XCTAssertTrue(TodoService.savedDespiteError(MCPToolResult(structured: ["added": [["id": "1"]]], isError: true, text: "")))
        XCTAssertFalse(TodoService.savedDespiteError(MCPToolResult(structured: ["error": "invalid_parent"], isError: true, text: "")))
        XCTAssertTrue(TodoService.mayHaveArrived(URLError(.timedOut)))
        XCTAssertFalse(TodoService.mayHaveArrived(URLError(.notConnectedToInternet)))
        XCTAssertFalse(TodoService.mayHaveArrived(MCPError.rpc("no")))
    }

    func testReturnInsideATitleKeepsTheTodoOnTheFirstHalf() {
        let view = editor(["milk eggs"])
        pressReturn(in: view, before: "eggs")
        XCTAssertEqual(view.draft.added, [NewTodo(title: "eggs")])
    }
}
