import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 账号 / 版本 / 世界 / 设置 pages of the LEC shell, SwiftUI.
/// Self-written, house style (deep black, wine red, gold). Anything
/// not yet wired to the engine is labelled as such on the page.
/// File picking goes through the system-native document picker
/// (NativeDocumentPicker), never SwiftUI's file importer.

// MARK: - 账号

@MainActor
final class AccountModel: ObservableObject {
    @Published var profile = OfflineProfile.loadOrCreate()
    @Published var alert: LECAlert?
    @Published var renaming = false
    @Published var draftName = ""

    var genuineText: String {
        let clientID = ResourceDownloader.configuredClientID != nil
        let loggedIn = ResourceDownloader.hasStoredLogin
        return "微软应用 ID：\(clientID ? "已配置" : "未配置（版本页下载时填，输错可重新输入）")\n"
            + "正版登录：\(loggedIn ? "本机存有登录令牌（下载时仍会复验所有权）" : "未登录")"
    }

    func refresh() { profile = OfflineProfile.loadOrCreate() }

    func setSlim(_ slim: Bool) {
        profile.slim = slim
        profile.skin = slim ? "placeholder-slim" : "placeholder-classic"
        profile.save()
    }

    func beginRename() {
        draftName = profile.name
        renaming = true
    }

    func commitRename() {
        let text = draftName.trimmingCharacters(in: .whitespaces)
        guard OfflineProfile.isValidName(text) else {
            alert = LECAlert(
                title: "名字不合规",
                message: "需要 3-16 位字母、数字或下划线。")
            return
        }
        profile.name = text
        profile.save()
    }

    func logout() {
        ResourceDownloader.clearStoredLogin()
        objectWillChange.send()
        alert = LECAlert(
            title: "已退出",
            message: "本机正版登录令牌已清除。离线账号不受影响。")
    }
}

struct AccountPageView: View {
    @Binding var selection: Int
    @StateObject private var model = AccountModel()

    var body: some View {
        LECPage {
            LECCard(title: "离线账号（免登录游玩）") {
                Text(String(model.profile.name.prefix(1)).uppercased())
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(LECStyle.gold)
                    .frame(maxWidth: .infinity)
                    .frame(height: 96)
                    .background(LECStyle.wine)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20)
                            .stroke(LECStyle.gold, lineWidth: 1))
                Text(model.profile.summary
                    + "\n本地 UUID（展示用，引擎按名字派生）：\(model.profile.uuid)")
                    .font(.system(size: 15))
                LECButton(title: "改名字") { model.beginRename() }
                Toggle("纤细体型", isOn: Binding(
                    get: { model.profile.slim },
                    set: { model.setSlim($0) }))
                    .tint(LECStyle.wine)
                Picker("皮肤", selection: Binding(
                    get: { model.profile.slim ? 1 : 0 },
                    set: { model.setSlim($0 == 1) })) {
                    Text("经典占位皮肤").tag(0)
                    Text("纤细占位皮肤").tag(1)
                }
                .pickerStyle(.segmented)
                LECNote(
                    "名字与体型已接通：重启后引擎以这个离线名字进世界，"
                        + "默认皮肤按经典/纤细体型选。自定义皮肤文件还没接通，"
                        + "皮肤仍是占位样式。改名会换引擎派生的离线 UUID，"
                        + "世界里的玩家数据随之换一份（本地 UUID 只是展示，"
                        + "引擎不读它）。")
            }

            LECCard(title: "正版账号（下载验证用）") {
                Text(model.genuineText).font(.system(size: 15))
                LECNote(
                    "游玩可以用离线账号；但下载游戏文件前必须先登录微软账号"
                        + "验证正版所有权，验证后走国内源下载。")
                LECButton(title: "去版本页登录并下载", filled: true) {
                    selection = 2
                }
                LECButton(title: "退出正版登录（清本机令牌）") {
                    model.logout()
                }
            }
        }
        .onAppear { model.refresh() }
        .lecAlert($model.alert)
        .alert("离线账号名字", isPresented: $model.renaming) {
            TextField("名字", text: $model.draftName)
            Button("取消", role: .cancel) {}
            Button("保存") { model.commitRename() }
        } message: {
            Text("3-16 位字母、数字或下划线。只在本机用，不占服务器名字。"
                + "注意：改名会换离线 UUID，世界玩家数据会换一份。重启生效。")
        }
    }
}

// MARK: - 版本与资源

