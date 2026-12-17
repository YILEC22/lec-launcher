import UIKit
import UniformTypeIdentifiers

/// LEC launcher shell: portrait, deep black + wine red + gold,
/// matching the logo. Self-written product surface (no other
/// launcher's layout): five pages — 主页 / 账号 / 版本 / 世界 /
/// 设置 (日志与关于在设置页内).
///
/// Plan A: winit owns main and the event loop, so in an engine build
/// this shell is presented modally inside that same run loop (bridge
/// callback from the engine's first `resumed`), over the landscape
/// engine window. "进入游戏" dismisses it and reveals the engine.
/// In the shell-only fallback it is the root page and entering
/// reports honestly that no engine is embedded. Features that are
/// not wired to the engine yet say so on their page instead of
/// pretending.

enum LECTheme {
    static let wine = UIColor(red: 0.29, green: 0.05, blue: 0.09, alpha: 1)
    static let gold = UIColor(red: 0.79, green: 0.64, blue: 0.15, alpha: 1)
    static let background = UIColor(red: 0.04, green: 0.03, blue: 0.04, alpha: 1)
    static let card = UIColor(red: 0.10, green: 0.07, blue: 0.09, alpha: 1)
    static let text = UIColor.white
    static let secondary = UIColor(white: 0.78, alpha: 1)

    static func label(
        _ text: String, size: CGFloat = 15,
        weight: UIFont.Weight = .regular, color: UIColor = text
    ) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.numberOfLines = 0
        return label
    }

    static func button(
        _ title: String, filled: Bool = false
    ) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        button.setTitleColor(filled ? .white : gold, for: .normal)
        button.backgroundColor = filled ? wine : .clear
        button.layer.borderColor = gold.cgColor
        button.layer.borderWidth = 1
        button.layer.cornerRadius = 14
        button.heightAnchor.constraint(equalToConstant: 50).isActive = true
        return button
    }

    /// Wine-wash + gold-hairline backdrop shared by every page.
    static func installBackdrop(in view: UIView) {
        view.backgroundColor = background
        let wash = UIView()
        wash.backgroundColor = wine.withAlphaComponent(0.45)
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
            wash.heightAnchor.constraint(
                equalTo: view.heightAnchor, multiplier: 0.30),
            hairline.leadingAnchor.constraint(
                equalTo: view.leadingAnchor, constant: 28),
            hairline.trailingAnchor.constraint(
                equalTo: view.trailingAnchor, constant: -28),
            hairline.bottomAnchor.constraint(equalTo: wash.topAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1),
        ])
    }
}

