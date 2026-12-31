import AppKit

/// The Markdown of a release as readable styled text for the update question: headings in bold, list bullets, bold,
/// code and links. The text comes from outside, so only https links can be clicked.
enum ReleaseNotes {
    static func styled(_ notes: String) -> NSAttributedString {
        let size = NSFont.smallSystemFontSize
        let out = NSMutableAttributedString()
        func append(_ text: String, font: NSFont, link: URL? = nil) {
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
            if let link { attributes[.link] = link }
            out.append(NSAttributedString(string: text, attributes: attributes))
        }
        let trimmed = notes.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = (trimmed.isEmpty ? "No release notes." : trimmed).components(separatedBy: "\n")
        for (index, raw) in lines.enumerated() {
            var line = Substring(raw), bullet = "", heading = false
            let indent = line.prefix { $0 == " " || $0 == "\t" }
            let body = line.dropFirst(indent.count)
            let marks = body.prefix { $0 == "#" }.count
            if (1...6).contains(marks), body.dropFirst(marks).first == " " {
                heading = true
                line = body.dropFirst(marks + 1)
            } else if body.hasPrefix("- ") || body.hasPrefix("* ") {
                bullet = indent + "• "
                line = body.dropFirst(2)
            }
            if !bullet.isEmpty { append(bullet, font: .systemFont(ofSize: size)) }
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            let parsed = (try? AttributedString(markdown: String(line), options: options)) ?? AttributedString(String(line))
            for run in parsed.runs {
                let intent = run.inlinePresentationIntent ?? []
                let weight: NSFont.Weight = heading || intent.contains(.stronglyEmphasized) ? .bold : .regular
                let font: NSFont = intent.contains(.code) ? .monospacedSystemFont(ofSize: size, weight: weight)
                                                          : .systemFont(ofSize: size, weight: weight)
                append(String(parsed[run.range].characters), font: font,
                       link: run.link.flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil })
            }
            if index < lines.count - 1 { append("\n", font: .systemFont(ofSize: size)) }
        }
        return out
    }
}