enum VersionPickerPurpose: String, Identifiable {
    case resources, tables, ownJar, ownIndex
    var id: String { rawValue }

    var types: [UTType] {
        switch self {
        case .resources: return [.folder]
        case .tables: return [.folder, .zip]
        case .ownJar:
            return [UTType(filenameExtension: "jar") ?? .data]
        case .ownIndex: return [.json]
        }
    }
}

@MainActor
final class VersionModel: ObservableObject {
    @Published var resourceText = ""
    @Published var tablesText = ""
    @Published var assemblyText = ""
    @Published var downloadText: String?
    @Published var downloadFraction: Double?
    @Published var assemblyFraction: Double?
    @Published var alert: LECAlert?
    @Published var picker: VersionPickerPurpose?
    @Published var askingClientID = false
    @Published var draftClientID = ""
    @Published var downloading = false
    @Published var downloadFailed = false
    private var downloadTask: Task<Void, Never>?
    private var assembling = false

    func refresh() {
        resourceText = ResourceStatus.summary()
        tablesText = DataTablePack.status().summary
        if !assembling {
            assemblyText = ResourceAssembly.status().summary
        }
    }

    func picked(_ purpose: VersionPickerPurpose, url: URL) {
        picker = nil
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        switch purpose {
        case .resources:
            if let data = try? url.bookmarkData(
                options: [], includingResourceValuesForKeys: nil,
                relativeTo: nil) {
                UserDefaults.standard.set(
                    data, forKey: ResourceStatus.bookmarkKey)
            }
            refresh()
            alert = LECAlert(
                title: "已选择资源文件夹",
                message: LaunchPlan.current().summary + "。重启 App 生效。")
        case .ownJar:
            do {
                let summary = try ResourceDownloader
                    .importOwnClientJar(from: url)
                refresh()
                alert = LECAlert(title: "导入完成", message: summary)
            } catch {
                alert = LECAlert(
                    title: "导入失败", message: error.localizedDescription)
            }
        case .ownIndex:
            do {
                let summary = try ResourceDownloader
                    .importOwnAssetIndex(from: url)
                refresh()
                alert = LECAlert(title: "导入完成", message: summary)
            } catch {
                alert = LECAlert(
                    title: "导入失败", message: error.localizedDescription)
            }
        case .tables:
            do {
                let result = try DataTablePack.importPack(from: url)
                refresh()
                alert = LECAlert(title: "导入完成", message: result.summary)
            } catch {
                alert = LECAlert(
                    title: "导入失败", message: error.localizedDescription)
            }
        }
    }

    func startDownload() {
        guard !downloading else { return }
        if ResourceDownloader.configuredClientID == nil {
            beginEditClientID()
            return
        }
        runDownload()
    }

    /// Re-enter the Microsoft app (client) ID at any time. A wrong
    /// ID used to be saved once and then reused forever, so every
    /// later download failed with no way to correct it.
    func beginEditClientID() {
        guard !downloading else { return }
        draftClientID = ResourceDownloader.configuredClientID ?? ""
        askingClientID = true
    }

    func commitClientID() {
        let text = draftClientID.trimmingCharacters(
            in: .whitespacesAndNewlines.union(
                CharacterSet(charactersIn: "{}")))
        guard UUID(uuidString: text) != nil else {
            downloadFailed = true
            downloadText = "微软应用 ID 格式不对（应为一串带连字符的 ID），"
                + "没有保存。点下方「重新输入微软应用 ID」再填一次。"
            return
        }
        ResourceDownloader.saveClientID(text)
        // A token issued under the old (possibly wrong) ID or for
        // the wrong account must not be silently reused.
        ResourceDownloader.clearStoredLogin()
        runDownload()
    }

    func clearSavedClientID() {
        ResourceDownloader.clearSavedClientID()
        ResourceDownloader.clearStoredLogin()
        draftClientID = ""
        downloadFailed = true
        downloadText = "已清除保存的微软应用 ID 与登录状态，"
            + "点「正版登录并下载」重新输入。"
    }

    /// Forget the stored genuine login and sign in again (e.g.
    /// the wrong Microsoft account was used last time).
    func relogin() {
        guard !downloading else { return }
        ResourceDownloader.clearStoredLogin()
        startDownload()
    }

    func cancelDownload() {
        downloadTask?.cancel()
    }

