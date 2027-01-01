import Cocoa
import ServiceManagement

enum ThemeMode: Int, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: return String(localized: "System")
        case .light: return String(localized: "Light")
        case .dark: return String(localized: "Dark")
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

enum EditorFont: Int, CaseIterable {
    case system, monospaced, serif

    var title: String {
        switch self {
        case .system: return String(localized: "System")
        case .monospaced: return String(localized: "Monospaced")
        case .serif: return String(localized: "Serif")
        }
    }

    func font(size: CGFloat) -> NSFont {
        switch self {
        case .system:
            return .systemFont(ofSize: size)
        case .monospaced:
            return .monospacedSystemFont(ofSize: size, weight: .regular)
        case .serif:
            let descriptor = NSFont.systemFont(ofSize: size).fontDescriptor.withDesign(.serif)
            return descriptor.flatMap { NSFont(descriptor: $0, size: size) } ?? .systemFont(ofSize: size)
        }
    }
}

/// How numbers in nested ordered lists are shown. The note always stores plain Markdown ("1.").
enum ListNumbering: Int, CaseIterable {
    case outline, letters, plain

    var title: String {
        switch self {
        case .outline: return "3.1 · 3.2"
        case .letters: return "a · b · c"
        case .plain: return "1 · 2 · 3"
        }
    }
}

enum OpenPosition: Int, CaseIterable {
    case topCenter, lastPosition

    var title: String {
        switch self {
        case .topCenter: return String(localized: "Top center of the screen")
        case .lastPosition: return String(localized: "Last position")
        }
    }
}

struct BackgroundTint {
    let id: String
    let name: String
    let color: NSColor? // nil = plain translucent material

    static let all: [BackgroundTint] = [
        BackgroundTint(id: "none", name: String(localized: "Default"), color: nil),
        BackgroundTint(id: "yellow", name: String(localized: "Yellow"), color: .dynamic(light: 0xFFF1A8, dark: 0x4D4318)),
        BackgroundTint(id: "green", name: String(localized: "Green"), color: .dynamic(light: 0xD3F2DB, dark: 0x1E3D29)),
        BackgroundTint(id: "blue", name: String(localized: "Blue"), color: .dynamic(light: 0xD4E6FF, dark: 0x1B2D47)),
        BackgroundTint(id: "purple", name: String(localized: "Purple"), color: .dynamic(light: 0xE6DBFF, dark: 0x302447)),
        BackgroundTint(id: "pink", name: String(localized: "Pink"), color: .dynamic(light: 0xFFDCE7, dark: 0x472131)),
        BackgroundTint(id: "graphite", name: String(localized: "Graphite"), color: .dynamic(light: 0xE9E9EB, dark: 0x242426)),
    ]

    static func find(_ id: String) -> BackgroundTint {
        all.first { $0.id == id } ?? all[0]
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        }
    }
}

/// User preferences in UserDefaults. Every setter posts `didChange` so the UI re-applies live.
final class Settings {
    static let shared = Settings()
    static let didChange = Notification.Name("Quotepad.settingsDidChange")

    private let defaults = UserDefaults.standard

    private enum Key {
        static let theme = "theme"
        static let tint = "backgroundTint"
        static let opacity = "backgroundOpacity"
        static let fontSize = "fontSize"
        static let editorFont = "editorFont"
        static let listNumbering = "listNumbering"
        static let codeShortcuts = "codeShortcuts"
        static let snippetShortcuts = "snippetShortcuts"
        static let commandShortcuts = "commandShortcuts"
        static let spellCheck = "spellCheck"
        static let hideOnFocusLoss = "hideOnFocusLoss"
        static let openPosition = "openPosition"
        static let showMenuBarIcon = "showMenuBarIcon"
        static let lastFrame = "lastFrame"
        // The connected MCP server. Not reset with the look-and-feel settings: disconnect it instead.
        static let mcpServerURL = "mcpServerURL"
        static let mcpServerTitle = "mcpServerTitle"
        static let mcpServerName = "mcpServerName"
        static let mcpSupportsTodos = "mcpSupportsTodos"
        static let mcpTodoOptions = "mcpTodoOptions"
        static let todoListFocus = "todoListFocus"
        static let mcpTodoSections = "mcpTodoSections"
        static let todoSectionID = "todoSectionID"
        static let resettable = [theme, tint, opacity, fontSize, editorFont, listNumbering, codeShortcuts, snippetShortcuts, commandShortcuts, spellCheck, hideOnFocusLoss, openPosition, showMenuBarIcon]
    }