/// One launcher page: scrollable vertical stack of cards.
class LauncherPageViewController: UIViewController {
    let stack = UIStackView()

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        .portrait
    }
    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        LECTheme.installBackdrop(in: view)
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(
                equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(
                equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(
                equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(
                equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -24),
        ])
    }

    @discardableResult
    func addCard(title: String) -> UIStackView {
        let card = UIView()
        card.backgroundColor = LECTheme.card.withAlphaComponent(0.92)
        card.layer.cornerRadius = 16
        card.layer.borderColor = LECTheme.gold.withAlphaComponent(0.45).cgColor
        card.layer.borderWidth = 1
        let inner = UIStackView()
        inner.axis = .vertical
        inner.spacing = 10
        inner.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            inner.bottomAnchor.constraint(
                equalTo: card.bottomAnchor, constant: -16),
            inner.leadingAnchor.constraint(
                equalTo: card.leadingAnchor, constant: 16),
            inner.trailingAnchor.constraint(
                equalTo: card.trailingAnchor, constant: -16),
        ])
        inner.addArrangedSubview(
            LECTheme.label(title, size: 17, weight: .bold, color: LECTheme.gold))
        stack.addArrangedSubview(card)
        return inner
    }

    func showMessage(_ title: String, _ message: String) {
        let alert = UIAlertController(
            title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}

final class LauncherViewController: UIViewController {
    private let onEnter: (() -> Void)?
    private var pages: [LauncherPageViewController] = []
    private var tabButtons: [UIButton] = []
    private let contentView = UIView()
    private var currentIndex = -1

    init(onEnter: (() -> Void)?) {
        self.onEnter = onEnter
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        .portrait
    }
    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = LECTheme.background

        let home = HomePageViewController(onEnter: onEnter)
        let account = AccountPageViewController()
        let version = VersionPageViewController()
        let worlds = WorldsPageViewController()
        let settings = SettingsPageViewController()
        pages = [home, account, version, worlds, settings]
        account.onGoToVersion = { [weak self] in self?.select(2) }
        home.onGoToPage = { [weak self] index in self?.select(index) }

        // Header: logo + wordmark.
        let logo = UIImageView(image: UIImage(named: "Logo"))
        logo.contentMode = .scaleAspectFit
        logo.layer.cornerRadius = 10
        logo.clipsToBounds = true
        logo.layer.borderColor = LECTheme.gold.withAlphaComponent(0.7).cgColor
        logo.layer.borderWidth = 1
        let wordmark = LECTheme.label("LEC 启动器", size: 22, weight: .bold)
        let header = UIStackView(arrangedSubviews: [logo, wordmark])
        header.axis = .horizontal
        header.spacing = 12
        header.alignment = .center
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)

        contentView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(contentView)

        // Bottom tab bar, self-drawn in the house style.
        let tabBar = UIView()
        tabBar.backgroundColor = UIColor(
            red: 0.07, green: 0.04, blue: 0.06, alpha: 1)
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tabBar)
        let tabLine = UIView()
        tabLine.backgroundColor = LECTheme.gold
        tabLine.translatesAutoresizingMaskIntoConstraints = false
        tabBar.addSubview(tabLine)
        let titles = ["主页", "账号", "版本", "世界", "设置"]
        let tabStack = UIStackView()
        tabStack.axis = .horizontal
        tabStack.distribution = .fillEqually
        tabStack.translatesAutoresizingMaskIntoConstraints = false
        tabBar.addSubview(tabStack)
        for (index, title) in titles.enumerated() {
            let button = UIButton(type: .system)
            button.setTitle(title, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
            button.tag = index
            button.addTarget(
                self, action: #selector(tabTapped(_:)), for: .touchUpInside)
            tabButtons.append(button)
            tabStack.addArrangedSubview(button)
        }
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 40),
            logo.heightAnchor.constraint(equalToConstant: 40),
            header.topAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            header.leadingAnchor.constraint(
                equalTo: view.leadingAnchor, constant: 24),
            contentView.topAnchor.constraint(
                equalTo: header.bottomAnchor, constant: 6),
            contentView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: tabBar.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tabBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tabLine.topAnchor.constraint(equalTo: tabBar.topAnchor),
            tabLine.leadingAnchor.constraint(equalTo: tabBar.leadingAnchor),
            tabLine.trailingAnchor.constraint(equalTo: tabBar.trailingAnchor),
            tabLine.heightAnchor.constraint(equalToConstant: 1),
            tabStack.topAnchor.constraint(
                equalTo: tabBar.topAnchor, constant: 8),
            tabStack.leadingAnchor.constraint(equalTo: tabBar.leadingAnchor),
            tabStack.trailingAnchor.constraint(equalTo: tabBar.trailingAnchor),
            tabStack.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -6),
            tabStack.heightAnchor.constraint(equalToConstant: 44),
        ])
        select(0)
    }

    @objc private func tabTapped(_ sender: UIButton) {
        select(sender.tag)
    }

    func select(_ index: Int) {
        guard index != currentIndex, pages.indices.contains(index) else {
            return
        }
        if currentIndex >= 0 {
            let old = pages[currentIndex]
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        currentIndex = index
        let page = pages[index]
        addChild(page)
        page.view.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(page.view)
        NSLayoutConstraint.activate([
            page.view.topAnchor.constraint(equalTo: contentView.topAnchor),
            page.view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            page.view.leadingAnchor.constraint(
                equalTo: contentView.leadingAnchor),
            page.view.trailingAnchor.constraint(
                equalTo: contentView.trailingAnchor),
        ])
        page.didMove(toParent: self)
        for (i, button) in tabButtons.enumerated() {
            button.setTitleColor(
                i == index ? LECTheme.gold : LECTheme.secondary,
                for: .normal)
        }
    }
}

/// 主页: identity, readiness at a glance, enter game.
final class HomePageViewController: LauncherPageViewController {
    private let onEnter: (() -> Void)?
    var onGoToPage: ((Int) -> Void)?
    private let profileLabel = LECTheme.label("", size: 15)
    private let resourceLabel = LECTheme.label("", size: 15)
    private let tablesLabel = LECTheme.label("", size: 15)
    private let worldsLabel = LECTheme.label("", size: 15)
    private let modeLabel = LECTheme.label("", size: 15)
    private let errorLabel = LECTheme.label(
        "", size: 14, color: UIColor(red: 0.95, green: 0.55, blue: 0.45, alpha: 1))

