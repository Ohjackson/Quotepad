import Cocoa

/// The `/help` card: slash commands, Markdown and shortcuts, in two aligned columns.
final class HelpViewController: NSViewController {
    private static let sections: [(String, [(String, String)])] = [
        (String(localized: "Commands (type, then Space or Enter)"), [
            ("/code", String(localized: "Code block · language detected automatically")),
            ("/p", String(localized: "One-line copy box")),
            ("/c", String(localized: "Run box · ▶ or ⌘↩ runs it in Terminal")),
            (String(localized: "/g address"), String(localized: "Enter opens it in Safari")),
            (String(localized: "/t task"), String(localized: "Enter sends it as a todo to the connected server (⌘, → Connection)")),
            (String(localized: "⌘↩ (todo tab)"), String(localized: "Sends checked todos and new lines at once")),
            ("/h  /help", String(localized: "This help · /h shows it as you type")),
            (String(localized: "⌘, → Shortcuts"), String(localized: "Add your own shortcuts")),
        ]),
        ("Markdown", [
            (String(localized: "# Heading"), String(localized: "Heading (down to ###)")),
            (String(localized: "**bold**  *italic*"), String(localized: "Bold · italic")),
            (String(localized: "~~strike~~  `code`"), String(localized: "Strikethrough · inline code")),
            (String(localized: "- item  1. item"), String(localized: "List · numbered list")),
            ("Tab  ⇧Tab", String(localized: "Indent · outdent a list item (pictures and text go inside it)")),
            (String(localized: "- [ ] task"), String(localized: "Checklist")),
            (String(localized: "> quote"), String(localized: "Quote")),
            ("---", String(localized: "Divider")),
            ("| a | b |", String(localized: "Table")),
            (String(localized: "⌘V · drag and drop"), String(localized: "Add a picture")),
            (String(localized: "Click a picture → drag a side"), String(localized: "Resize a picture (keeps its ratio)")),
        ]),
        (String(localized: "Keyboard shortcuts"), [
            ("⌘'", String(localized: "Show / hide")),
            ("⌘T  ⌘W", String(localized: "New tab · close tab")),
            ("⌘⇧P", String(localized: "Pin · unpin tab (or right-click it)")),
            ("⌃Tab  ⌘⇧]", String(localized: "Next tab")),
            ("⌥←  ⌥→", String(localized: "Previous · next tab")),
            ("⌘C  ⌘⇧C", String(localized: "Copy (a picture as its path) · copy with pictures (Notion)")),
            (String(localized: "Trackpad pinch"), String(localized: "Text size (spread to enlarge)")),
            ("⌘,", String(localized: "Settings")),
            ("Esc", String(localized: "Hide")),
        ]),
    ]

    override func loadView() {
        let content = Self.content()
        let inset = NSSize(width: 16, height: 12)
        let size = content.boundingRect(with: NSSize(width: 1000, height: 1000), options: [.usesLineFragmentOrigin]).size
        let label = NSTextField(labelWithAttributedString: content)
        label.frame = NSRect(x: inset.width, y: inset.height, width: ceil(size.width) + 4, height: ceil(size.height))
        view = NSView(frame: NSRect(x: 0, y: 0, width: label.frame.maxX + inset.width, height: label.frame.maxY + inset.height))
        view.addSubview(label)
        preferredContentSize = view.frame.size
    }

    private static func content() -> NSAttributedString {
        let keyFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .left, location: 150)]
        style.lineSpacing = 2
        let headerStyle = NSMutableParagraphStyle()
        headerStyle.paragraphSpacingBefore = 8
        headerStyle.paragraphSpacing = 3

        let result = NSMutableAttributedString()
        for (index, (title, rows)) in sections.enumerated() {
            if index > 0 { result.append(NSAttributedString(string: "\n")) }
            result.append(NSAttributedString(string: title + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: index == 0 ? NSParagraphStyle.default : headerStyle,
            ]))
            for (rowIndex, (key, meaning)) in rows.enumerated() {
                result.append(NSAttributedString(string: key, attributes: [
                    .font: keyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
                ]))
                let end = rowIndex == rows.count - 1 ? "" : "\n"
                result.append(NSAttributedString(string: "\t" + meaning + end, attributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
                ]))
            }
        }
        return result
    }
}
