import AppKit

/// About FrameCast: the standard panel, with the credits for every bundled library.
///
/// The credits come from Resources/Credits.html (written by tools/make-credits.py). The standard
/// panel would find that file by itself, but HTML imports with fixed black text, which is unreadable
/// in dark mode, so the text is recoloured to the system's label colour before it is shown.
enum AboutPanel {
    static func show() {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
        if let credits { options[.credits] = credits }
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: options)
    }

    /// Loaded the first time the panel opens.
    private static let credits: NSAttributedString? = {
        guard let url = Bundle.main.url(forResource: "Credits", withExtension: "html"),
              let data = try? Data(contentsOf: url),
              let text = try? NSMutableAttributedString(
                  data: data,
                  options: [.documentType: NSAttributedString.DocumentType.html,
                            .characterEncoding: String.Encoding.utf8.rawValue],
                  documentAttributes: nil)
        else { return nil }
        text.addAttribute(.foregroundColor, value: NSColor.labelColor,
                          range: NSRange(location: 0, length: text.length))
        return text
    }()
}
