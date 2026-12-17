import AppKit
import Quartz
import FileLaneCore

/// A shared Quick Look data source for ordinary files and short-lived archive
/// members. Text has its own reader so a Markdown Quick Look extension is optional.
class PreviewHostWindow: NSWindow, QLPreviewPanelDataSource {
    private var previews = [URL]()
    private var storage: ArchivePreview?
    private var reader: TextPreviewWindow?

    var isPresentingPreview: Bool { reader != nil || !previews.isEmpty }

    func presentText(_ url: URL, document: TextDocument? = nil) {
        dismissPreview()
        let window = TextPreviewWindow(url: url, document: document)
        reader = window
        window.onDismiss = { [weak self] in
            self?.reader = nil
            self?.readerDidClose()
        }
        window.makeKeyAndOrderFront(nil)
    }

    func readerDidClose() {}

    func presentPreview(_ urls: [URL], storage: ArchivePreview? = nil) {
        guard let first = urls.first else { return }
        if storage == nil, urls.count == 1, TextDocument.supports(first), !first.hasDirectoryPath {
            presentText(first)
            return
        }
        dismissPreview()
        guard let panel = QLPreviewPanel.shared() else { return }
        self.storage = storage
        previews = urls
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: panel)
        NotificationCenter.default.addObserver(self, selector: #selector(previewDidClose),
                                               name: NSWindow.willCloseNotification, object: panel)
        panel.makeKeyAndOrderFront(nil)
        panel.updateController()
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
    }

    @discardableResult
    func dismissPreview() -> Bool {
        if let reader {
            reader.close()
            return true
        }
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
              panel.isVisible, panel.dataSource === self else { return false }
        panel.close()
        return true
    }

    override func close() {
        dismissPreview()
        super.close()
    }

    @objc private func previewDidClose() {
        previews = []
        storage = nil
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { !previews.isEmpty }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = self }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        if panel.dataSource === self { panel.dataSource = nil }
        previewDidClose()
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previews.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard previews.indices.contains(index) else { return nil }
        return previews[index] as NSURL
    }
}