    init(onEnter: (() -> Void)?) {
        self.onEnter = onEnter
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let hero = addCard(title: "LEC")
        let logo = UIImageView(image: UIImage(named: "Logo"))
        logo.contentMode = .scaleAspectFit
        logo.layer.cornerRadius = 24
        logo.clipsToBounds = true
        logo.layer.borderColor = LECTheme.gold.withAlphaComponent(0.7).cgColor
        logo.layer.borderWidth = 1
        logo.heightAnchor.constraint(equalToConstant: 120).isActive = true
        hero.addArrangedSubview(logo)
        let subtitle = LECTheme.label(
            "完整启动进世界 · 正版验证后国内源下载 · 离线账号免登录游玩",
            size: 14, color: LECTheme.secondary)
        subtitle.textAlignment = .center
        hero.addArrangedSubview(subtitle)

        let status = addCard(title: "状态")
        status.addArrangedSubview(errorLabel)
        status.addArrangedSubview(modeLabel)
        status.addArrangedSubview(profileLabel)
        status.addArrangedSubview(resourceLabel)
        status.addArrangedSubview(tablesLabel)
        status.addArrangedSubview(worldsLabel)

        let enter = LECTheme.button("进入游戏", filled: true)
        enter.titleLabel?.font = .systemFont(ofSize: 20, weight: .bold)
        enter.addTarget(self, action: #selector(enterGame), for: .touchUpInside)
        stack.addArrangedSubview(enter)

        let shortcuts = addCard(title: "快捷入口")
        for (title, index) in [
            ("账号与皮肤", 1), ("版本与资源下载", 2),
            ("世界存档", 3), ("设置 / 日志 / 关于", 4),
        ] {
            let button = LECTheme.button(title)
            button.tag = index
            button.addTarget(
                self, action: #selector(shortcut(_:)), for: .touchUpInside)
            shortcuts.addArrangedSubview(button)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if let error = BootLog.lastError() {
            errorLabel.text = "上次启动失败：\(error)\n请关闭 App 后重新打开；"
                + "详情见设置页启动日志。"
            errorLabel.isHidden = false
        } else {
            errorLabel.isHidden = true
        }
        modeLabel.text = LaunchPlan.current().summary
        profileLabel.text = OfflineProfile.loadOrCreate().summary
        resourceLabel.text = ResourceStatus.summary()
        tablesLabel.text = DataTablePack.status().summary
        let count = WorldsStore.list().count
        worldsLabel.text = count == 0
            ? "世界：暂无存档（可在「世界」页导入）"
            : "世界：\(count) 个存档"
    }

    @objc private func shortcut(_ sender: UIButton) {
        onGoToPage?(sender.tag)
    }

    @objc private func enterGame() {
        if let onEnter {
            onEnter()
        } else {
            showMessage("引擎未接入", "这是外壳构建，还不能进入游戏。")
        }
    }
}

/// Shared resource-readiness wording (picked folder wins over the
/// downloaded root, same rule as main.swift).
enum ResourceStatus {
    static let bookmarkKey = "lec.resourcesFolderBookmark"

    static func rememberedFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey)
        else { return nil }
        var isStale = false
        return try? URL(
            resolvingBookmarkData: data, options: [],
            relativeTo: nil, bookmarkDataIsStale: &isStale)
    }

    static func summary() -> String {
        // Same判定 as launch (LaunchPlan): complete root means
        // full start next launch, title subset means title-only
        // with the full-start gaps named on the home mode line.
        let plan = LaunchPlan.current()
        if !plan.titleOnly {
            return "资源：完整根齐全（\(plan.source)），重启即完整启动"
        }
        if let url = rememberedFolder() {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let check = ResourceRoot.check(ResourceRoot.detect(under: url))
            if check.missing.isEmpty {
                return "资源「\(url.lastPathComponent)」：标题子集齐全"
                    + "（非完整根，重启进真标题）"
            }
            return "资源「\(url.lastPathComponent)」缺："
                + check.missing.joined(separator: "、")
        }
        let downloaded = ResourceDownloader.downloadedRoot()
        if ResourceRoot.check(downloaded).missing.isEmpty {
            return "资源：已在线下载标题子集（重启进真标题；组装后完整启动）"
        }
        return "资源：尚未下载，也未选择自备资源文件夹"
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
        if fm.fileExists(
            atPath: url.appendingPathComponent("assets/minecraft").path) {
            return url
        }
        let nested = url.appendingPathComponent("resources", isDirectory: true)
        if fm.fileExists(
            atPath: nested.appendingPathComponent("assets/minecraft").path) {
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
            && !has("assets/minecraft/lang/zh_cn.json") {
            missing.append("语言")
        }
        if !has("assets/minecraft/textures/gui/title/background/panorama_0.png") {
            missing.append("全景图")
        }
        if !has("assets/minecraft/textures/gui/sprites") {
            missing.append("界面图")
        }
        return Check(missing: missing)
    }
}
