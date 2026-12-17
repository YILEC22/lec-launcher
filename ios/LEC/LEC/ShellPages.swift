import UIKit
import UniformTypeIdentifiers

/// 账号 / 版本 / 世界 / 设置 pages of the LEC shell. Self-written,
/// house style (deep black, wine red, gold). Anything not yet wired
/// to the engine is labelled as such on the page.

// MARK: - 账号

final class AccountPageViewController: LauncherPageViewController {
    var onGoToVersion: (() -> Void)?
    private var profile = OfflineProfile.loadOrCreate()
    private let avatarLabel = UILabel()
    private let profileLabel = LECTheme.label("", size: 15)
    private let genuineLabel = LECTheme.label("", size: 15)
    private let slimSwitch = UISwitch()
    private let skinControl = UISegmentedControl(
        items: ["经典占位皮肤", "纤细占位皮肤"])

    override func viewDidLoad() {
        super.viewDidLoad()
        let offline = addCard(title: "离线账号（免登录游玩）")
        avatarLabel.font = .systemFont(ofSize: 44, weight: .bold)
        avatarLabel.textColor = LECTheme.gold
        avatarLabel.textAlignment = .center
        avatarLabel.backgroundColor = LECTheme.wine
        avatarLabel.layer.cornerRadius = 20
        avatarLabel.layer.borderColor = LECTheme.gold.cgColor
        avatarLabel.layer.borderWidth = 1
        avatarLabel.clipsToBounds = true
        avatarLabel.heightAnchor.constraint(equalToConstant: 96).isActive = true
        offline.addArrangedSubview(avatarLabel)
        offline.addArrangedSubview(profileLabel)
        let rename = LECTheme.button("改名字")
        rename.addTarget(self, action: #selector(rename), for: .touchUpInside)
        offline.addArrangedSubview(rename)
        let slimRow = UIStackView(arrangedSubviews: [
            LECTheme.label("纤细体型", size: 15), slimSwitch,
        ])
        slimRow.axis = .horizontal
        slimRow.distribution = .equalSpacing
        slimSwitch.onTintColor = LECTheme.wine
        slimSwitch.addTarget(
            self, action: #selector(slimChanged), for: .valueChanged)
        offline.addArrangedSubview(slimRow)
        skinControl.selectedSegmentTintColor = LECTheme.wine
        skinControl.setTitleTextAttributes(
            [.foregroundColor: UIColor.white], for: .selected)
        skinControl.setTitleTextAttributes(
            [.foregroundColor: LECTheme.secondary], for: .normal)
        skinControl.addTarget(
            self, action: #selector(skinChanged), for: .valueChanged)
        offline.addArrangedSubview(skinControl)
        offline.addArrangedSubview(LECTheme.label(
            "皮肤目前是占位样式，自定义皮肤导入还没接通；"
                + "角色卡保存在本机，进世界时引擎会读它。",
            size: 13, color: LECTheme.secondary))

        let genuine = addCard(title: "正版账号（下载验证用）")
        genuine.addArrangedSubview(genuineLabel)
        genuine.addArrangedSubview(LECTheme.label(
            "游玩可以用离线账号；但下载游戏文件前必须先登录微软账号"
                + "验证正版所有权，验证后走国内源下载。",
            size: 13, color: LECTheme.secondary))
        let goDownload = LECTheme.button("去版本页登录并下载", filled: true)
        goDownload.addTarget(
            self, action: #selector(goVersion), for: .touchUpInside)
        genuine.addArrangedSubview(goDownload)
        let logout = LECTheme.button("退出正版登录（清本机令牌）")
        logout.addTarget(self, action: #selector(logout), for: .touchUpInside)
        genuine.addArrangedSubview(logout)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        profile = OfflineProfile.loadOrCreate()
        refresh()
    }

    private func refresh() {
        avatarLabel.text = String(profile.name.prefix(1)).uppercased()
        profileLabel.text = profile.summary
            + "\n本地 UUID：\(profile.uuid)"
        slimSwitch.isOn = profile.slim
        skinControl.selectedSegmentIndex = profile.slim ? 1 : 0
        let clientID = ResourceDownloader.configuredClientID != nil
        let loggedIn = ResourceDownloader.hasStoredLogin
        genuineLabel.text =
            "微软应用 ID：\(clientID ? "已配置" : "未配置（首次下载时填一次）")\n"
            + "正版登录：\(loggedIn ? "本机存有登录令牌（下载时仍会复验所有权）" : "未登录")"
    }

    @objc private func goVersion() { onGoToVersion?() }

    @objc private func logout() {
        ResourceDownloader.clearStoredLogin()
        refresh()
        showMessage("已退出", "本机正版登录令牌已清除。离线账号不受影响。")
    }

    @objc private func slimChanged() {
        profile.slim = slimSwitch.isOn
        profile.skin = profile.slim
            ? "placeholder-slim" : "placeholder-classic"
        profile.save()
        refresh()
    }

    @objc private func skinChanged() {
        profile.slim = skinControl.selectedSegmentIndex == 1
        profile.skin = profile.slim
            ? "placeholder-slim" : "placeholder-classic"
        profile.save()
        refresh()
    }

    @objc private func rename() {
        let alert = UIAlertController(
            title: "离线账号名字",
            message: "3-16 位字母、数字或下划线。只在本机用，不占服务器名字。",
            preferredStyle: .alert)
        alert.addTextField { $0.text = self.profile.name }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) {
            [weak self] _ in
            guard let self,
                  let text = alert.textFields?.first?.text?
                      .trimmingCharacters(in: .whitespaces)
            else { return }
            guard OfflineProfile.isValidName(text) else {
                self.showMessage(
                    "名字不合规", "需要 3-16 位字母、数字或下划线。")
                return
            }
            self.profile.name = text
            self.profile.save()
            self.refresh()
        })
        present(alert, animated: true)
    }
}

// MARK: - 版本与资源

final class VersionPageViewController: LauncherPageViewController {
    private enum PickerPurpose { case resources, tables }
    private var pickerPurpose: PickerPurpose = .resources
    private var downloading = false
    private let resourceLabel = LECTheme.label("", size: 15)
    private let tablesLabel = LECTheme.label("", size: 15)
    private let downloadLabel = LECTheme.label(
        "", size: 13, color: LECTheme.secondary)
    private let downloadBar = UIProgressView(progressViewStyle: .bar)

    override func viewDidLoad() {
        super.viewDidLoad()
        let version = addCard(title: "版本")
        let appVersion = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "0.1.0"
        version.addArrangedSubview(LECTheme.label(
            "LEC 启动器 \(appVersion)\n"
                + "引擎核心：Horizon 基线 654c3bc（固定版）\n"
                + "当前阶段：真标题画面（进世界需数据表，见下）",
            size: 15))

        let resources = addCard(title: "游戏资源（标题画面）")
        resources.addArrangedSubview(resourceLabel)
        let download = LECTheme.button(
            "正版登录并下载资源（国内源）", filled: true)
        download.addTarget(
            self, action: #selector(startDownload), for: .touchUpInside)
        resources.addArrangedSubview(download)
        downloadBar.progressTintColor = LECTheme.gold
        downloadBar.trackTintColor = UIColor(white: 0.25, alpha: 1)
        downloadBar.isHidden = true
        downloadLabel.isHidden = true
        resources.addArrangedSubview(downloadBar)
        resources.addArrangedSubview(downloadLabel)
        let pick = LECTheme.button("选择自备资源文件夹")
        pick.addTarget(
            self, action: #selector(pickResources), for: .touchUpInside)
        resources.addArrangedSubview(pick)
        resources.addArrangedSubview(LECTheme.label(
            "下载或选文件夹后重启 App 生效（引擎一次进程只启动一次）。",
            size: 13, color: LECTheme.secondary))

        let tables = addCard(title: "数据表（进世界准备）")
        tables.addArrangedSubview(tablesLabel)
        let importTables = LECTheme.button("导入自备数据表包（zip 或文件夹）")
        importTables.addTarget(
            self, action: #selector(pickTables), for: .touchUpInside)
        tables.addArrangedSubview(importTables)
        tables.addArrangedSubview(LECTheme.label(
            "表包由你在自己电脑上准备（pack-facts 打出的 zip），"
                + "导入时会校验 21 张必需表与 SHA-256，缺表整包拒绝。"
                + "App 与仓库都不内置游戏文件和表内容。",
            size: 13, color: LECTheme.secondary))
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
    }

    private func refresh() {
        resourceLabel.text = ResourceStatus.summary()
        tablesLabel.text = DataTablePack.status().summary
    }

    @objc private func pickResources() {
        pickerPurpose = .resources
        presentPicker(types: [.folder])
    }

    @objc private func pickTables() {
        pickerPurpose = .tables
        presentPicker(types: [.folder, .zip])
    }

    private func presentPicker(types: [UTType]) {
        // System-native picker (SwiftUI importer reported dead on
        // sideloaded apps).
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: types)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    @objc private func startDownload() {
        guard !downloading else { return }
        if ResourceDownloader.configuredClientID == nil {
            let alert = UIAlertController(
                title: "微软应用 ID",
                message: "正版验证需要 LEC 的微软应用（client）ID，填一次即可。",
                preferredStyle: .alert)
            alert.addTextField { $0.placeholder = "client ID" }
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "保存并继续", style: .default) {
                [weak self] _ in
                if let text = alert.textFields?.first?.text, !text.isEmpty {
                    ResourceDownloader.saveClientID(text)
                    self?.runDownload()
                }
            })
            present(alert, animated: true)
            return
        }
        runDownload()
    }

    private func runDownload() {
        downloading = true
        downloadLabel.isHidden = false
        downloadBar.isHidden = false
        downloadLabel.text = "准备正版验证…"
        Task { [weak self] in
            do {
                try await ResourceDownloader.downloadTitleResources(
                    onDeviceCode: { code, uri in
                        DispatchQueue.main.async {
                            UIPasteboard.general.string = code
                            self?.downloadLabel.text =
                                "在浏览器打开 \(uri) 输入代码 \(code)"
                                + "（已复制），登录你的微软正版账号"
                            if let url = URL(string: uri) {
                                UIApplication.shared.open(url)
                            }
                        }
                    },
                    onProgress: { progress in
                        DispatchQueue.main.async {
                            self?.downloadLabel.text = progress.stage
                            if progress.fraction >= 0 {
                                self?.downloadBar.setProgress(
                                    Float(progress.fraction), animated: true)
                            }
                        }
                    })
                await MainActor.run {
                    self?.downloading = false
                    self?.downloadLabel.text = "下载组装完成，重启 App 后进入游戏。"
                    self?.refresh()
                }
            } catch {
                await MainActor.run {
                    self?.downloading = false
                    self?.downloadLabel.text =
                        "下载未完成：\(error.localizedDescription)"
                        + "（可重试，断点续传）"
                }
            }
        }
    }
}

extension VersionPageViewController: UIDocumentPickerDelegate {
    func documentPicker(
        _ controller: UIDocumentPickerViewController,
        didPickDocumentsAt urls: [URL]
    ) {
        guard let url = urls.first else { return }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        switch pickerPurpose {
        case .resources:
            if let data = try? url.bookmarkData(
                options: [], includingResourceValuesForKeys: nil,
                relativeTo: nil) {
                UserDefaults.standard.set(
                    data, forKey: ResourceStatus.bookmarkKey)
            }
            refresh()
        case .tables:
            do {
                let result = try DataTablePack.importPack(from: url)
                refresh()
                showMessage("导入完成", result.summary)
            } catch {
                showMessage("导入失败", error.localizedDescription)
            }
        }
    }
}

// MARK: - 世界

final class WorldsPageViewController: LauncherPageViewController {
    private let listCard = UIStackView()
    private var worlds: [WorldsStore.World] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        let card = addCard(title: "世界存档")
        listCard.axis = .vertical
        listCard.spacing = 10
        card.addArrangedSubview(listCard)
        let importButton = LECTheme.button("导入世界文件夹", filled: true)
        importButton.addTarget(
            self, action: #selector(importWorld), for: .touchUpInside)
        card.addArrangedSubview(importButton)
        card.addArrangedSubview(LECTheme.label(
            "存档管理已接通（导入/删除/大小）；点进世界游玩还没接通，"
                + "等数据表与完整启动接好后开放。",
            size: 13, color: LECTheme.secondary))
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
    }

    private func refresh() {
        worlds = WorldsStore.list()
        for view in listCard.arrangedSubviews {
            listCard.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if worlds.isEmpty {
            listCard.addArrangedSubview(LECTheme.label(
                "暂无存档。可以导入电脑上已有的世界文件夹（含 level.dat）。",
                size: 15, color: LECTheme.secondary))
            return
        }
        for (index, world) in worlds.enumerated() {
            let row = UIStackView(arrangedSubviews: [
                LECTheme.label(world.summary, size: 15),
            ])
            row.axis = .horizontal
            row.spacing = 10
            let delete = UIButton(type: .system)
            delete.setTitle("删除", for: .normal)
            delete.setTitleColor(
                UIColor(red: 0.95, green: 0.45, blue: 0.45, alpha: 1),
                for: .normal)
            delete.tag = index
            delete.addTarget(
                self, action: #selector(deleteWorld(_:)),
                for: .touchUpInside)
            row.addArrangedSubview(delete)
            listCard.addArrangedSubview(row)
        }
    }

    @objc private func importWorld() {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.folder])
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    @objc private func deleteWorld(_ sender: UIButton) {
        guard worlds.indices.contains(sender.tag) else { return }
        let world = worlds[sender.tag]
        let alert = UIAlertController(
            title: "删除世界「\(world.name)」？",
            message: "存档文件会从本机删掉，不能恢复。",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) {
            [weak self] _ in
            try? FileManager.default.removeItem(at: world.url)
            self?.refresh()
        })
        present(alert, animated: true)
    }
}

extension WorldsPageViewController: UIDocumentPickerDelegate {
    func documentPicker(
        _ controller: UIDocumentPickerViewController,
        didPickDocumentsAt urls: [URL]
    ) {
        guard let url = urls.first else { return }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let name = try WorldsStore.importWorld(from: url)
            refresh()
            showMessage("导入完成", "世界「\(name)」已导入。")
        } catch {
            showMessage("导入失败", error.localizedDescription)
        }
    }
}

// MARK: - 设置 / 日志 / 关于

final class SettingsPageViewController: LauncherPageViewController {
    private var settings = LECSettings.load()
    private let qualityControl = UISegmentedControl(
        items: ["低画质", "中画质", "高画质"])
    private let fpsControl = UISegmentedControl(items: ["30", "60", "120"])
    private let distanceSlider = UISlider()
    private let distanceLabel = LECTheme.label("", size: 15)
    private let sensitivitySlider = UISlider()
    private let sensitivityLabel = LECTheme.label("", size: 15)
    private let opacitySlider = UISlider()
    private let opacityLabel = LECTheme.label("", size: 15)
    private let memorySlider = UISlider()
    private let memoryLabel = LECTheme.label("", size: 15)
    private let touchSwitch = UISwitch()
    private let logView = UITextView()

    override func viewDidLoad() {
        super.viewDidLoad()
        let graphics = addCard(title: "画质")
        styleSegmented(qualityControl)
        qualityControl.addTarget(
            self, action: #selector(changed), for: .valueChanged)
        graphics.addArrangedSubview(qualityControl)
        graphics.addArrangedSubview(distanceLabel)
        styleSlider(distanceSlider, min: 4, max: 16)
        graphics.addArrangedSubview(distanceSlider)
        graphics.addArrangedSubview(
            LECTheme.label("帧率上限", size: 15))
        styleSegmented(fpsControl)
        fpsControl.addTarget(
            self, action: #selector(changed), for: .valueChanged)
        graphics.addArrangedSubview(fpsControl)

        let touch = addCard(title: "触控")
        let touchRow = UIStackView(arrangedSubviews: [
            LECTheme.label("显示触控按钮", size: 15), touchSwitch,
        ])
        touchRow.axis = .horizontal
        touchRow.distribution = .equalSpacing
        touchSwitch.onTintColor = LECTheme.wine
        touchSwitch.addTarget(
            self, action: #selector(changed), for: .valueChanged)
        touch.addArrangedSubview(touchRow)
        touch.addArrangedSubview(sensitivityLabel)
        styleSlider(sensitivitySlider, min: 0.3, max: 2.5)
        touch.addArrangedSubview(sensitivitySlider)
        touch.addArrangedSubview(opacityLabel)
        styleSlider(opacitySlider, min: 0.2, max: 1.0)
        touch.addArrangedSubview(opacitySlider)

        let memory = addCard(title: "内存")
        memory.addArrangedSubview(memoryLabel)
        styleSlider(memorySlider, min: 1024, max: 6144)
        memory.addArrangedSubview(memorySlider)
        memory.addArrangedSubview(LECTheme.label(
            "以上设置会保存在本机；引擎还没读取它们，"
                + "进世界版本接通后生效。现在调了不会假装有效。",
            size: 13, color: LECTheme.secondary))

        let log = addCard(title: "启动日志")
        logView.isEditable = false
        logView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        logView.textColor = LECTheme.secondary
        logView.backgroundColor = UIColor(white: 0.06, alpha: 1)
        logView.layer.cornerRadius = 10
        logView.heightAnchor.constraint(equalToConstant: 160).isActive = true
        log.addArrangedSubview(logView)
        let exportLog = LECTheme.button("导出日志", filled: true)
        exportLog.addTarget(
            self, action: #selector(exportLog), for: .touchUpInside)
        log.addArrangedSubview(exportLog)
        let copyLog = LECTheme.button("复制日志")
        copyLog.addTarget(
            self, action: #selector(copyLog), for: .touchUpInside)
        log.addArrangedSubview(copyLog)

        let about = addCard(title: "关于")
        let appVersion = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "0.1.0"
        about.addArrangedSubview(LECTheme.label(
            "LEC 启动器 \(appVersion)\n"
                + "自写 iOS 产品层 + Horizon 引擎核心移植（基线 654c3bc）\n"
                + "启动器竖屏，进游戏横屏；不打算上架任何平台\n"
                + "下载游戏文件需正版验证；离线账号免登录游玩\n"
                + "App 与仓库不内置游戏文件、数据表或皮肤素材",
            size: 14, color: LECTheme.secondary))
        refreshControls()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        settings = LECSettings.load()
        refreshControls()
        logView.text = Self.logTail()
    }

    private func styleSegmented(_ control: UISegmentedControl) {
        control.selectedSegmentTintColor = LECTheme.wine
        control.setTitleTextAttributes(
            [.foregroundColor: UIColor.white], for: .selected)
        control.setTitleTextAttributes(
            [.foregroundColor: LECTheme.secondary], for: .normal)
    }

    private func styleSlider(_ slider: UISlider, min: Float, max: Float) {
        slider.minimumValue = min
        slider.maximumValue = max
        slider.minimumTrackTintColor = LECTheme.gold
        slider.maximumTrackTintColor = UIColor(white: 0.3, alpha: 1)
        slider.addTarget(
            self, action: #selector(changed), for: .valueChanged)
    }

    private func refreshControls() {
        qualityControl.selectedSegmentIndex = settings.quality
        fpsControl.selectedSegmentIndex =
            [30, 60, 120].firstIndex(of: settings.fpsCap) ?? 1
        distanceSlider.value = Float(settings.renderDistance)
        sensitivitySlider.value = Float(settings.touchSensitivity)
        opacitySlider.value = Float(settings.touchOpacity)
        memorySlider.value = Float(settings.memoryLimitMB)
        touchSwitch.isOn = settings.showTouchControls
        refreshLabels()
    }

    private func refreshLabels() {
        distanceLabel.text = "渲染距离：\(settings.renderDistance) 区块"
        sensitivityLabel.text = String(
            format: "触控灵敏度：%.1f", settings.touchSensitivity)
        opacityLabel.text = String(
            format: "触控按钮不透明度：%.0f%%", settings.touchOpacity * 100)
        memoryLabel.text = "内存上限：\(settings.memoryLimitMB) MB"
    }

    @objc private func changed() {
        settings.quality = qualityControl.selectedSegmentIndex
        settings.fpsCap = [30, 60, 120][fpsControl.selectedSegmentIndex]
        settings.renderDistance = Int(distanceSlider.value.rounded())
        settings.touchSensitivity = Double(sensitivitySlider.value)
        settings.touchOpacity = Double(opacitySlider.value)
        settings.memoryLimitMB =
            Int((memorySlider.value / 256).rounded()) * 256
        settings.showTouchControls = touchSwitch.isOn
        settings.save()
        refreshLabels()
    }

    static func logURL() -> URL {
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("home/lec-boot.log")
    }

    static func logTail() -> String {
        guard let text = try? String(
            contentsOf: logURL(), encoding: .utf8), !text.isEmpty
        else { return "（暂无日志）" }
        return text.split(separator: "\n").suffix(80)
            .joined(separator: "\n")
    }

    @objc private func exportLog() {
        let url = Self.logURL()
        guard FileManager.default.fileExists(atPath: url.path) else {
            showMessage("暂无日志", "启动日志还没生成。")
            return
        }
        let share = UIActivityViewController(
            activityItems: [url], applicationActivities: nil)
        present(share, animated: true)
    }

    @objc private func copyLog() {
        UIPasteboard.general.string = Self.logTail()
        showMessage("已复制", "最近的启动日志已复制到剪贴板。")
    }
}