    static let fontSizeRange: ClosedRange<Double> = 11...24
    static let opacityRange: ClosedRange<Double> = 0.4...1.0

    private init() {
        defaults.register(defaults: [
            Key.theme: ThemeMode.system.rawValue,
            Key.tint: "none",
            Key.opacity: 1.0,
            Key.fontSize: 14.0,
            Key.editorFont: EditorFont.system.rawValue,
            Key.listNumbering: ListNumbering.outline.rawValue,
            Key.codeShortcuts: "/ㅋㄷ",
            Key.snippetShortcuts: "",
            Key.commandShortcuts: "",
            Key.spellCheck: false,
            Key.hideOnFocusLoss: true,
            Key.openPosition: OpenPosition.topCenter.rawValue,
            Key.showMenuBarIcon: true,
        ])
    }

    var theme: ThemeMode {
        get { ThemeMode(rawValue: defaults.integer(forKey: Key.theme)) ?? .system }
        set { defaults.set(newValue.rawValue, forKey: Key.theme); changed() }
    }

    var tint: BackgroundTint {
        get { BackgroundTint.find(defaults.string(forKey: Key.tint) ?? "none") }
        set { defaults.set(newValue.id, forKey: Key.tint); changed() }
    }

    var opacity: Double {
        get { defaults.double(forKey: Key.opacity).clamped(to: Self.opacityRange) }
        set { defaults.set(newValue.clamped(to: Self.opacityRange), forKey: Key.opacity); changed() }
    }

    var fontSize: Double {
        get { defaults.double(forKey: Key.fontSize).clamped(to: Self.fontSizeRange) }
        set { defaults.set(newValue.clamped(to: Self.fontSizeRange), forKey: Key.fontSize); changed() }
    }

    var editorFont: EditorFont {
        get { EditorFont(rawValue: defaults.integer(forKey: Key.editorFont)) ?? .system }
        set { defaults.set(newValue.rawValue, forKey: Key.editorFont); changed() }
    }

    var listNumbering: ListNumbering {
        get { ListNumbering(rawValue: defaults.integer(forKey: Key.listNumbering)) ?? .outline }
        set { defaults.set(newValue.rawValue, forKey: Key.listNumbering); changed() }
    }

    /// Extra words that make a code block / a one-line box, as typed in Settings ("/c, /코").
    var codeShortcuts: String {
        get { defaults.string(forKey: Key.codeShortcuts) ?? "" }
        set { defaults.set(newValue, forKey: Key.codeShortcuts); changed() }
    }

    var snippetShortcuts: String {
        get { defaults.string(forKey: Key.snippetShortcuts) ?? "" }
        set { defaults.set(newValue, forKey: Key.snippetShortcuts); changed() }
    }

    var commandShortcuts: String {
        get { defaults.string(forKey: Key.commandShortcuts) ?? "" }
        set { defaults.set(newValue, forKey: Key.commandShortcuts); changed() }
    }

