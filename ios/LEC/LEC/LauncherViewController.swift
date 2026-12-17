import UIKit
import UniformTypeIdentifiers

/// LEC launcher home: portrait, deep black + wine red + gold, matching
/// the logo. Self-written product surface (no other launcher's layout).
///
/// Plan A: winit owns main and the event loop, so in an engine build
/// this page is presented modally inside that same run loop (bridge
/// callback from the engine's first `resumed`), over the landscape
/// engine window. "进入游戏" dismisses it and reveals the engine.
/// In the shell-only fallback it is the root page and entering reports
/// honestly that no engine is embedded.
final class LauncherViewController: UIViewController {
    private static let bookmarkKey = "lec.resourcesFolderBookmark"

    private let onEnter: (() -> Void)?
    private let resourceLabel = UILabel()

    init(onEnter: (() -> Void)?) {
        self.onEnter = onEnter
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // Launcher is portrait-locked; the game window locks landscape.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        let wine = UIColor(red: 0.29, green: 0.05, blue: 0.09, alpha: 1)
        let gold = UIColor(red: 0.79, green: 0.64, blue: 0.15, alpha: 1)
        view.backgroundColor = UIColor(red: 0.04, green: 0.03, blue: 0.04, alpha: 1)

        // Wine-red wash rising from the bottom, gold hairline above it.
        let wash = UIView()
        wash.backgroundColor = wine.withAlphaComponent(0.55)
        wash.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(wash)
        let hairline = UIView()
        hairline.backgroundColor = gold
        hairline.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hairline)
        NSLayoutConstraint.activate([
            wash.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            wash.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            wash.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            wash.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.34),
            hairline.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            hairline.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            hairline.bottomAnchor.constraint(equalTo: wash.topAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1),
        ])

        let logo = UIImageView(image: UIImage(named: "Logo"))
        logo.contentMode = .scaleAspectFit
        logo.layer.cornerRadius = 28
        logo.clipsToBounds = true
        logo.layer.borderColor = gold.withAlphaComponent(0.7).cgColor
        logo.layer.borderWidth = 1

        let title = UILabel()
        title.text = "LEC 启动器"
        title.font = .systemFont(ofSize: 34, weight: .bold)
        title.textColor = .white
        title.textAlignment = .center

        let subtitle = UILabel()
        subtitle.text = "真标题画面 · 自备资源（无资源时占位）"
        subtitle.font = .systemFont(ofSize: 15, weight: .regular)
        subtitle.textColor = UIColor(white: 0.75, alpha: 1)
        subtitle.textAlignment = .center

        resourceLabel.font = .systemFont(ofSize: 14, weight: .regular)
        resourceLabel.textColor = UIColor(white: 0.85, alpha: 1)
        resourceLabel.textAlignment = .center
        resourceLabel.numberOfLines = 0

        let pick = UIButton(type: .system)
        pick.setTitle("选择自备资源文件夹", for: .normal)
        pick.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        pick.setTitleColor(gold, for: .normal)
        pick.layer.borderColor = gold.cgColor
        pick.layer.borderWidth = 1
        pick.layer.cornerRadius = 14
        pick.addTarget(self, action: #selector(pickResources), for: .touchUpInside)

        let enter = UIButton(type: .system)
        enter.setTitle("进入游戏", for: .normal)
        enter.titleLabel?.font = .systemFont(ofSize: 20, weight: .bold)
        enter.setTitleColor(.white, for: .normal)
        enter.backgroundColor = wine
        enter.layer.borderColor = gold.cgColor
        enter.layer.borderWidth = 1
        enter.layer.cornerRadius = 16
        enter.addTarget(self, action: #selector(enterGame), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [logo, title, subtitle, resourceLabel, pick, enter])
        stack.axis = .vertical
        stack.spacing = 18
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 168),
            logo.heightAnchor.constraint(equalToConstant: 168),
            pick.widthAnchor.constraint(equalToConstant: 280),
            pick.heightAnchor.constraint(equalToConstant: 52),
            enter.widthAnchor.constraint(equalToConstant: 280),
            enter.heightAnchor.constraint(equalToConstant: 60),
            stack.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(
                greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(
                lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
        ])
        refreshResourceLabel()
    }

    @objc private func enterGame() {
        if let onEnter {
            onEnter()
        } else {
            let alert = UIAlertController(
                title: "引擎未接入",
                message: "这是外壳构建，还不能进入游戏。",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
        }
    }

    @objc private func pickResources() {
        // System-native picker (SwiftUI importer reported dead on
        // sideloaded apps); bookmark only, nothing copied or downloaded.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    private func refreshResourceLabel() {
        guard let url = rememberedFolder() else {
            resourceLabel.text = "资源：尚未选择自备资源文件夹"
            return
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let root = ResourceRoot.detect(under: url)
        let check = ResourceRoot.check(root)
        if check.missing.isEmpty {
            resourceLabel.text =
                "资源「\(url.lastPathComponent)」：字体/语言/全景/界面齐全\n重启 App 后点进入游戏即真标题画面"
        } else {
            resourceLabel.text =
                "资源「\(url.lastPathComponent)」缺：\(check.missing.joined(separator: "、"))\n请选择含 assets/minecraft 的资源根目录"
        }
    }

    private func rememberedFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return nil }
        var isStale = false
        return try? URL(
            resolvingBookmarkData: data, options: [],
            relativeTo: nil, bookmarkDataIsStale: &isStale)
    }
}

extension LauncherViewController: UIDocumentPickerDelegate {
    func documentPicker(
        _ controller: UIDocumentPickerViewController,
        didPickDocumentsAt urls: [URL]
    ) {
        guard let url = urls.first else { return }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        if let data = try? url.bookmarkData(
            options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        {
            UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        }
        refreshResourceLabel()
    }
}


/// What the title screen reads from a user-provided resources root
/// (engine title-only loader: UiResources over this directory).
/// Layout is the prepared-resources shape: `assets/minecraft/...`
/// directly under the root (a nested `resources/` is also accepted).
/// Checking is read-only and downloads nothing.
enum ResourceRoot {
    static func detect(under url: URL) -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.appendingPathComponent("assets/minecraft").path) {
            return url
        }
        let nested = url.appendingPathComponent("resources", isDirectory: true)
        if fm.fileExists(atPath: nested.appendingPathComponent("assets/minecraft").path) {
            return nested
        }
        return url
    }

    struct Check { var missing: [String] }

    static func check(_ root: URL) -> Check {
        let fm = FileManager.default
        func has(_ relative: String) -> Bool {
            fm.fileExists(atPath: root.appendingPathComponent(relative).path)
        }
        var missing: [String] = []
        // Font is the readability gate: without it text draws nothing.
        if !has("assets/minecraft/font/default.json") { missing.append("字体") }
        if !has("assets/minecraft/lang/en_us.json")
            && !has("assets/minecraft/lang/zh_cn.json") { missing.append("语言") }
        if !has("assets/minecraft/textures/gui/title/background/panorama_0.png") {
            missing.append("全景图")
        }
        if !has("assets/minecraft/textures/gui/sprites") { missing.append("界面图") }
        return Check(missing: missing)
    }
}
