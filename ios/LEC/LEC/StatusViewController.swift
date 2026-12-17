import UIKit
import UniformTypeIdentifiers

/// Honest status screen for the skeleton build.
///
/// This is not a game screen and must never imitate one: the engine is not
/// embedded yet and no resources have been verified. The only working
/// feature is picking a user-provided resources folder through the system
/// document picker and remembering it with a security-scoped bookmark.
/// Nothing is downloaded, and no game files ship with the app.
final class StatusViewController: UIViewController {
    private static let bookmarkKey = "lec.resourcesFolderBookmark"

    private let statusLabel = UILabel()
    private let folderLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let titleLabel = UILabel()
        titleLabel.text = "LEC"
        titleLabel.font = .preferredFont(forTextStyle: .largeTitle)
        titleLabel.textAlignment = .center

        statusLabel.text = "引擎未接入 · 资源未就绪\n这是骨架构建，还不能进入游戏。"
        statusLabel.font = .preferredFont(forTextStyle: .body)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0

        folderLabel.font = .preferredFont(forTextStyle: .footnote)
        folderLabel.textColor = .secondaryLabel
        folderLabel.textAlignment = .center
        folderLabel.numberOfLines = 0

        let pickButton = UIButton(type: .system)
        pickButton.setTitle("选择自备资源文件夹", for: .normal)
        pickButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        pickButton.addTarget(self, action: #selector(pickResourcesFolder), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [titleLabel, statusLabel, pickButton, folderLabel])
        stack.axis = .vertical
        stack.spacing = 20
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(
                greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(
                lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
        ])

        refreshFolderLabel()
    }

    // Portrait-locked launcher shell; landscape is for the game only.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
    override var prefersStatusBarHidden: Bool { true }

    @objc private func pickResourcesFolder() {
        // System-native picker, folder only, no copy: we keep a bookmark to
        // the user's own folder instead of duplicating unknown amounts of
        // data into the sandbox before a resource format even exists.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    private func refreshFolderLabel() {
        if let name = rememberedFolderName() {
            folderLabel.text = "已选择文件夹：\(name)（尚未校验内容）"
        } else {
            folderLabel.text = "尚未选择资源文件夹"
        }
    }

    private func rememberedFolderName() -> String? {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return nil }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else { return nil }
        return url.lastPathComponent
    }
}

extension StatusViewController: UIDocumentPickerDelegate {
    func documentPicker(
        _ controller: UIDocumentPickerViewController,
        didPickDocumentsAt urls: [URL]
    ) {
        guard let url = urls.first else { return }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        // No .minimalBookmark: a minimal bookmark may not carry the
        // security-scoped access the picker granted, which is the whole
        // point of remembering this folder.
        if let data = try? url.bookmarkData(
            options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        {
            UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        }
        // Selecting a folder does not make resources "ready": there is no
        // manifest contract yet, and the bridge check is not linked in.
        refreshFolderLabel()
    }
}
