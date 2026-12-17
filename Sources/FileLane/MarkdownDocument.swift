import AppKit

/// Parse simple blocks and Foundation inline markup off the main thread.
/// Images and links are represented as text, with no fetches or active URLs.
struct MarkdownDocument: Sendable {
    enum Style: Equatable { case body, header(Int), quote, bullet, code, rule }
    struct Block: Sendable {
        let style: Style
        let text: AttributedString
    }
    let blocks: [Block]

    init?(_ source: String) {
        guard source.utf8.count <= 256 * 1024 else { return nil }
        var result = [Block]()
        var fence: String?
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        for line in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            guard !Task.isCancelled, result.count < 3_000 else { return nil }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let marker = fence {
                if trimmed.hasPrefix(marker) { fence = nil }
                else { result.append(Block(style: .code, text: AttributedString(String(line)))) }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(3))
                continue
            }
            let style: Style
            let value: String
            let header = trimmed.prefix(while: { $0 == "#" }).count
            if (1...6).contains(header), trimmed.dropFirst(header).first == " " {
                style = .header(header)
                value = String(trimmed.dropFirst(header + 1))
            } else if ["---", "___", "***"].contains(trimmed) {
                style = .rule
                value = "━━━━━━━━━━━━━━━━"
            } else if trimmed.hasPrefix("> ") {
                style = .quote
                value = "▎ " + trimmed.dropFirst(2)
            } else if ["- ", "* ", "+ "].contains(String(trimmed.prefix(2))) {
                style = .bullet
                value = "•  " + trimmed.dropFirst(2)
            } else {
                style = .body
                value = String(line)
            }
            let markup = value.contains(where: { "*_~[`\\".contains($0) })
            let parsed = markup ? try? AttributedString(markdown: value, options: options) : nil
            result.append(Block(style: style, text: parsed ?? AttributedString(value)))
        }
        blocks = result
    }

    @MainActor func styled() -> NSAttributedString {
        let output = NSMutableAttributedString()
        for (offset, block) in blocks.enumerated() {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            paragraph.paragraphSpacing = 4
            var size = CGFloat(16)
            var bold = false
            var tint = NSColor.labelColor
            switch block.style {
            case let .header(level):
                size = CGFloat([28, 23, 20, 18, 17, 16][level - 1])
                bold = true
                paragraph.paragraphSpacingBefore = offset == 0 ? 0 : 8
                paragraph.paragraphSpacing = 7
            case .quote:
                paragraph.firstLineHeadIndent = 10
                paragraph.headIndent = 23
                tint = .secondaryLabelColor
            case .bullet:
                paragraph.firstLineHeadIndent = 12
                paragraph.headIndent = 31
            case .code:
                paragraph.paragraphSpacing = 0
                paragraph.firstLineHeadIndent = 16
                paragraph.headIndent = 16
            case .rule: tint = .separatorColor
            case .body: break
            }
            for run in block.text.runs {
                let intent = run.inlinePresentationIntent ?? []
                let code = block.style == .code || intent.contains(.code)
                let weight: NSFont.Weight = (bold || intent.contains(.stronglyEmphasized)) ? .bold : .regular
                var font = code ? NSFont.monospacedSystemFont(ofSize: 14, weight: weight)
                                : NSFont.systemFont(ofSize: size, weight: weight)
                if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: font, .paragraphStyle: paragraph, .foregroundColor: run.link == nil ? tint : NSColor.linkColor
                ]
                if code { attrs[.backgroundColor] = NSColor.quaternaryLabelColor.withAlphaComponent(0.09) }
                if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                output.append(NSAttributedString(string: String(block.text[run.range].characters), attributes: attrs))
            }
            if offset < blocks.count - 1 {
                output.append(NSAttributedString(string: "\n", attributes: [
                    .paragraphStyle: paragraph, .font: NSFont.systemFont(ofSize: block.text.characters.isEmpty ? 6 : size)
                ]))
            }
        }
        return output
    }
}