    private func runDownload() {
        downloading = true
        downloadFailed = false
        downloadText = "准备正版验证…"
        downloadFraction = nil
        downloadTask = Task {
            do {
                try await ResourceDownloader.downloadTitleResources(
                    onDeviceCode: { [weak self] code, uri in
                        DispatchQueue.main.async {
                            UIPasteboard.general.string = code
                            self?.downloadText =
                                "在浏览器打开 \(uri) 输入代码 \(code)"
                                + "（已复制），登录你的微软正版账号"
                            if let url = URL(string: uri) {
                                UIApplication.shared.open(url)
                            }
                        }
                    },
                    onProgress: { [weak self] progress in
                        DispatchQueue.main.async {
                            self?.downloadText = progress.stage
                            if progress.fraction >= 0 {
                                self?.downloadFraction = progress.fraction
                            }
                        }
                    })
                downloading = false
                downloadFraction = nil
                downloadFailed = false
                downloadText =
                    "下载完成，jar/索引已保留。重启 App 后真标题；"
                    + "导入表包后可在下方组装完整资源。"
                refresh()
            } catch is CancellationError {
                downloading = false
                downloadFraction = nil
                downloadFailed = true
                downloadText = "已取消登录/下载。可重新输入微软应用 ID，"
                    + "或清除登录后换账号重新登录。"
            } catch {
                downloading = false
                downloadFraction = nil
                downloadFailed = true
                downloadText =
                    "下载未完成：\(error.localizedDescription)"
                    + "。可直接点上方按钮重试（断点续传）；输错了就点"
                    + "下方「重新输入微软应用 ID」或「清除登录并重新登录」。"
            }
        }
    }

    func startAssembly() {
        guard !assembling else { return }
        assembling = true
        assemblyFraction = 0
        assemblyText = "组装中…（数百 MB，请勿关 App）"
        Task {
            do {
                let summary = try await ResourceAssembly.assemble {
                    [weak self] fraction, message in
                    DispatchQueue.main.async {
                        if fraction >= 0 {
                            self?.assemblyFraction = fraction
                        }
                        if !message.isEmpty {
                            self?.assemblyText = "组装中：\(message)"
                        }
                    }
                }
                assembling = false
                assemblyFraction = nil
                assemblyText = summary
                refresh()
            } catch {
                assembling = false
                assemblyFraction = nil
                assemblyText = "组装未完成：\(error.localizedDescription)"
            }
        }
    }
}

struct VersionPageView: View {
    @StateObject private var model = VersionModel()

    private var appVersion: String {
        Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "0.1.0"
    }

