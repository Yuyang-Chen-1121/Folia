import AppKit
import Foundation
import UniformTypeIdentifiers

@objc(ShareViewController)
final class ShareViewController: NSViewController {
    private let titleLabel = NSTextField(labelWithString: "收集到 Folia 文献库")
    private let detailLabel = NSTextField(wrappingLabelWithString: "正在读取分享内容…")
    private let saveButton = NSButton(title: "保存到 Folia", target: nil, action: nil)
    private let cancelButton = NSButton(title: "取消", target: nil, action: nil)

    private var collectedFiles: [URL] = []
    private var collectedWebURL: URL?
    private var collectedText: String?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 170))
        root.wantsLayer = true

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.maximumNumberOfLines = 3

        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.target = self
        saveButton.action = #selector(handleSave)

        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(handleCancel)

        let buttonRow = NSStackView(views: [NSView(), cancelButton, saveButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8

        let stack = NSStackView(views: [titleLabel, detailLabel, buttonRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -16),
            buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        inspectExtensionItems()
    }

    private func inspectExtensionItems() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            detailLabel.stringValue = "未检测到可导入内容。"
            saveButton.isEnabled = false
            return
        }

        let group = DispatchGroup()
        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    group.enter()
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { [weak self] data, _ in
                        defer { group.leave() }
                        let url = (data as? URL) ?? (data as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                        if let url {
                            DispatchQueue.main.async { self?.collectedFiles.append(url) }
                        }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    group.enter()
                    provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { [weak self] data, _ in
                        defer { group.leave() }
                        if let url = data as? URL {
                            DispatchQueue.main.async { self?.collectedWebURL = url }
                        }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    group.enter()
                    provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { [weak self] data, _ in
                        defer { group.leave() }
                        if let text = data as? String {
                            DispatchQueue.main.async { self?.collectedText = text }
                        }
                    }
                }
            }
        }

        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            if !self.collectedFiles.isEmpty {
                let names = self.collectedFiles.map(\.lastPathComponent).joined(separator: ", ")
                self.detailLabel.stringValue = "准备导入 \(self.collectedFiles.count) 个文件：\(names)"
            } else if let webURL = self.collectedWebURL {
                self.detailLabel.stringValue = "保存网页摘录笔记：\(webURL.absoluteString)"
            } else if let text = self.collectedText {
                self.detailLabel.stringValue = "保存文本摘录：\(text.prefix(90))"
            } else {
                self.detailLabel.stringValue = "暂不支持此分享项。"
                self.saveButton.isEnabled = false
            }
        }
    }

    @objc private func handleSave() {
        let inboxURL = resolveInboxURL()
        try? FileManager.default.createDirectory(at: inboxURL, withIntermediateDirectories: true)

        for file in collectedFiles {
            let dest = inboxURL.appendingPathComponent(file.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: file, to: dest)
        }

        if let webURL = collectedWebURL {
            let timestamp = ISO8601DateFormatter().string(from: Date())
            let slug = (webURL.host ?? "webclip").replacingOccurrences(of: ".", with: "_")
            let filename = "WebClip_\(slug)_\(Int(Date().timeIntervalSince1970)).md"
            let md = """
            # \(webURL.host ?? "Web Clip")

            - 来源链接：[\(webURL.absoluteString)](\(webURL.absoluteString))
            - 收集时间：\(timestamp)

            \(collectedText ?? "")
            """
            try? md.write(to: inboxURL.appendingPathComponent(filename), atomically: true, encoding: .utf8)
        } else if let text = collectedText, collectedFiles.isEmpty {
            let filename = "Clip_\(Int(Date().timeIntervalSince1970)).md"
            let md = "# 快速摘录\n\n\(text)\n"
            try? md.write(to: inboxURL.appendingPathComponent(filename), atomically: true, encoding: .utf8)
        }

        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    @objc private func handleCancel() {
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }

    private func resolveInboxURL() -> URL {
        let configURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Folia/config.json")
        if let data = try? Data(contentsOf: configURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let libPath = json["libraryPath"] as? String, !libPath.isEmpty {
            return URL(fileURLWithPath: libPath, isDirectory: true)
                .appendingPathComponent(".folia/inbox", isDirectory: true)
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        return docs.appendingPathComponent("FoliaLibrary/.folia/inbox", isDirectory: true)
    }
}