    /// "/c, 코 /x" → ["/c", "/코", "/x"]: split on commas and spaces, "/" added where missing, lowercased.
    static func shortcutSet(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map { word in
            let word = word.lowercased()
            return word.hasPrefix("/") ? word : "/" + word
        }.filter { $0.count > 1 })
    }

    var spellCheck: Bool {
        get { defaults.bool(forKey: Key.spellCheck) }
        set { defaults.set(newValue, forKey: Key.spellCheck); changed() }
    }

    var hideOnFocusLoss: Bool {
        get { defaults.bool(forKey: Key.hideOnFocusLoss) }
        set { defaults.set(newValue, forKey: Key.hideOnFocusLoss); changed() }
    }

    var openPosition: OpenPosition {
        get { OpenPosition(rawValue: defaults.integer(forKey: Key.openPosition)) ?? .topCenter }
        set { defaults.set(newValue.rawValue, forKey: Key.openPosition); changed() }
    }

    /// When off, the panel is still reachable with ⌘' and by opening the app again.
    var showMenuBarIcon: Bool {
        get { defaults.bool(forKey: Key.showMenuBarIcon) }
        set { defaults.set(newValue, forKey: Key.showMenuBarIcon); changed() }
    }

    /// Panel frame from the last move/resize. Size is always restored; origin only for `.lastPosition`.
    var lastFrame: NSRect? {
        get { defaults.string(forKey: Key.lastFrame).map(NSRectFromString) }
        set { defaults.set(newValue.map(NSStringFromRect), forKey: Key.lastFrame) }
    }

    /// Its sign-in tokens live in the Keychain under this URL.
    var mcpServerURL: String? {
        get { defaults.string(forKey: Key.mcpServerURL) }
        set { defaults.set(newValue, forKey: Key.mcpServerURL) }
    }

    var mcpServerTitle: String? {
        get { defaults.string(forKey: Key.mcpServerTitle) }
        set { defaults.set(newValue, forKey: Key.mcpServerTitle) }
    }

    var mcpServerName: String? {
        get { defaults.string(forKey: Key.mcpServerName) }
        set { defaults.set(newValue, forKey: Key.mcpServerName) }
    }

    /// The server offers the todo convention's tools (remembered so the tab shows while offline).
    var mcpSupportsTodos: Bool {
        get { defaults.bool(forKey: Key.mcpSupportsTodos) }
        set { defaults.set(newValue, forKey: Key.mcpSupportsTodos) }
    }

    /// The todo convention's optional arguments the server takes (`TodoService.Option` raw values).
    var mcpTodoOptions: [String] {
        get { defaults.stringArray(forKey: Key.mcpTodoOptions) ?? [] }
        set { defaults.set(newValue, forKey: Key.mcpTodoOptions) }
    }

    /// The todo tab lists today's focus (when the server can) instead of the whole main list.
    var todoListFocus: Bool {
        get { defaults.object(forKey: Key.todoListFocus) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.todoListFocus); changed() }
    }

    /// The sections of the server's list, as last listed; nil when it sends none.
    var mcpTodoSections: [TodoSection]? {
        get { defaults.data(forKey: Key.mcpTodoSections).flatMap { try? JSONDecoder().decode([TodoSection].self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.mcpTodoSections) }
    }

    /// The one section the todo tab lists; nil for all of them.
    var todoSectionID: String? {
        get { defaults.string(forKey: Key.todoSectionID) }
        set { defaults.set(newValue, forKey: Key.todoSectionID); changed() }
    }

    func resetToDefaults() {
        Key.resettable.forEach(defaults.removeObject(forKey:))
        changed()
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

enum LoginItem {
    /// Login items need a real .app bundle; a bare `swift build` binary has no bundle id.
    static var isAvailable: Bool { Bundle.main.bundleIdentifier != nil }
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// Returns an error message to show the user, or nil on success.
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> String? {
        let service = SMAppService.mainApp
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            if service.status != .requiresApproval { return error.localizedDescription }
        }
        if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
        return nil
    }
}

func showAlert(_ title: String, _ message: String) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    NSApp.activate(ignoringOtherApps: true)
    alert.runModal()
}