    var body: some View {
        LECPage {
            LECCard(title: "版本") {
                Text("LEC 启动器 \(appVersion)\n"
                    + "引擎核心：Horizon 基线 654c3bc（固定版）\n"
                    + LaunchPlan.current().summary)
                    .font(.system(size: 15))
            }

            LECCard(title: "游戏资源") {
                Text(model.resourceText).font(.system(size: 15))
                LECButton(
                    title: model.downloading
                        ? "登录/下载中…" : "正版登录并下载资源（国内源）",
                    filled: true) {
                    model.startDownload()
                }
                if model.downloading {
                    LECButton(title: "取消登录/下载") {
                        model.cancelDownload()
                    }
                }
                LECButton(title: "重新输入微软应用 ID") {
                    model.beginEditClientID()
                }
                if model.downloadFailed {
                    LECButton(title: "清除登录并重新登录（换账号）") {
                        model.relogin()
                    }
                }
                if let fraction = model.downloadFraction {
                    ProgressView(value: fraction).tint(LECStyle.gold)
                }
                if let text = model.downloadText {
                    LECNote(text)
                }
                LECButton(title: "选择自备资源文件夹") {
                    model.picker = .resources
                }
                LECNote(
                    "下载保留 jar/索引/资产对象作组装输入；选整棵完整资源"
                        + "文件夹可直接完整启动。下载或选文件夹后重启 App 生效"
                        + "（引擎一次进程只启动一次）。")
            }

            LECCard(title: "数据表（进世界准备）") {
                Text(model.tablesText).font(.system(size: 15))
                LECButton(title: "导入自备数据表包（zip 或文件夹）") {
                    model.picker = .tables
                }
                LECNote(
                    "表包由你在自己电脑上准备（pack-facts 打出的 zip），"
                        + "导入时会校验 21 张必需表与 SHA-256，缺表整包拒绝；"
                        + "表包与索引会保留作组装输入。"
                        + "App 与仓库都不内置游戏文件和表内容。")
            }

            LECCard(title: "组装完整资源（进世界）") {
                Text(model.assemblyText).font(.system(size: 15))
                LECButton(title: "导入自备 client jar") {
                    model.picker = .ownJar
                }
                LECButton(title: "导入自备资产索引（json）") {
                    model.picker = .ownIndex
                }
                LECButton(title: "组装完整资源根", filled: true) {
                    model.startAssembly()
                }
                if let fraction = model.assemblyFraction {
                    ProgressView(value: fraction).tint(LECStyle.gold)
                }
                LECNote(
                    "用已保留的表包 + jar/索引（正版下载保留，或上方导入"
                        + "自备文件）在设备端组装"
                        + "（上游 assemble，无 Java）。表包钉死的 jar 版本与"
                        + "已下载 jar 对不上时拒绝组装并明示。组装后重启 App"
                        + "即完整启动。声音资产未下载，组装时跳过（音频未开）。")
            }
        }
        .onAppear { model.refresh() }
        .lecAlert($model.alert)
        .sheet(item: $model.picker) { purpose in
            NativeDocumentPicker(
                types: purpose.types,
                onPick: { model.picked(purpose, url: $0) },
                onCancel: { model.picker = nil })
                .ignoresSafeArea()
        }
        .alert("微软应用 ID", isPresented: $model.askingClientID) {
            TextField("client ID", text: $model.draftClientID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("取消", role: .cancel) {}
            Button("清除已保存的 ID", role: .destructive) {
                model.clearSavedClientID()
            }
            Button("保存并继续") { model.commitClientID() }
        } message: {
            Text("正版验证需要 LEC 的微软应用（client）ID。"
                + "输错了随时可在这里重新输入；保存后会清除旧登录，"
                + "重新登录验证。")
        }
    }
}

// MARK: - 世界

@MainActor
final class WorldsModel: ObservableObject {
    @Published var worlds: [WorldsStore.World] = []
    @Published var alert: LECAlert?
    @Published var picking = false
    @Published var pendingDelete: WorldsStore.World?

    func refresh() { worlds = WorldsStore.list() }

    func picked(url: URL) {
        picking = false
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let name = try WorldsStore.importWorld(from: url)
            refresh()
            alert = LECAlert(
                title: "导入完成", message: "世界「\(name)」已导入。")
        } catch {
            alert = LECAlert(
                title: "导入失败", message: error.localizedDescription)
        }
    }

    func deletePending() {
        guard let world = pendingDelete else { return }
        pendingDelete = nil
        try? FileManager.default.removeItem(at: world.url)
        refresh()
    }
}

struct WorldsPageView: View {
    @StateObject private var model = WorldsModel()

    var body: some View {
        LECPage {
            LECCard(title: "世界存档") {
                if model.worlds.isEmpty {
                    Text("暂无存档。可以导入电脑上已有的世界文件夹（含 level.dat）。")
                        .font(.system(size: 15))
                        .foregroundStyle(LECStyle.secondary)
                } else {
                    ForEach(model.worlds, id: \.url) { world in
                        HStack(spacing: 10) {
                            Text(world.summary)
                                .font(.system(size: 15))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("删除") { model.pendingDelete = world }
                                .foregroundStyle(
                                    Color(red: 0.95, green: 0.45, blue: 0.45))
                        }
                    }
                }
                LECButton(title: "导入世界文件夹", filled: true) {
                    model.picking = true
                }
                LECNote(
                    "存档管理已接通（导入/删除/大小）。完整启动后在标题"
                        + "菜单里选存档进世界；从这里点行直达游玩还没接通。")
            }
        }
        .onAppear { model.refresh() }
        .lecAlert($model.alert)
        .sheet(isPresented: $model.picking) {
            NativeDocumentPicker(
                types: [.folder],
                onPick: { model.picked(url: $0) },
                onCancel: { model.picking = false })
                .ignoresSafeArea()
        }
        .alert(
            "删除世界「\(model.pendingDelete?.name ?? "")」？",
            isPresented: Binding(
                get: { model.pendingDelete != nil },
                set: { if !$0 { model.pendingDelete = nil } })
        ) {
            Button("取消", role: .cancel) { model.pendingDelete = nil }
            Button("删除", role: .destructive) { model.deletePending() }
        } message: {
            Text("存档文件会从本机删掉，不能恢复。")
        }
    }
}

// MARK: - 设置 / 日志 / 关于

