import Cocoa
import Carbon.HIToolbox

// MARK: - Persistence model

struct NoteTab: Codable {
    var id: String
    var text: String
    /// Pinned tabs come first and can't be closed. Optional: notes saved before pinning don't have it.
    var pinned: Bool?

    var isPinned: Bool { pinned ?? false }
}

struct TabsState: Codable {
    var tabs: [NoteTab]
    var selectedIndex: Int
}

/// `QUOTEPAD_DATA_DIR` points a dev build at a separate folder, so it can run next to
/// the installed app (the single-instance lock lives in this folder too) without touching real notes.
let appSupportDir: URL = {
    let fm = FileManager.default
    let dir = ProcessInfo.processInfo.environment["QUOTEPAD_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Quotepad", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}()
let tabsFileURL = appSupportDir.appendingPathComponent("tabs.json")
let legacyNoteFileURL = appSupportDir.appendingPathComponent("note.txt")

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Held for the process lifetime (released by the OS even on kill -9) so two copies,
/// e.g. the login-item app and a dev build, never write the same tabs.json.
func acquireSingleInstanceLock() -> Bool {
    let fd = open(appSupportDir.appendingPathComponent(".lock").path, O_RDWR | O_CREAT, 0o644)
    guard fd >= 0 else { return true }
    return flock(fd, LOCK_EX | LOCK_NB) == 0
}

/// Colored layer over the blurred material; the color is dynamic so it follows light/dark.
final class TintView: NSView {
    var color: NSColor? { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = AppDelegate.cornerRadius
        layer?.backgroundColor = color?.withAlphaComponent(0.82).cgColor ?? NSColor.clear.cgColor
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextViewDelegate,
    NSMenuItemValidation, NSPopoverDelegate, CodeBlockHost, ImageBlockHost {
    static let cornerRadius: CGFloat = 14

    var panel: OverlayPanel!
    var backgroundView: NSVisualEffectView!
    var tintView: TintView!
    var gearButton: IconButton!
    lazy var settingsPopover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = SettingsViewController()
        popover.delegate = self
        return popover
    }()
    lazy var helpPopover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = HelpViewController()
        popover.delegate = self
        return popover
    }()
    /// The help card is up because "/h" was typed, and that text is still in the note.
    var instantHelp = false
    var dismissingInstantHelp = false
    var tabBar: TabBarView!
    var separator: SeparatorView!
    var scrollView: NSScrollView!
    var textView: NoteTextView!
    let markdownLayoutDelegate = MarkdownLayoutDelegate()
    var hotKeyRef: EventHotKeyRef?
    var statusItem: NSStatusItem!
    var localMonitor: Any?
    var signalSources: [DispatchSourceSignal] = []

    let store = DurableStore(url: tabsFileURL)
    // Save 1s after typing stops, but never let unsaved edits get older than 5s during
    // non-stop typing. Worst-case loss on power failure: ~5s, usually ~1s.
    static let idleSaveDelay: TimeInterval = 1
    static let maxSaveDelay: TimeInterval = 5
    var pendingSave: DispatchWorkItem?
    var firstUnsavedEdit: Date?

    var tabs: [NoteTab] = []
    var selectedIndex = 0
    /// The pinned todo tab is showing instead of a note.
    var showingTodos = false
    var todoView: TodoEditorView!
    var toast: ToastView!

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory) // no Dock icon, menu-bar only
        loadState()
        ImageStore.removeUnused(referencedBy: tabs.map(\.text))
        setupStatusItem()
        setupPanel()
        applySettings()
        NotificationCenter.default.addObserver(forName: Settings.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySettings() }
        }
        registerGlobalHotKey()
        installTerminationHooks()
        NotificationCenter.default.addObserver(forName: TodoService.didChange, object: nil, queue: .main) { [weak self] note in
            let justConnected = note.userInfo?["justConnected"] as? Bool == true
            MainActor.assumeIsolated { self?.todoServiceChanged(justConnected: justConnected) }
        }
        TodoService.shared.start()
    }

    /// Opening the app again (Finder, Spotlight) shows the panel: the way back when the menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showOverlay()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        flushNow()
    }

    // MARK: - State load/save

    func loadState() {
        if let data = store.loadData() {
            if let state = try? JSONDecoder().decode(TabsState.self, from: data), !state.tabs.isEmpty {
                tabs = state.tabs
                selectedIndex = min(max(state.selectedIndex, 0), tabs.count - 1)
                return
            }
            store.quarantineCorruptFile()
        }
        if let legacyText = try? String(contentsOf: legacyNoteFileURL, encoding: .utf8), !legacyText.isEmpty {
            tabs = [NoteTab(id: UUID().uuidString, text: legacyText)]
        } else {
            tabs = [NoteTab(id: UUID().uuidString, text: "")]
        }
    }

    func persistState() {
        pendingSave?.cancel()
        pendingSave = nil
        firstUnsavedEdit = nil
        let state = TabsState(tabs: tabs, selectedIndex: selectedIndex)
        if let data = try? JSONEncoder().encode(state) {
            store.save(data)
        }
    }

    /// Debounced with a max wait: see `idleSaveDelay` / `maxSaveDelay`.
    func scheduleSave() {
        let now = Date()
        let firstEdit = firstUnsavedEdit ?? now
        firstUnsavedEdit = firstEdit
        let remainingMaxWait = Self.maxSaveDelay - now.timeIntervalSince(firstEdit)
        let delay = max(0, min(Self.idleSaveDelay, remainingMaxWait))

        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.persistState() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Synchronously writes the latest text to disk.
    func flushNow() {
        commitCurrentText()
        persistState()
        store.flush()
    }

    func installTerminationHooks() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.willPowerOffNotification,
            NSWorkspace.willSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ] {
            workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.flushNow() }
            }
        }

        // kill / Ctrl-C / closing the launching terminal
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.flushNow()
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    func commitCurrentText() {
        guard tabs.indices.contains(selectedIndex), let storage = textView?.textStorage else { return }
        tabs[selectedIndex].text = NoteCodec.encode(storage)
    }

    // MARK: - Menu bar item

    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "Quotepad")
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: String(localized: "Show/Hide Notes (⌘')"), action: #selector(toggleOverlay), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: String(localized: "New Tab (⌘T)"), action: #selector(addTabAction), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: String(localized: "Settings… (⌘,)"), action: #selector(openSettings), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: String(localized: "Open at Login"), action: #selector(toggleLaunchAtLogin), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: String(localized: "Hide Menu Bar Icon"), action: #selector(hideMenuBarIcon), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: String(localized: "Quit"), action: #selector(quit), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(toggleLaunchAtLogin) else { return true }
        menuItem.state = LoginItem.isEnabled ? .on : .off
        return LoginItem.isAvailable
    }

    @objc func toggleLaunchAtLogin() {
        if let message = LoginItem.setEnabled(!LoginItem.isEnabled) {
            showAlert(String(localized: "Couldn't change the login item"), message)
        }
    }

    @objc func hideMenuBarIcon() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Hide the menu bar icon?")
        alert.informativeText = String(localized: "Press ⌘' to open your notes, then turn on “Show menu bar icon” in Settings (⌘,) to bring it back.")
        alert.addButton(withTitle: String(localized: "Hide"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            Settings.shared.showMenuBarIcon = false
        }
    }

    // MARK: - Settings

    func applySettings() {
        let settings = Settings.shared
        statusItem.isVisible = settings.showMenuBarIcon
        panel.appearance = settings.theme.appearance
        tintView.color = settings.tint.color
        // Fade only the background layers so text stays fully opaque.
        backgroundView.alphaValue = settings.opacity
        tintView.alphaValue = settings.opacity
        applyEditorFont()
        todoView.settingsChanged()
        textView.isContinuousSpellCheckingEnabled = settings.spellCheck
        textView.isAutomaticSpellingCorrectionEnabled = settings.spellCheck
    }

    var editorAttributes: [NSAttributedString.Key: Any] {
        let settings = Settings.shared
        return [
            .font: settings.editorFont.font(size: settings.fontSize),
            .foregroundColor: NSColor.labelColor,
        ]
    }

    func applyEditorFont() {
        let attributes = editorAttributes
        textView.font = attributes[.font] as? NSFont
        textView.typingAttributes = attributes
        restyleMarkdown()
    }

    /// Re-applies the Markdown look. Skipped mid-composition so the IME's marked text stays intact;
    /// committing the composition is an edit of its own and restyles.
    func restyleMarkdown() {
        guard let storage = textView.textStorage, !textView.hasMarkedText() else { return }
        Markdown.style(storage, base: editorAttributes, numbering: Settings.shared.listNumbering)
        // While the window is key, TextKit lays the edited line out right away (to place the caret),
        // before this restyle; re-applying the same attributes later doesn't invalidate that layout, so
        // a line whose indent or marker room just changed (Tab in a list) would stay drawn the old way.
        // Only the caret's line: relaying the whole note re-estimates tall lines (pictures) and makes
        // the view jump while typing.
        let text = storage.string as NSString
        let caret = min(textView.selectedRange().location, text.length)
        let line = text.lineRange(for: NSRange(location: caret, length: 0))
        if let layoutManager = textView.textLayoutManager, let contentManager = layoutManager.textContentManager,
           let start = contentManager.location(contentManager.documentRange.location, offsetBy: line.location),
           let end = contentManager.location(start, offsetBy: line.length),
           let range = NSTextRange(location: start, end: end) {
            layoutManager.invalidateLayout(for: range)
            // Real heights for the whole note, not TextKit's estimates for lines off screen: an estimate
            // that's off (tall pictures) gets corrected on the next edit, and the view jumps by the difference.
            layoutManager.ensureLayout(for: layoutManager.documentRange)
            layoutManager.textViewportLayoutController.layoutViewport()
        }
        updateTypingAttributes()
    }

    /// A plain-text view never takes typing attributes from the text, so new text (and IME
    /// composition) would keep whatever look was set last; match the caret's line instead.
    func updateTypingAttributes() {
        guard !textView.hasMarkedText() else { return }
        textView.typingAttributes = Markdown.typingAttributes(
            at: textView.selectedRange().location, in: textView.string as NSString, base: editorAttributes)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        updateTypingAttributes()
        // The caret parked right after a picture means the picture is selected: a ring instead of a
        // line-tall caret. Anywhere else, nothing is.
        let selection = textView.selectedRange()
        if selection.length == 0, selection.location > 0, let storage = textView.textStorage, selection.location <= storage.length,
           let picture = storage.attribute(.attachment, at: selection.location - 1, effectiveRange: nil) as? ImageAttachment {
            selectPicture(picture)
        } else {
            selectPicture(nil)
        }
    }

    // MARK: - Pictures

    /// The picture with a ring around it; Backspace deletes it.
    var selectedPicture: ImageAttachment?

    /// A click selects the picture Notion-style: a ring, and the caret parked right after it
    /// (instead of a text selection, which would paint the whole line blue).
    func imageBlockClicked(_ attachment: ImageAttachment) {
        guard let range = range(of: attachment) else { return }
        panel.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
    }

    func selectPicture(_ attachment: ImageAttachment?) {
        guard attachment !== selectedPicture else { return }
        let caret = caretColor // read before the first change below hides the caret, or `.clear` gets stored
        selectedPicture?.isSelected = false
        selectedPicture = attachment
        attachment?.isSelected = true
        textView.insertionPointColor = attachment == nil ? caret : .clear
    }

    /// The text view's own caret color, put back once no picture is selected.
    lazy var caretColor: NSColor = textView.insertionPointColor

    func containsOnlyPictures(_ range: NSRange, in storage: NSTextStorage) -> Bool {
        let text = storage.string as NSString
        var pictures = 0
        for index in range.location..<NSMaxRange(range) {
            if storage.attribute(.attachment, at: index, effectiveRange: nil) is ImageAttachment {
                pictures += 1
            } else if ![0x0A, 0x20, 0x09].contains(text.character(at: index)) { // a list picture's indentation is fine too
                return false
            }
        }
        return pictures > 0
    }

    /// Backspace around pictures, like Notion: right below one it first selects it; once selected
    /// it removes the picture and its line.
    func deleteBackwardAroundPicture() -> Bool {
        let selection = textView.selectedRange()
        guard selection.length == 0, selection.location > 0, let storage = textView.textStorage else { return false }
        let text = storage.string as NSString
        if storage.attribute(.attachment, at: selection.location - 1, effectiveRange: nil) is ImageAttachment {
            // The picture's indentation in a list goes with it.
            var range = NSRange(location: lineStartBeforeIndent(of: selection.location - 1, in: text), length: 0)
            range.length = selection.location - range.location
            if NSMaxRange(range) < text.length, text.character(at: NSMaxRange(range)) == 0x0A {
                range.length += 1
            } else if range.location > 0, text.character(at: range.location - 1) == 0x0A {
                range = NSRange(location: range.location - 1, length: range.length + 1)
            }
            textView.insertText("", replacementRange: range)
            return true
        }
        if text.character(at: selection.location - 1) == 0x0A, selection.location >= 2,
           storage.attribute(.attachment, at: selection.location - 2, effectiveRange: nil) is ImageAttachment {
            textView.setSelectedRange(NSRange(location: selection.location - 1, length: 0)) // selects the picture
            return true
        }
        return false
    }

    /// Where the line holding `location` starts, if only indentation comes before it on that line
    /// (a picture inside a list item); otherwise `location` itself.
    func lineStartBeforeIndent(of location: Int, in text: NSString) -> Int {
        var start = location
        while start > 0, [0x20, 0x09].contains(text.character(at: start - 1)) { start -= 1 }
        return start == 0 || text.character(at: start - 1) == 0x0A ? start : location
    }

    /// Keeps the caret out of hidden marks, so it never sits somewhere that looks the same but types differently.
    func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange oldRange: NSRange,
                  toCharacterRange newRange: NSRange) -> NSRange {
        // A selection of nothing but pictures (e.g. what a drop leaves selected) would paint their whole
        // lines blue: it becomes the last picture's ring instead.
        if textView === self.textView, newRange.length > 0, let storage = textView.textStorage,
           NSMaxRange(newRange) <= storage.length, containsOnlyPictures(newRange, in: storage) {
            var end = NSMaxRange(newRange)
            while end > newRange.location, (storage.string as NSString).character(at: end - 1) == 0x0A { end -= 1 }
            return NSRange(location: end, length: 0)
        }
        // The caret never sits before a picture (that spot looks like nothing): it selects the picture
        // instead, or, moving left from it, goes on to the line above.
        if textView === self.textView, newRange.length == 0, let storage = textView.textStorage,
           newRange.location < storage.length,
           storage.attribute(.attachment, at: newRange.location, effectiveRange: nil) is ImageAttachment {
            let leftFromPicture = oldRange.length == 0 && oldRange.location == newRange.location + 1
            let lineStart = lineStartBeforeIndent(of: newRange.location, in: storage.string as NSString)
            return NSRange(location: leftFromPicture && lineStart > 0 ? lineStart - 1 : newRange.location + 1, length: 0)
        }
        guard textView === self.textView, newRange.length == 0, let storage = textView.textStorage,
              let run = Markdown.hiddenRun(trapping: newRange.location, in: storage) else { return newRange }
        let start = run.range.location, end = NSMaxRange(run.range)
        switch run.kind {
        case .block, .pipe:
            // ← from the start of a heading's text goes on to the previous line.
            let leftFromText = oldRange.length == 0 && oldRange.location == end && newRange.location < end
            return NSRange(location: leftFromText && start > 0 ? start - 1 : end, length: 0)
        case .inline:
            return NSRange(location: newRange.location > oldRange.location ? end : start, length: 0)
        }
    }

    /// Backspace right after a hidden mark: a heading/quote mark goes as a whole (the line turns
    /// plain); for inline marks the visible character before them is deleted instead.
    func deleteBackwardOverHiddenMarkdown() -> Bool {
        let selection = textView.selectedRange()
        guard selection.length == 0, !textView.hasMarkedText(), let storage = textView.textStorage,
              var run = Markdown.hiddenRun(endingAt: selection.location, in: storage) else { return false }
        // Walk back over adjacent marks, e.g. the "**" of "# **bold**" sits right after the heading's "# ".
        while run.kind == .inline, let previous = Markdown.hiddenRun(endingAt: run.range.location, in: storage) {
            run = previous
        }
        switch run.kind {
        case .pipe:
            return true // at the start of a table cell: keep the table intact
        case .block:
            // At the start of a nested list item, Backspace moves it out a level first.
            if let edit = Markdown.indentEdit(in: storage.string as NSString, caret: selection.location, outdent: true),
               NSMaxRange(edit.range) == selection.location {
                applyListEdit(edit)
                return true
            }
            textView.insertText("", replacementRange: run.range)
            return true
        case .inline:
            textView.setSelectedRange(NSRange(location: run.range.location, length: 0))
            return false // the text view now deletes the character before the mark
        }
    }

    @objc func toggleSettings() {
        if settingsPopover.isShown {
            settingsPopover.performClose(nil)
        } else {
            settingsPopover.appearance = panel.appearance
            settingsPopover.show(relativeTo: gearButton.bounds, of: gearButton, preferredEdge: .minY)
        }
    }

    @objc func openSettings() {
        if !panel.isVisible { showOverlay() }
        if !settingsPopover.isShown { toggleSettings() }
    }

    func popoverDidClose(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isVisible else { return }
            let clickedAway = NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier
            if clickedAway && Settings.shared.hideOnFocusLoss {
                self.hideOverlay()
            } else {
                self.panel.makeKey()
                self.focusCurrentView()
            }
        }
    }

    // MARK: - Overlay panel

    func setupPanel() {
        let width: CGFloat = 520
        let height: CGFloat = 360

        panel = OverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        // Transparent window + masked material so nothing shows outside the rounded corners
        // and the shadow follows the rounded shape.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        panel.minSize = NSSize(width: 340, height: 220)

        // Layers: container → blurred material → color tint → content.
        // Content isn't a child of the background, so background opacity never fades the text.
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        panel.contentView = container

        backgroundView = NSVisualEffectView(frame: container.bounds)
        backgroundView.autoresizingMask = [.width, .height]
        backgroundView.material = .popover
        backgroundView.blendingMode = .behindWindow
        backgroundView.state = .active
        backgroundView.maskImage = Self.roundedMask(radius: Self.cornerRadius)
        container.addSubview(backgroundView)

        tintView = TintView(frame: container.bounds)
        tintView.autoresizingMask = [.width, .height]
        container.addSubview(tintView)

        tabBar = TabBarView(frame: .zero)
        tabBar.onSelect = { [weak self] in self?.selectTab($0) }
        tabBar.onClose = { [weak self] in self?.closeTab($0) }
        tabBar.onTogglePin = { [weak self] in self?.togglePin($0) }
        tabBar.onAdd = { [weak self] in self?.addTabAction() }
        tabBar.onMove = { [weak self] in self?.moveTab(from: $0, to: $1) }
        tabBar.onSelectPinned = { [weak self] in self?.selectTodos() }
        container.addSubview(tabBar)

        gearButton = IconButton(symbolName: "gearshape", pointSize: 12, weight: .medium, cornerRadius: 6, label: String(localized: "Settings"))
        gearButton.toolTip = String(localized: "Settings (⌘,)")
        gearButton.onClick = { [weak self] in self?.toggleSettings() }
        container.addSubview(gearButton)

        separator = SeparatorView(frame: .zero)
        container.addSubview(separator)

        scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        container.addSubview(scrollView)

        // TextKit 2 is required for view-based attachments (code boxes).
        // Never touch `textView.layoutManager`: that silently downgrades it to TextKit 1.
        textView = NoteTextView(usingTextLayoutManager: true)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = self
        textView.codeBlockHost = self
        textView.compositionHandler = { [weak self] in self?.updateInstantHelp() }
        textView.spaceHandler = { [weak self] in self?.runSlashCommand(atLineEnd: true) ?? false }
        textView.textColor = .labelColor
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        // Smart dashes would turn Markdown's "---" (a rule) and "--" into em/en dashes.
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.textContainerInset = NSSize(width: 5, height: 10)
        textView.textLayoutManager?.delegate = markdownLayoutDelegate
        scrollView.documentView = textView

        todoView = TodoEditorView(frame: .zero)
        todoView.isHidden = true
        todoView.baseAttributes = { [weak self] in self?.editorAttributes ?? [:] }
        todoView.onChange = { [weak self] in self?.refreshTabBar() }
        todoView.onToast = { [weak self] in self?.showToast($0, detail: $1, style: $2) }
        container.addSubview(todoView)

        toast = ToastView(frame: .zero)
        container.addSubview(toast)

        layoutContent()
        textView.frame = NSRect(origin: .zero, size: scrollView.contentSize)
        applyEditorFont()
        loadSelectedTabIntoEditor()
        refreshTabBar()
        installLocalShortcuts()
    }

    static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    func layoutContent() {
        guard let bounds = panel.contentView?.bounds else { return }
        let side: CGFloat = 10
        let top: CGFloat = 10
        let bottom: CGFloat = 8
        let barHeight: CGFloat = 30
        let gearSize: CGFloat = 24
        let barY = bounds.height - top - barHeight

        gearButton.frame = NSRect(x: bounds.width - side - gearSize, y: barY + (barHeight - gearSize) / 2, width: gearSize, height: gearSize)
        tabBar.frame = NSRect(x: side, y: barY, width: gearButton.frame.minX - 8 - side, height: barHeight)
        separator.frame = NSRect(x: 0, y: tabBar.frame.minY - 8, width: bounds.width, height: 1)
        let editorTop = separator.frame.minY - 2
        scrollView.frame = NSRect(x: side, y: bottom, width: bounds.width - side * 2, height: max(40, editorTop - bottom))
        todoView?.frame = scrollView.frame
        layoutToast()
    }

    func windowDidResize(_ notification: Notification) {
        layoutContent()
        rememberFrame()
    }

    func windowDidMove(_ notification: Notification) {
        rememberFrame()
    }

    func rememberFrame() {
        guard panel.isVisible else { return } // ignore our own repositioning before showing
        Settings.shared.lastFrame = panel.frame
    }

    /// Size always comes back; position only when "Last position" is chosen and still on a screen.
    func positionPanelForShow() {
        let settings = Settings.shared
        if let saved = settings.lastFrame {
            if settings.openPosition == .lastPosition,
               NSScreen.screens.contains(where: { $0.visibleFrame.intersects(saved) }) {
                panel.setFrame(saved, display: false)
                return
            }
            panel.setContentSize(saved.size)
        }
        centerPanelOnActiveScreen()
    }

    func activeScreen() -> NSScreen {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens[0]
    }

    func centerPanelOnActiveScreen() {
        let screenFrame = activeScreen().visibleFrame
        let panelFrame = panel.frame
        let x = screenFrame.midX - panelFrame.width / 2
        let y = screenFrame.maxY - panelFrame.height - 100
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    @objc func toggleOverlay() {
        if panel.isVisible {
            hideOverlay()
        } else {
            showOverlay()
        }
    }

    func showOverlay() {
        positionPanelForShow()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        if showingTodos { todoView.reload() } // the list may have changed on another device
        focusCurrentView()
    }

    /// The note editor, or the todo tab's input field.
    func focusCurrentView() {
        panel.makeFirstResponder(showingTodos ? todoView.textView : textView)
    }

    func hideOverlay() {
        guard panel.isVisible else { return }
        if settingsPopover.isShown { settingsPopover.close() }
        if helpPopover.isShown { helpPopover.close() }
        commitCurrentText()
        persistState()
        panel.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard Settings.shared.hideOnFocusLoss else { return }
        // Deferred: the settings popover taking key status must not count as "clicked away".
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isVisible, !self.settingsPopover.isShown, !self.helpPopover.isShown,
                  NSApp.keyWindow == nil else { return }
            self.hideOverlay()
        }
    }

    func textDidChange(_ notification: Notification) {
        restyleMarkdown()
        commitCurrentText()
        refreshTabBar()
        scheduleSave()
        updateInstantHelp()
    }

    // MARK: - Code boxes

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.deleteBackward(_:)) {
            return deleteBackwardAroundPicture() || deleteBackwardOverHiddenMarkdown()
        }
        if selector == #selector(NSResponder.insertTab(_:)) { return indentListItem(outdent: false) }
        if selector == #selector(NSResponder.insertBacktab(_:)) { return indentListItem(outdent: true) }
        if selector == #selector(NSResponder.insertLineBreak(_:)) {
            // Shift-Return works like Return: a note is plain lines, not paragraphs with soft breaks.
            if runSlashCommand(atLineEnd: false) || continueMarkdownList() { return true }
            textView.insertNewline(nil)
            return true
        }
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        return runSlashCommand(atLineEnd: false) || openLinkLine() || sendTodoLine() || continueMarkdownList()
    }

    // MARK: - Links

    /// Return on a `/g address` line opens the address in Safari. The line stays in the note.
    func openLinkLine() -> Bool {
        let selection = textView.selectedRange()
        guard selection.length == 0, !textView.hasMarkedText() else { return false }
        let text = textView.string as NSString
        var start = 0, contentsEnd = 0
        text.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: selection.location, length: 0))
        guard let url = LinkCommand.url(in: text.substring(with: NSRange(location: start, length: contentsEnd - start))) else { return false }
        textView.setSelectedRange(NSRange(location: contentsEnd, length: 0))
        textView.insertNewline(nil)
        LinkCommand.open(url)
        return true
    }

    // MARK: - Todos

    /// Return on a `/t …` line sends it to the connected server as a todo. The line stays in the note,
    /// struck through once the server has it; if sending fails it stays as typed, so Return retries.
    func sendTodoLine() -> Bool {
        let selection = textView.selectedRange()
        guard selection.length == 0, !textView.hasMarkedText() else { return false }
        let text = textView.string as NSString
        var start = 0, contentsEnd = 0
        text.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: selection.location, length: 0))
        let line = text.substring(with: NSRange(location: start, length: contentsEnd - start))
        guard let title = TodoCommand.title(in: line) else { return false }
        guard TodoService.shared.supportsTodos else {
            if TodoService.shared.serverURL == nil {
                showToast(String(localized: "No todo server is connected"), detail: String(localized: "⌘, → Connection"), style: .warning)
            } else {
                showToast(String(localized: "This server doesn't offer todo tools"), style: .warning)
            }
            return false // nothing to send to: Return just starts a new line
        }

        // Carry on typing on a new line while it's sent.
        textView.setSelectedRange(NSRange(location: contentsEnd, length: 0))
        textView.insertNewline(nil)
        let tabID = tabs[selectedIndex].id
        Task { [weak self] in
            do {
                try await TodoService.shared.addTodo(title)
                self?.markTodoLineSent(line, title: title, inTab: tabID)
                self?.showToast(String(localized: "Sent as a todo"), style: .success)
                if self?.showingTodos == true { self?.todoView.reload() }
            } catch {
                self?.showToast(TodoService.message(for: error), detail: String(localized: "Press Enter on that line to resend"), style: .warning)
            }
        }
        return true
    }

    /// Replaces the first line that is exactly `line` with its struck-through form.
    func markTodoLineSent(_ line: String, title: String, inTab tabID: String) {
        let sent = TodoCommand.sentLine(title)
        if !showingTodos, tabs.indices.contains(selectedIndex), tabs[selectedIndex].id == tabID {
            let text = textView.string as NSString
            guard let range = Self.wholeLineRange(of: line, in: text),
                  textView.shouldChangeText(in: range, replacementString: sent) else { return }
            textView.textStorage?.replaceCharacters(in: range, with: sent)
            textView.didChangeText()
        } else if let index = tabs.firstIndex(where: { $0.id == tabID }) {
            commitCurrentText()
            let text = tabs[index].text as NSString
            guard let range = Self.wholeLineRange(of: line, in: text) else { return }
            tabs[index].text = text.replacingCharacters(in: range, with: sent)
            persistState()
            refreshTabBar()
        }
    }

    static func wholeLineRange(of line: String, in text: NSString) -> NSRange? {
        var searchStart = 0
        while searchStart < text.length {
            let range = text.range(of: line, range: NSRange(location: searchStart, length: text.length - searchStart))
            guard range.location != NSNotFound else { return nil }
            let startsLine = range.location == 0 || text.character(at: range.location - 1) == 0x0A
            let endsLine = NSMaxRange(range) == text.length || text.character(at: NSMaxRange(range)) == 0x0A
            if startsLine && endsLine { return range }
            searchStart = NSMaxRange(range)
        }
        return nil
    }

    var todoTabTitle: String? {
        guard TodoService.shared.supportsTodos else { return nil }
        let count = todoView.openCount
        let name = TodoService.shared.serverName ?? String(localized: "Todos")
        return name + (count > 0 ? " [\(count)]" : "") + (todoView.hasPending ? " •" : "")
    }

    func selectTodos() {
        guard TodoService.shared.supportsTodos else { return }
        if !showingTodos {
            commitCurrentText()
            persistState()
            setShowingTodos(true)
        }
        todoView.reload()
        focusCurrentView()
    }

    func setShowingTodos(_ show: Bool) {
        guard show != showingTodos else { return }
        showingTodos = show
        todoView.isHidden = !show
        scrollView.isHidden = show
        refreshTabBar()
    }

    func todoServiceChanged(justConnected: Bool) {
        if !TodoService.shared.supportsTodos && showingTodos { setShowingTodos(false) }
        refreshTabBar()
        guard justConnected else { return }
        if !panel.isVisible { showOverlay() }
        if TodoService.shared.supportsTodos {
            selectTodos()
            showToast(String(localized: "Connected"), style: .success)
        } else {
            showToast(String(localized: "Connected, but the server has no todo tools"), style: .warning)
        }
    }

    func showToast(_ title: String, detail: String? = nil, style: ToastView.Style = .info) {
        toast.show(title, detail: detail, style: style)
        layoutToast()
    }

    func layoutToast() {
        guard let toast, let bounds = panel.contentView?.bounds else { return }
        toast.place(in: bounds, bottom: showingTodos ? 32 : 14)
    }

    /// Return on a list/quote line starts the next item; on an empty item it ends the list.
    func continueMarkdownList() -> Bool {
        let selection = textView.selectedRange()
        guard selection.length == 0, !textView.hasMarkedText(),
              let continuation = Markdown.continuation(in: textView.string as NSString, caret: selection.location) else { return false }
        switch continuation {
        case .next(let marker):
            textView.insertText("\n" + marker, replacementRange: selection)
        case .end(let marker):
            textView.insertText("", replacementRange: marker)
        case .outdent(let edit):
            applyListEdit(edit)
        }
        return true
    }

    /// Tab / Shift-Tab on a list line nests it or moves it out. Elsewhere Tab types a tab as usual;
    /// on a list line where the move isn't possible it does nothing rather than break the item.
    func indentListItem(outdent: Bool) -> Bool {
        let selection = textView.selectedRange()
        guard !textView.hasMarkedText() else { return false }
        let text = textView.string as NSString
        guard let edit = Markdown.indentEdit(in: text, caret: selection.location, outdent: outdent)
                ?? Markdown.contentIndentEdit(in: text, caret: selection.location, outdent: outdent) else {
            return Markdown.isListLine(at: selection.location, in: text)
        }
        applyListEdit(edit)
        return true
    }

    /// Replaces a list item's indentation and marker, keeping the caret where it was in the item's text.
    func applyListEdit(_ edit: Markdown.ListEdit) {
        let caret = textView.selectedRange().location
        let delta = (edit.replacement as NSString).length - edit.range.length
        textView.insertText(edit.replacement, replacementRange: edit.range)
        let newCaret = caret >= NSMaxRange(edit.range) ? caret + delta : edit.range.location + (edit.replacement as NSString).length
        textView.setSelectedRange(NSRange(location: newCaret, length: 0))
    }

    /// Space (only right after the trigger, like Notion) or Return on a "/code" or "/p" line makes the box.
    /// `/code`, `/p` and `/help`. With Space it only counts right after the command, like Notion.
    func runSlashCommand(atLineEnd: Bool) -> Bool {
        guard let (lineRange, line) = caretLine(),
              !atLineEnd || textView.selectedRange().location == NSMaxRange(lineRange) else { return false }
        // A user's own shortcut wins over a built-in help word.
        if let kind = NoteCodec.trigger(line) {
            insertCodeBlock(kind, replacing: lineRange)
            return true
        }
        guard NoteCodec.helpTriggers.contains(line) else { return false }
        instantHelp = false // the card stays up when its text goes
        clearLine(lineRange)
        showHelp()
        return true
    }

    func clearLine(_ range: NSRange) {
        guard textView.shouldChangeText(in: range, replacementString: "") else { return }
        textView.textStorage?.replaceCharacters(in: range, with: "")
        textView.didChangeText()
    }

    /// Typing "/h" on its own line shows the help at once. It stays while the line grows into "/help"
    /// and goes when it turns into something else.
    func updateInstantHelp() {
        guard !dismissingInstantHelp else { return }
        // Not `caretLine()`: with the Korean layout on, the "ㅗ" of "/ㅗ" is still being composed.
        let text = textView.string as NSString
        let lineRange = text.lineRange(for: NSRange(location: min(textView.selectedRange().location, text.length), length: 0))
        let line = text.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if instantHelp {
            guard !NoteCodec.instantHelpSteps.contains(line) else { return }
            instantHelp = false
            helpPopover.close()
        } else if NoteCodec.instantHelpTriggers.contains(line), NoteCodec.trigger(line) == nil {
            showHelp()
            instantHelp = true
        }
    }

    /// Esc on the instant help: closes the card and takes the typed "/h" away.
    func dismissInstantHelp() {
        dismissingInstantHelp = true // the edits below pass through half-typed states
        if textView.hasMarkedText() {
            textView.inputContext?.discardMarkedText()
            textView.unmarkText()
        }
        if let (lineRange, line) = caretLine(), NoteCodec.instantHelpSteps.contains(line) { clearLine(lineRange) }
        dismissingInstantHelp = false
        instantHelp = false
        helpPopover.close()
    }

    /// The help card, under the caret.
    func showHelp() {
        if settingsPopover.isShown { settingsPopover.close() }
        var anchor = NSRect(x: textView.textContainerInset.width, y: textView.textContainerInset.height, width: 1, height: 16)
        if let window = textView.window {
            let screenRect = textView.firstRect(forCharacterRange: textView.selectedRange(), actualRange: nil)
            if screenRect != .zero {
                anchor = textView.convert(window.convertFromScreen(screenRect), from: nil)
                anchor.size.width = max(anchor.width, 1)
            }
        }
        helpPopover.appearance = panel.appearance
        helpPopover.show(relativeTo: anchor, of: textView, preferredEdge: .maxY)
    }

    /// The caret's line, trimmed and lowercased, when nothing is selected or being composed.
    func caretLine() -> (NSRange, String)? {
        let selection = textView.selectedRange()
        guard selection.length == 0, !textView.hasMarkedText() else { return nil }
        let text = textView.string as NSString
        var start = 0, contentsEnd = 0
        text.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: selection.location, length: 0))
        let range = NSRange(location: start, length: contentsEnd - start)
        return (range, text.substring(with: range).trimmingCharacters(in: .whitespaces).lowercased())
    }

    func insertCodeBlock(_ kind: CodeBlockKind, replacing range: NSRange) {
        guard let storage = textView.textStorage else { return }
        let attachment = CodeBlockAttachment(content: "", kind: kind)
        attachment.host = self
        attachment.focusWhenLoaded = true

        let replacement = NSMutableAttributedString(attributedString: NoteCodec.attachmentString(attachment, attributes: editorAttributes))
        let lineEnd = range.location + range.length
        if lineEnd >= storage.length || (storage.string as NSString).character(at: lineEnd) != 0x0A {
            replacement.append(NSAttributedString(string: "\n", attributes: editorAttributes))
        }
        guard textView.shouldChangeText(in: range, replacementString: replacement.string) else { return }
        storage.replaceCharacters(in: range, with: replacement)
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: range.location + 1, length: 0))
    }

    func range(of attachment: NSTextAttachment) -> NSRange? {
        guard let storage = textView.textStorage else { return nil }
        var found: NSRange?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if (value as? NSTextAttachment) === attachment {
                found = range
                stop.pointee = true
            }
        }
        return found
    }

    func codeBlockDidChange(_ attachment: CodeBlockAttachment) {
        commitCurrentText()
        refreshTabBar()
        scheduleSave()
    }

    func codeBlockDidResize(_ attachment: CodeBlockAttachment) {
        relayOut(attachment)
    }

    func imageBlockDidResize(_ attachment: ImageAttachment) {
        relayOut(attachment)
    }

    func imageBlockDidChange(_ attachment: ImageAttachment) {
        commitCurrentText()
        scheduleSave()
    }

    /// An attachment's size changed: lay its line out again so the line's height follows.
    func relayOut(_ attachment: NSTextAttachment) {
        guard let range = range(of: attachment),
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let start = contentManager.location(contentManager.documentRange.location, offsetBy: range.location),
              let end = contentManager.location(start, offsetBy: range.length),
              let textRange = NSTextRange(location: start, end: end) else { return }
        layoutManager.invalidateLayout(for: textRange)
        layoutManager.textViewportLayoutController.layoutViewport()
    }

    func codeBlockRequestsExit(_ attachment: CodeBlockAttachment, after: Bool) {
        guard let range = range(of: attachment), let storage = textView.textStorage else { return }
        let text = storage.string as NSString
        var caret: Int
        if after {
            caret = range.location + range.length
            if caret < text.length, text.character(at: caret) == 0x0A {
                caret += 1 // start of the next line
            } else if textView.shouldChangeText(in: NSRange(location: caret, length: 0), replacementString: "\n") {
                storage.replaceCharacters(in: NSRange(location: caret, length: 0), with: NSAttributedString(string: "\n", attributes: editorAttributes))
                textView.didChangeText()
                caret += 1
            }
        } else {
            caret = max(0, range.location - 1) // end of the previous line
        }
        panel.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: caret, length: 0))
    }

    func codeBlockRequestsRemoval(_ attachment: CodeBlockAttachment) {
        guard let range = range(of: attachment),
              textView.shouldChangeText(in: range, replacementString: "") else { return }
        textView.textStorage?.replaceCharacters(in: range, with: "")
        textView.didChangeText()
        panel.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: range.location, length: 0))
    }

    // MARK: - Keyboard shortcuts (only while the overlay is key)

    func installLocalShortcuts() {
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            return self.handleShortcut(event) ? nil : event
        }
    }

    // Key-code based (not character based) so shortcuts work while a Hangul input source is active.
    func handleShortcut(_ event: NSEvent) -> Bool {
        let key = Int(event.keyCode)
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])

        let focusedText = panel.firstResponder as? NSTextView

        if key == kVK_Escape && flags.isEmpty {
            if instantHelp, helpPopover.isShown { dismissInstantHelp(); return true }
            if focusedText?.hasMarkedText() == true { return false } // let the IME cancel composition first
            if helpPopover.isShown { helpPopover.close(); return true } // Esc closes the help card first
            hideOverlay()
            return true
        }

        switch flags {
        case .command:
            if key == kVK_ANSI_T { addTabAction(); return true }
            if key == kVK_ANSI_W { closeCurrentTab(); return true }
            if key == kVK_ANSI_Comma { toggleSettings(); return true }
            // ⌘↩ in the todo tab sends its checks and new lines.
            if key == kVK_Return, showingTodos { todoView.send(); return true }
            // ⌘↩ in a command box runs it.
            if key == kVK_Return, let box = focusedText?.delegate as? CodeBlockView, box.runCommand() { return true }
            // A menu-bar-only app has no Edit menu, which is what normally delivers these.
            if let focusedText, handleEditCommand(key: key, in: focusedText) { return true }
        case [.command, .shift]:
            if key == kVK_ANSI_Z, let undoManager = focusedText?.undoManager, undoManager.canRedo {
                undoManager.redo()
                return true
            }
            if key == kVK_ANSI_RightBracket { selectRelativeTab(1); return true }
            if key == kVK_ANSI_LeftBracket { selectRelativeTab(-1); return true }
            if key == kVK_ANSI_P {
                if !showingTodos { togglePin(selectedIndex) } // the note behind the todo tab isn't the one on screen
                return true
            }
            if key == kVK_ANSI_C, let note = focusedText as? NoteTextView { note.copyWithPictures(); return true }
        case [.command, .option]:
            if key == kVK_RightArrow { selectRelativeTab(1); return true }
            if key == kVK_LeftArrow { selectRelativeTab(-1); return true }
        // ⌥← ⌥→ switch tabs instead of jumping a word; ⌥⇧← ⌥⇧→ still select by word.
        case .option where focusedText?.hasMarkedText() != true:
            if key == kVK_RightArrow { selectRelativeTab(1); return true }
            if key == kVK_LeftArrow { selectRelativeTab(-1); return true }
        case .control:
            if key == kVK_Tab { selectRelativeTab(1); return true }
        case [.control, .shift]:
            if key == kVK_Tab { selectRelativeTab(-1); return true }
        default:
            break
        }
        return false
    }

    func handleEditCommand(key: Int, in text: NSTextView) -> Bool {
        switch key {
        case kVK_ANSI_C: text.copy(nil)
        case kVK_ANSI_X: text.cut(nil)
        case kVK_ANSI_V: text.paste(nil)
        case kVK_ANSI_A: text.selectAll(nil)
        case kVK_ANSI_Z:
            guard let undoManager = text.undoManager, undoManager.canUndo else { return true }
            undoManager.undo()
        default: return false
        }
        return true
    }

    // MARK: - Tabs

    /// First meaningful line; code-box fences are skipped so a box's content can be the title.
    func tabTitle(for tab: NoteTab) -> String {
        for line in tab.text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed != NoteCodec.fence && trimmed != NoteCodec.commandFence && NoteCodec.codeFenceLanguage(trimmed) == nil else { continue }
            let title = Markdown.plainTitle(trimmed)
            if !title.isEmpty {
                return String(title.prefix(80))
            }
        }
        return String(localized: "New Note")
    }

    func refreshTabBar(move: (from: Int, to: Int)? = nil) {
        tabBar.setPinned(title: todoTabTitle, selected: showingTodos)
        tabBar.update(titles: tabs.map(tabTitle(for:)), pinned: tabs.map(\.isPinned),
                      selectedIndex: showingTodos ? -1 : selectedIndex, move: move)
    }

    func loadSelectedTabIntoEditor() {
        if textView.hasMarkedText() {
            textView.unmarkText()
            textView.inputContext?.discardMarkedText()
        }
        textView.textStorage?.setAttributedString(NoteCodec.decode(tabs[selectedIndex].text, attributes: editorAttributes, host: self))
        restyleMarkdown()
        textView.undoManager?.removeAllActions() // undo must not cross tabs
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
    }

    func selectTab(_ index: Int) {
        guard tabs.indices.contains(index) else { return }
        setShowingTodos(false)
        if index != selectedIndex {
            commitCurrentText()
            selectedIndex = index
            loadSelectedTabIntoEditor()
            persistState()
            refreshTabBar()
        }
        panel.makeFirstResponder(textView)
    }

    /// Pinning moves a tab behind the last pinned one; unpinning makes it the first unpinned tab.
    func togglePin(_ index: Int) {
        guard tabs.indices.contains(index) else { return }
        commitCurrentText()
        let currentID = tabs[selectedIndex].id
        var tab = tabs.remove(at: index)
        tab.pinned = tab.isPinned ? nil : true
        let target = tabs.filter(\.isPinned).count
        tabs.insert(tab, at: target)
        selectedIndex = tabs.firstIndex { $0.id == currentID } ?? 0
        persistState()
        refreshTabBar(move: (from: index, to: target))
    }

    /// A tab dragged to a new position; the same tab stays selected.
    func moveTab(from: Int, to: Int) {
        guard from != to, tabs.indices.contains(from), tabs.indices.contains(to),
              tabs[from].isPinned == tabs[to].isPinned else { return }
        commitCurrentText()
        let currentID = tabs[selectedIndex].id
        tabs.insert(tabs.remove(at: from), at: to)
        selectedIndex = tabs.firstIndex { $0.id == currentID } ?? 0
        persistState()
        refreshTabBar()
    }

    /// Steps through the tabs in bar order, wrapping around; the pinned todo tab, when shown, comes first.
    func selectRelativeTab(_ delta: Int) {
        let pinned = TodoService.shared.supportsTodos ? 1 : 0
        let count = tabs.count + pinned
        guard count > 1 else { return }
        let current = showingTodos ? 0 : selectedIndex + pinned
        let next = ((current + delta) % count + count) % count
        if next < pinned {
            selectTodos()
        } else {
            selectTab(next - pinned)
        }
    }

    @objc func addTabAction() {
        if !panel.isVisible { showOverlay() }
        setShowingTodos(false)
        commitCurrentText()
        tabs.append(NoteTab(id: UUID().uuidString, text: ""))
        selectedIndex = tabs.count - 1
        loadSelectedTabIntoEditor()
        persistState()
        refreshTabBar()
        panel.makeFirstResponder(textView)
    }

    func closeTab(_ index: Int) {
        guard tabs.count > 1, tabs.indices.contains(index), !tabs[index].isPinned else { return }
        commitCurrentText()
        let currentID = tabs[selectedIndex].id
        tabs.remove(at: index)
        if let kept = tabs.firstIndex(where: { $0.id == currentID }) {
            selectedIndex = kept // closed a background tab: editor stays untouched
        } else {
            selectedIndex = min(index, tabs.count - 1) // like browsers: the tab to the right takes over
            loadSelectedTabIntoEditor()
        }
        persistState()
        refreshTabBar()
    }

    @objc func closeCurrentTab() {
        if showingTodos {
            selectTab(selectedIndex) // the todo tab can't close: ⌘W goes back to the note
        } else if tabs.count == 1 || tabs[selectedIndex].isPinned {
            hideOverlay()
        } else {
            closeTab(selectedIndex)
        }
    }

    // MARK: - Global hotkey (Cmd+')

    func registerGlobalHotKey() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: OSType(kEventHotKeyPressed))

        InstallEventHandler(GetApplicationEventTarget(), { (_, _, userData) -> OSStatus in
            guard let userData = userData else { return noErr }
            let appDelegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
            appDelegate.toggleOverlay()
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), nil)

        let hotKeyID = EventHotKeyID(signature: OSType(0x51504144), id: 1) // 'QPAD'
        RegisterEventHotKey(UInt32(kVK_ANSI_Quote), UInt32(cmdKey), hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    @objc func quit() {
        NSApp.terminate(nil) // applicationWillTerminate flushes
    }
}
