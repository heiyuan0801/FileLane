import AppKit
import FileLaneCore

final class TextPreviewWindow: NSWindow {
    private let scroll = NSTextView.scrollableTextView()
    private let status = NSTextField(labelWithString: tr("正在读取…"))
    private let toggle = NSSegmentedControl(labels: [tr("阅读"), tr("原文")], trackingMode: .selectOne, target: nil, action: nil)
    private let text: NSTextView
    private let isMarkdown: Bool
    private var loadFailed = false
    private var document: TextDocument?
    private var markdown: MarkdownDocument?
    private var loader: Task<Void, Never>?
    var onDismiss: (() -> Void)?

    init(url: URL, document source: TextDocument? = nil) {
        isMarkdown = TextDocument.isMarkdown(url)
        text = scroll.documentView as! NSTextView
        super.init(contentRect: NSRect(x: 0, y: 0, width: 800, height: 590),
                   styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        title = url.lastPathComponent
        contentMinSize = NSSize(width: 460, height: 285)
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = true
        text.usesFindBar = true
        text.textContainerInset = NSSize(width: 30, height: 24)
        text.setAccessibilityLabel(tr("文档内容"))
        toggle.target = self
        toggle.action = #selector(render)
        toggle.selectedSegment = 0
        toggle.isHidden = true
        toggle.setAccessibilityLabel(tr("Markdown 显示方式"))
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingMiddle
        let footer = NSStackView(views: [status, NSView(), toggle])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        let container = NSView()
        contentView = container
        for view in [scroll, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.heightAnchor.constraint(equalToConstant: 40),
            footer.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        center()
        makeFirstResponder(text)
        loader = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                let doc = try source ?? TextDocument.read(url)
                let markdown = TextDocument.isMarkdown(url) ? MarkdownDocument(doc.text) : nil
                return (doc, markdown)
            }
            do {
                let (doc, parsed) = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: { work.cancel() }
                guard let self, !Task.isCancelled else { return }
                document = doc
                markdown = parsed
                toggle.isHidden = parsed == nil
                refreshLanguage()
                render()
            } catch {
                guard let self, !Task.isCancelled else { return }
                loadFailed = true
                refreshLanguage()
                text.string = error.localizedDescription
            }
        }
    }

    func refreshLanguage() {
        text.setAccessibilityLabel(tr("文档内容"))
        toggle.setAccessibilityLabel(tr("Markdown 显示方式"))
        toggle.setLabel(tr("阅读"), forSegment: 0)
        toggle.setLabel(tr("原文"), forSegment: 1)
        guard let doc = document else {
            status.stringValue = loadFailed ? tr("无法读取为文本") : tr("正在读取…")
            return
        }
        let format = markdown != nil ? "Markdown" : (isMarkdown ? tr("Markdown 原文") : tr("文本"))
        let summary = doc.truncated ? tr("只显示前 2 MiB") : (doc.text.isEmpty ? tr("空文件") : (doc.text.count == 1 ? tr("1 个字符") : tr("%@ 个字符", doc.text.count)))
        status.stringValue = "\(format)    ·    \(doc.encoding)    ·    \(summary)"
    }

    @objc private func render() {
        guard let document else { return }
        if let markdown, toggle.selectedSegment == 0 {
            text.textStorage?.setAttributedString(markdown.styled())
        } else {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4
            text.textStorage?.setAttributedString(NSAttributedString(string: document.text, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 15, weight: .regular),
                .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph
            ]))
        }
        text.setSelectedRange(NSRange(location: 0, length: 0))
        text.scrollRangeToVisible(NSRange(location: 0, length: 0))
        makeFirstResponder(text)
    }

    func showFind() {
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        text.performTextFinderAction(item)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, [49, 53].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           (firstResponder as? NSTextView)?.isEditable != true {
            if !event.isARepeat { close() }
            return
        }
        super.sendEvent(event)
    }

    override func close() {
        loader?.cancel()
        super.close()
        onDismiss?()
        onDismiss = nil
    }
}