@MainActor
final class SettingsModel: ObservableObject {
    @Published var settings = LECSettings.load() {
        didSet { settings.save() }
    }
    @Published var logText = ""
    @Published var alert: LECAlert?
    @Published var sharingLog = false

    func refresh() {
        settings = LECSettings.load()
        logText = Self.logTail()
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

    func exportLog() {
        guard FileManager.default.fileExists(atPath: Self.logURL().path)
        else {
            alert = LECAlert(title: "暂无日志", message: "启动日志还没生成。")
            return
        }
        sharingLog = true
    }

    func copyLog() {
        UIPasteboard.general.string = Self.logTail()
        alert = LECAlert(
            title: "已复制", message: "最近的启动日志已复制到剪贴板。")
    }
}

struct SettingsPageView: View {
    @StateObject private var model = SettingsModel()

    private var appVersion: String {
        Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "0.1.0"
    }

    var body: some View {
        LECPage {
            LECCard(title: "画质") {
                Picker("画质", selection: $model.settings.quality) {
                    Text("低画质").tag(0)
                    Text("中画质").tag(1)
                    Text("高画质").tag(2)
                }
                .pickerStyle(.segmented)
                Text("渲染距离：\(model.settings.renderDistance) 区块")
                    .font(.system(size: 15))
                Slider(
                    value: Binding(
                        get: { Double(model.settings.renderDistance) },
                        set: { model.settings.renderDistance = Int($0.rounded()) }),
                    in: 4...16)
                    .tint(LECStyle.gold)
                Text("帧率上限").font(.system(size: 15))
                Picker("帧率上限", selection: $model.settings.fpsCap) {
                    Text("30").tag(30)
                    Text("60").tag(60)
                    Text("120").tag(120)
                }
                .pickerStyle(.segmented)
            }

            LECCard(title: "触控") {
                Toggle("显示触控按钮", isOn: $model.settings.showTouchControls)
                    .tint(LECStyle.wine)
                Text(String(
                    format: "触控灵敏度：%.1f",
                    model.settings.touchSensitivity))
                    .font(.system(size: 15))
                Slider(
                    value: $model.settings.touchSensitivity, in: 0.3...2.5)
                    .tint(LECStyle.gold)
                Text(String(
                    format: "触控按钮不透明度：%.0f%%",
                    model.settings.touchOpacity * 100))
                    .font(.system(size: 15))
                Slider(value: $model.settings.touchOpacity, in: 0.2...1.0)
                    .tint(LECStyle.gold)
            }

            LECCard(title: "内存") {
                Text("内存上限：\(model.settings.memoryLimitMB) MB"
                    + "（建议渲染距离 "
                    + "\(model.settings.recommendedRenderDistance) 区块）")
                    .font(.system(size: 15))
                Slider(
                    value: Binding(
                        get: { Double(model.settings.memoryLimitMB) },
                        set: {
                            model.settings.memoryLimitMB =
                                Int(($0 / 256).rounded()) * 256
                        }),
                    in: 1024...6144)
                    .tint(LECStyle.gold)
                LECNote(
                    "画质/渲染距离/帧率/触控已接通：重启时写入引擎的 "
                        + "options.txt 与 horizon-touch.json（单向同步，"
                        + "引擎内改这几项下次启动会被这里覆盖）。"
                        + "内存上限引擎没有对应旋钮，只作渲染距离建议，"
                        + "不会假装有效。")
            }

            LECCard(title: "启动日志") {
                ScrollView {
                    Text(model.logText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(LECStyle.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 160)
                .padding(8)
                .background(Color(white: 0.06))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                LECButton(title: "导出日志", filled: true) {
                    model.exportLog()
                }
                LECButton(title: "复制日志") { model.copyLog() }
            }

            LECCard(title: "关于") {
                Text("LEC 启动器 \(appVersion)\n"
                    + "自写 iOS 产品层 + Horizon 引擎核心移植（基线 654c3bc）\n"
                    + "启动器竖屏，进游戏横屏；不打算上架任何平台\n"
                    + "下载游戏文件需正版验证；离线账号免登录游玩\n"
                    + "App 与仓库不内置游戏文件、数据表或皮肤素材")
                    .font(.system(size: 14))
                    .foregroundStyle(LECStyle.secondary)
            }
        }
        .onAppear { model.refresh() }
        .lecAlert($model.alert)
        .sheet(isPresented: $model.sharingLog) {
            NativeShareSheet(items: [SettingsModel.logURL()])
        }
    }
}
