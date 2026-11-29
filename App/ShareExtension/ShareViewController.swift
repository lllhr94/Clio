import Foundation
import UIKit
import UniformTypeIdentifiers

/// Dual-track system Share Extension for Clio:
/// - Track 1 (works on wildcard sideloaded certs with zero App Group): passes shared text/links/small text files
///   through the team Keychain (`Shelf.putSharedDraft`) and opens `clio://share` (falling back to URL query items
///   if Keychain sharing is unavailable).
/// - Track 2 (App Group provisioned builds): stages shared binary files/images into `SharedInbox/` and opens
///   `clio://share?source=group`. When App Group is unavailable for binary files, displays clear guidance instead of
///   silently dropping the user's file.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let card = UIView()
    private let titleLabel = UILabel()
    private let bodyLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let actionButton = UIButton(type: .system)
    private var started = false

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        Task { await processSharedItems() }
    }

    private func setupUI() {
        view.backgroundColor = UIColor.black.withAlphaComponent(0.28)

        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.13, green: 0.125, blue: 0.12, alpha: 1)
                : UIColor(red: 0.985, green: 0.975, blue: 0.955, alpha: 1)
        }
        card.layer.cornerRadius = 24
        card.layer.cornerCurve = .continuous
        view.addSubview(card)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = UIFont.systemFont(ofSize: 18, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.text = "正在交给 Clio…"

        bodyLabel.translatesAutoresizingMaskIntoConstraints = false
        bodyLabel.font = UIFont.systemFont(ofSize: 14, weight: .regular)
        bodyLabel.textColor = .secondaryLabel
        bodyLabel.textAlignment = .center
        bodyLabel.numberOfLines = 0
        bodyLabel.text = "准备把内容带到对话输入框"

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()

        actionButton.translatesAutoresizingMaskIntoConstraints = false
        var cfg = UIButton.Configuration.filled()
        cfg.title = "知道了"
        cfg.cornerStyle = .capsule
        actionButton.configuration = cfg
        actionButton.isHidden = true
        actionButton.addAction(UIAction { [weak self] _ in
            self?.finish()
        }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [spinner, titleLabel, bodyLabel, actionButton])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
        ])
    }

    private func showNotice(title: String, detail: String) {
        spinner.stopAnimating()
        spinner.isHidden = true
        titleLabel.text = title
        bodyLabel.text = detail
        actionButton.isHidden = false
    }

    private func processSharedItems() async {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem], !items.isEmpty else {
            finish()
            return
        }

        var collectedTexts: [String] = []
        var collectedURLs: [String] = []
        var collectedTitle: String?
        var fileURLs: [URL] = []

        for item in items {
            if collectedTitle == nil, let attr = item.attributedTitle?.string.trimmingCharacters(in: .whitespacesAndNewlines), !attr.isEmpty {
                collectedTitle = attr
            }
            if let content = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines), !content.isEmpty {
                collectedTexts.append(content)
            }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
                   let url = await loadURL(from: provider, typeIdentifier: UTType.fileURL.identifier),
                   url.isFileURL {
                    fileURLs.append(url)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                          let url = await loadImageTempFile(from: provider) {
                    fileURLs.append(url)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                          let url = await loadURL(from: provider, typeIdentifier: UTType.url.identifier) {
                    if url.isFileURL {
                        fileURLs.append(url)
                    } else {
                        collectedURLs.append(url.absoluteString)
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let text = await loadText(from: provider, typeIdentifier: UTType.plainText.identifier),
                          !text.isEmpty {
                    collectedTexts.append(text)
                }
            }
        }

        // If binary/image files were shared, try App Group SharedInbox first.
        if !fileURLs.isEmpty {
            if let inbox = Shelf.appGroupSharedInboxURL() {
                let staged = stageFiles(fileURLs, into: inbox)
                if staged > 0 {
                    openClio(URL(string: "clio://share?source=group")!)
                    return
                }
            }
            // Fallback for small UTF-8 text files when App Group is absent on wildcard sideloading.
            var textExtracted: [String] = []
            var hasBinary = false
            for fileURL in fileURLs {
                let access = fileURL.startAccessingSecurityScopedResource()
                defer { if access { fileURL.stopAccessingSecurityScopedResource() } }
                if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
                   let size = attrs[.size] as? Int64,
                   size <= 64 * 1024,
                   let data = try? Data(contentsOf: fileURL),
                   let utf8 = String(data: data, encoding: .utf8),
                   !utf8.contains("\0") {
                    textExtracted.append("【\(fileURL.lastPathComponent)】\n\(utf8)")
                } else {
                    hasBinary = true
                }
            }
            if !textExtracted.isEmpty && !hasBinary {
                collectedTexts.append(contentsOf: textExtracted)
            } else if hasBinary && collectedTexts.isEmpty && collectedURLs.isEmpty {
                showNotice(
                    title: "请用「用 Clio 打开」传入文件",
                    detail: "当前签名未开启 App Group 共享容器，分享扩展无法直接传递图片或文档。请返回系统分享菜单，选择底部的「用 Clio 打开」（或先复制文字/链接再分享）。"
                )
                return
            }
        }

        let uniqueTexts = deduplicate(collectedTexts)
        let joinedText = uniqueTexts.joined(separator: "\n\n")
        let firstURL = collectedURLs.first

        guard !joinedText.isEmpty || firstURL != nil else {
            showNotice(title: "未读取到可分享内容", detail: "请尝试先复制文字或链接，或从系统分享菜单选择「用 Clio 打开」。")
            return
        }

        let payload = SharedDraftPayload(text: joinedText, url: firstURL, title: collectedTitle)
        let storedInKeychain = Shelf.putSharedDraft(payload)

        if storedInKeychain {
            openClio(URL(string: "clio://share?source=shelf")!)
        } else {
            var comps = URLComponents()
            comps.scheme = "clio"
            comps.host = "share"
            var query: [URLQueryItem] = []
            if !joinedText.isEmpty {
                query.append(URLQueryItem(name: "text", value: String(joinedText.prefix(4000))))
            }
            if let firstURL {
                query.append(URLQueryItem(name: "url", value: firstURL))
            }
            if let collectedTitle {
                query.append(URLQueryItem(name: "title", value: collectedTitle))
            }
            comps.queryItems = query
            if let target = comps.url {
                openClio(target)
            } else {
                finish()
            }
        }
    }

    private func stageFiles(_ urls: [URL], into inbox: URL) -> Int {
        let fm = FileManager.default
        try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        var totalBytes: Int64 = 0
        let capBytes: Int64 = 50 * 1024 * 1024
        var count = 0
        for url in urls.prefix(9) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
            guard size > 0, totalBytes + size <= capBytes else { continue }
            let safeName = url.lastPathComponent.replacingOccurrences(of: "/", with: "-")
            let dest = inbox.appendingPathComponent("\(UUID().uuidString.prefix(8))-\(safeName)")
            if (try? fm.copyItem(at: url, to: dest)) != nil {
                totalBytes += size
                count += 1
            }
        }
        return count
    }

    private func deduplicate(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }

    private func loadURL(from provider: NSItemProvider, typeIdentifier: String) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let str = item as? String, let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else if let data = item as? Data, let str = String(data: data, encoding: .utf8), let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadText(from provider: NSItemProvider, typeIdentifier: String) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                if let text = item as? String {
                    continuation.resume(returning: text.trimmingCharacters(in: .whitespacesAndNewlines))
                } else if let data = item as? Data, let text = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: text.trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadImageTempFile(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { item, _ in
                if let url = item as? URL, url.isFileURL {
                    continuation.resume(returning: url)
                } else if let img = item as? UIImage, let data = img.jpegData(compressionQuality: 0.9) {
                    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("shared-\(UUID().uuidString.prefix(8)).jpg")
                    try? data.write(to: temp, options: .atomic)
                    continuation.resume(returning: temp)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func openClio(_ url: URL) {
        var responder: UIResponder? = self
        let selector = sel_registerName("openURL:")
        while let current = responder {
            if current.responds(to: selector) {
                current.perform(selector, with: url)
                break
            }
            responder = current.next
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.finish()
        }
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}
