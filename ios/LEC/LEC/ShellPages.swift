import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 账号 / 版本 / 世界 / 设置 pages of the LEC shell, SwiftUI.
/// Self-written, house style (deep black, wine red, gold). Anything
/// not yet wired to the engine is labelled as such on the page.
/// File picking goes through the system-native document picker
/// (DocumentPickerPresenter), never SwiftUI's file importer
/// and never embedded in a SwiftUI sheet (dead when sideloaded).

// MARK: - 账号

@MainActor
final class AccountModel: ObservableObject {
    @Published var profile = OfflineProfile.loadOrCreate()
    @Published var alert: LECAlert?
    @Published var renaming = false
    @Published var draftName = ""

    var genuineText: String {
        // Borrowed idea (not code/UI): account is optional and
        // one-tap; never make the user manage app-registration
        // plumbing. Offline play is the default path.
        if ResourceDownloader.configuredClientID == nil {
            return "正版登录还没开通，不影响离线游玩。"
        }
        return ResourceDownloader.hasStoredLogin
            ? "已登录（下载时仍会复验正版所有权）"
            : "未登录"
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
                    "不用登录也能离线游玩。只有下载游戏文件时才需要登录"
                        + "微软账号验证正版，点一下弹出微软官方页面输账号密码，"
                        + "LEC 不收集密码；登录过一次以后自动复用。")
                LECButton(title: "登录微软账号（弹出官方页）", filled: true) {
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
    case resources, tables, ownJar, ownIndex, bundle
    var id: String { rawValue }

    var types: [UTType] {
        switch self {
        // Never mix .folder with file types: the picker then runs
        // in file mode, folders only navigate, and tapping 打开
        // inside a folder does nothing (delegate never called) —
        // seen on device. Folder-only is Apple's documented form
        // for directory selection; a zip inside the chosen folder
        // is still found by the bundle scan / pack import.
        case .resources: return [.folder]
        case .tables: return [.folder]
        case .ownJar:
            return [UTType(filenameExtension: "jar") ?? .data]
        case .ownIndex: return [.json]
        case .bundle: return [.folder]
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
    @Published var askingClientID = false
    @Published var draftClientID = ""
    @Published var prep = ResourceAssembly.status()
    @Published var downloading = false
    @Published var downloadFailed = false
    private var downloadTask: Task<Void, Never>?
    private var assembling = false
    @Published var scanning = false
    /// Complete root already usable next launch (picked folder,
    /// Documents copy, or assembly). Refreshed with the page so
    /// the primary button and auto-scan don't re-report missing
    /// materials that are in fact complete.
    @Published var completeRoot = false
    /// Auto-scan Documents once per launch (version page appear);
    /// manual scan is always available. Re-importing the same jar
    /// on every page visit would recopy tens of MB for nothing.
    private static var autoScanned = false

    func refresh() {
        completeRoot = !LaunchPlan.current().titleOnly
        resourceText = ResourceStatus.summary()
        tablesText = DataTablePack.status().summary
        prep = ResourceAssembly.status()
        if !assembling {
            // A complete root needs no assembly inputs; showing
            // prep.summary here told the user "还差表包/jar/索引"
            // on the same page that recognized their complete
            // folder (device 2026-12-18). Complete wins.
            assemblyText = completeRoot
                ? "已准备好：完整资源文件夹已识别，重启 App 即完整启动，可进世界。"
                : prep.summary
        }
    }

    func presentPicker(_ purpose: VersionPickerPurpose) {
        DocumentPickerPresenter.present(
            types: purpose.types,
            onPick: { [weak self] url in self?.picked(purpose, url: url) },
            onCancel: {})
    }

    func picked(_ purpose: VersionPickerPurpose, url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        switch purpose {
        case .bundle:
            let found = Self.importBundle(from: url)
            refresh()
            if found.isEmpty {
                alert = LECAlert(
                    title: "没认出材料",
                    message: "这个文件夹/压缩包里没找到数据表包、"
                        + "client jar 或资产索引。把它们放进同一个"
                        + "文件夹再选一次，或用下方高级入口逐个导入。")
            } else {
                continuePrep(imported: found)
            }
        case .resources:
            guard let data = try? url.bookmarkData(
                options: [], includingResourceValuesForKeys: nil,
                relativeTo: nil) else {
                alert = LECAlert(
                    title: "选择未保存",
                    message: "没能记住这个文件夹的访问权限，"
                        + "请重新选择一次。")
                return
            }
            UserDefaults.standard.set(
                data, forKey: ResourceStatus.bookmarkKey)
            refresh()
            alert = LECAlert(
                title: "已选择资源文件夹",
                message: "「\(url.lastPathComponent)」已保存。"
                    + LaunchPlan.current().summary + "。重启 App 生效。")
        case .ownJar:
            do {
                let summary = try ResourceDownloader
                    .importOwnClientJar(from: url)
                refresh()
                continuePrep(imported: [summary])
            } catch {
                alert = LECAlert(
                    title: "导入失败", message: error.localizedDescription)
            }
        case .ownIndex:
            do {
                let summary = try ResourceDownloader
                    .importOwnAssetIndex(from: url)
                refresh()
                continuePrep(imported: [summary])
            } catch {
                alert = LECAlert(
                    title: "导入失败", message: error.localizedDescription)
            }
        case .tables:
            do {
                let result = try DataTablePack.importPack(from: url)
                refresh()
                continuePrep(imported: [result.summary])
            } catch {
                alert = LECAlert(
                    title: "导入失败", message: error.localizedDescription)
            }
        }
    }

    /// Single entry: judge what's missing and do the next step.
    /// Primary path needs NO document picker (its 打开 button is
    /// inert on device for folders inside other apps' containers):
    /// the user copies materials into LEC's own folder in the
    /// Files app (我的 iPhone → LEC, file sharing is on) and this
    /// scans the app Documents directory recursively.
    func oneTap() {
        refresh()
        if completeRoot {
            alert = LECAlert(
                title: "已准备好",
                message: "完整资源已识别。重启 App 后完整启动，可进世界。")
        } else if prep.assembled {
            alert = LECAlert(
                title: "已准备好",
                message: "完整资源已组装。重启 App 后完整启动，可进世界。")
        } else if prep.ready {
            startAssembly()
        } else {
            scanDocuments()
        }
    }

    var oneTapTitle: String {
        if scanning { return "正在扫描 LEC 文件夹…" }
        if completeRoot || prep.assembled {
            return "✓ 已准备好，重启 App 进世界"
        }
        if prep.ready { return "一键组装完整资源" }
        return "扫描 LEC 文件夹里的材料"
    }

    /// Scan app Documents (visible in Files as 我的 iPhone → LEC)
    /// for materials the user copied in, import everything
    /// recognized, then assemble / report what's still missing.
    /// Internal dirs (game/, home/) are excluded so retained
    /// inputs and the assembled root are never re-imported.
    func scanDocuments(auto: Bool = false) {
        guard !scanning, !assembling else { return }
        if auto {
            guard !Self.autoScanned else { return }
            Self.autoScanned = true
            refresh()
            // Already complete (incl. Documents root detected at
            // launch): never re-scan or re-alert "还差…" on appear.
            if completeRoot || prep.assembled || prep.ready { return }
        }
        scanning = true
        assemblyText = "正在扫描 LEC 文件夹里的材料…"
        Task {
            // Detached inner task captures nothing; outer task
            // inherits the main actor for UI updates.
            let found = await Task.detached(priority: .userInitiated) {
                Self.scanDocumentsForMaterials()
            }.value
            scanning = false
            refresh()
            if found.isEmpty {
                if !auto {
                    alert = LECAlert(
                        title: "LEC 文件夹里没认出材料",
                        message: "打开「文件」App → 我的 iPhone → LEC，"
                            + "把材料文件夹（数据表包、client jar、"
                            + "资产索引，或整棵完整资源文件夹）"
                            + "拷进去，再回来点「扫描 LEC 文件夹"
                            + "里的材料」。不用点选择器的「打开」。")
                } else {
                    assemblyText = prep.summary
                }
            } else {
                continuePrep(imported: found, chainPicker: false)
            }
        }
    }

    nonisolated private static func scanDocumentsForMaterials() -> [String] {
        let fm = FileManager.default
        let documents = fm.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        // Complete root first, via the exact finder + depth the
        // launch plan uses: whatever this recognizes, launch
        // will use. (They diverged before: scan saw
        // wrapper/26.3, launch did not.)
        if let (root, _) = PreparedRoot.findComplete(
            under: documents, maxDepth: PreparedRoot.searchDepth,
            excludeTopLevel: ["game", "home"]) {
            if let data = try? root.bookmarkData(
                options: [], includingResourceValuesForKeys: nil,
                relativeTo: nil) {
                UserDefaults.standard.set(
                    data, forKey: ResourceStatus.bookmarkKey)
            }
            return ["已识别完整资源文件夹「"
                + root.lastPathComponent
                + "」，重启 App 即完整启动"]
        }
        // Materials may sit directly in Documents.
        var found = importBundle(from: documents, shallowOnly: true)
        if found.contains(where: { $0.hasPrefix("已识别完整") }) {
            return found
        }
        let children = (try? fm.contentsOfDirectory(
            at: documents, includingPropertiesForKeys: [.isDirectoryKey],
            options: [])) ?? []
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            // Internal state, not user-copied materials.
            if child.lastPathComponent == "game"
                || child.lastPathComponent == "home" { continue }
            found += importBundle(
                from: child,
                searchDepth: PreparedRoot.searchDepth - 1)
            // Complete root found: nothing else needed.
            if found.contains(where: { $0.hasPrefix("已识别完整") }) {
                return found
            }
        }
        return found
    }

    /// After any import/download: assemble automatically when
    /// complete; otherwise guide straight to the next missing
    /// file picker so the user never hunts for buttons.
    func continuePrep(imported: [String], chainPicker: Bool = true) {
        refresh()
        // A complete root (picked or scanned in Documents) needs
        // no assembly even though prep.assembled (on-device
        // assembly output) is still false. The imported-message
        // check is belt-and-braces: recognition and launch now
        // share one finder, but never again tell the user
        // "还差数据表包" in the same breath as "已识别完整".
        if !LaunchPlan.current().titleOnly
            || imported.contains(where: {
                $0.hasPrefix("已识别完整")
            }) {
            alert = LECAlert(
                title: "已准备好",
                message: imported.joined(separator: "\n")
                    + "\n重启 App 后完整启动，可进世界。")
            return
        }
        if prep.assembled {
            alert = LECAlert(
                title: "已准备好",
                message: imported.joined(separator: "\n")
                    + "\n重启 App 后完整启动，可进世界。")
            return
        }
        if prep.ready {
            assemblyText = "材料齐全，自动组装中…"
            startAssembly()
            return
        }
        let next: VersionPickerPurpose = !prep.hasPack
            ? .tables : (!prep.hasJar ? .ownJar : .ownIndex)
        let need = !prep.hasPack ? "数据表包（zip 或文件夹）"
            : (!prep.hasJar ? "client jar" : "资产索引 json")
        if chainPicker {
            assemblyText = imported.joined(separator: "；")
                + "。还差\(need)，接着选它；材料齐了会自动组装。"
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 0.8) { [weak self] in
                self?.presentPicker(next)
            }
        } else {
            // Scan path: never bounce into the picker. Tell the
            // user exactly what to copy into the LEC folder.
            assemblyText = imported.joined(separator: "；")
                + "。还差\(need)。"
            alert = LECAlert(
                title: "还差\(need)",
                message: imported.joined(separator: "\n")
                    + "\n把\(need)拷进「文件」App → 我的 iPhone → LEC，"
                    + "再点「扫描 LEC 文件夹里的材料」，"
                    + "齐了会自动组装。")
        }
    }

    /// Scan one folder/zip and import every recognized material
    /// inside: complete root, table pack, jar, index. Static +
    /// nonisolated so the Documents scan can run off the main
    /// actor (jar copy / pack validation must not freeze the UI).
    /// `shallowOnly` checks just this level (Documents itself,
    /// whose internal game/ + home/ subtrees must not be walked).
    nonisolated private static func importBundle(
        from url: URL, shallowOnly: Bool = false,
        searchDepth: Int = PreparedRoot.searchDepth
    ) -> [String] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return []
        }
        if !isDir.boolValue {
            if let result = try? DataTablePack.importPack(from: url) {
                return [result.summary]
            }
            return []
        }
        // A complete prepared root needs no assembly at all.
        // Same shared finder as launch (this folder, a nested
        // resources/, or wrappers above the root).
        if let (candidate, _) = PreparedRoot.findComplete(
            under: url, maxDepth: searchDepth,
            excludeTopLevel: ["game", "home"]) {
            // Bookmark is best-effort only: a complete root inside
            // Documents is re-detected by LaunchPlan at every
            // launch, so recognition must not hinge on saving or
            // later resolving this bookmark.
            if let data = try? candidate.bookmarkData(
                options: [], includingResourceValuesForKeys: nil,
                relativeTo: nil) {
                UserDefaults.standard.set(
                    data, forKey: ResourceStatus.bookmarkKey)
            }
            return ["已识别完整资源文件夹「"
                + candidate.lastPathComponent
                + "」，重启 App 即完整启动"]
        }
        if shallowOnly {
            // Only loose material files at this level; subfolders
            // are scanned as their own entries by the caller.
            let loose = (try? fm.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.fileSizeKey],
                options: []))?
                .filter { !$0.hasDirectoryPath } ?? []
            return importMaterials(fromFiles: loose)
        }
        var files: [URL] = []
        if let walker = fm.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey],
            options: []) {
            for case let file as URL in walker {
                if file.lastPathComponent == ".git"
                    || file.lastPathComponent == ".svn" {
                    walker.skipDescendants()
                    continue
                }
                files.append(file)
                if files.count >= 6000 { break }
            }
        }
        return importMaterials(fromFiles: files)
    }

    /// Import table pack / largest jar / asset index from a flat
    /// file list (recursive walk or one shallow level).
    nonisolated private static func importMaterials(
        fromFiles files: [URL]
    ) -> [String] {
        var found: [String] = []
        // Table pack: folder holding horizon-facts.json, else zip.
        if let facts = files.first(where: {
            $0.lastPathComponent == "horizon-facts.json" }),
           let result = try? DataTablePack.importPack(
               from: facts.deletingLastPathComponent()) {
            found.append(result.summary)
        } else {
            for zip in files where zip.pathExtension.lowercased() == "zip" {
                if let result = try? DataTablePack.importPack(from: zip) {
                    found.append(result.summary)
                    break
                }
            }
        }
        // Largest jar wins (the client jar dwarfs library jars).
        let jars = files.filter {
            $0.pathExtension.lowercased() == "jar"
        }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.fileSizeKey]))?
                .fileSize ?? 0
            let b = (try? $1.resourceValues(forKeys: [.fileSizeKey]))?
                .fileSize ?? 0
            return a > b
        }
        if let jar = jars.first,
           let summary = try? ResourceDownloader
               .importOwnClientJar(from: jar) {
            found.append(summary)
        }
        for json in files where json.pathExtension.lowercased() == "json"
            && json.lastPathComponent != "horizon-facts.json" {
            if let summary = try? ResourceDownloader
                .importOwnAssetIndex(from: json) {
                found.append(summary)
                break
            }
        }
        return found
    }

    func startDownload() {
        guard !downloading else { return }
        if ResourceDownloader.configuredClientID == nil {
            // Do not bounce the user into Azure/client-ID setup:
            // that is developer plumbing, bundled once by LEC.
            // Until then, point at the path that works today.
            downloadFailed = false
            downloadText = "正版登录还没开通，先把自备材料拷进"
                + "「文件」App 的 LEC 文件夹再扫描，离线账号就能进世界。"
            return
        }
        runDownload()
    }

    var downloadTitle: String {
        if downloading { return "登录/下载中…" }
        return ResourceDownloader.hasStoredLogin
            ? "下载资源（已登录，国内源）"
            : "登录微软账号（弹出官方页）"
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
        downloadText = "已清除高级设置里的应用 ID 与登录状态。"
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
        downloadText = "准备正版验证：即将弹出微软官方登录页，输入账号和密码…"
        downloadFraction = nil
        downloadTask = Task {
            do {
                try await ResourceDownloader.downloadTitleResources(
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
                downloadText = "下载完成，jar/索引已保留。"
                refresh()
                continuePrep(imported: ["正版下载完成"])
            } catch is CancellationError {
                downloading = false
                downloadFraction = nil
                downloadFailed = true
                downloadText = "已取消。可直接重试，或清除登录后换账号。"
            } catch {
                downloading = false
                downloadFraction = nil
                downloadFailed = true
                downloadText =
                    "下载未完成：\(error.localizedDescription)"
                    + "。可直接点上方按钮重试（断点续传）；换账号就点"
                    + "下方「清除登录并重新登录」。"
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
                Text(LaunchPlan.diagnostics())
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }

            LECCard(title: "进世界准备") {
                Text(model.completeRoot
                    ? "✓ 完整资源文件夹已识别"
                    : model.prep.checklist)
                    .font(.system(size: 15))
                Text(model.assemblyText).font(.system(size: 15))
                LECButton(title: model.oneTapTitle, filled: true) {
                    model.oneTap()
                }
                if let fraction = model.assemblyFraction {
                    ProgressView(value: fraction).tint(LECStyle.gold)
                }
                LECButton(title: "选材料文件夹（选择器，备用）") {
                    model.presentPicker(.bundle)
                }
                LECNote(
                    "不用选择器：打开「文件」App → 我的 iPhone → LEC，"
                        + "把材料文件夹（数据表包、client jar、资产索引，"
                        + "或整棵完整资源文件夹）拷进 LEC，回来点上方"
                        + "「扫描」即可，App 自动识别导入，齐了自动组装。"
                        + "打开本页时也会自动扫描一次。")
            }

            LECCard(title: "游戏资源") {
                Text(model.resourceText).font(.system(size: 15))
                LECButton(title: model.downloadTitle, filled: true) {
                    model.startDownload()
                }
                if model.downloading {
                    LECButton(title: "取消登录/下载") {
                        model.cancelDownload()
                    }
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
                    model.presentPicker(.resources)
                }
                LECNote(
                    "下载保留 jar/索引/资产对象作组装输入；选整棵完整资源"
                        + "文件夹可直接完整启动。下载或选文件夹后重启 App 生效"
                        + "（引擎一次进程只启动一次）。")
            }

            LECCard(title: "高级：逐个导入数据表") {
                Text(model.tablesText).font(.system(size: 15))
                LECButton(title: "导入自备数据表包（选所在文件夹）") {
                    model.presentPicker(.tables)
                }
                LECNote(
                    "表包由你在自己电脑上准备（pack-facts 打出的 zip），"
                        + "导入时会校验 21 张必需表与 SHA-256，缺表整包拒绝；"
                        + "表包与索引会保留作组装输入。"
                        + "App 与仓库都不内置游戏文件和表内容。")
            }

            LECCard(title: "高级：逐个导入并手动组装") {
                Text(model.assemblyText).font(.system(size: 15))
                LECButton(title: "导入自备 client jar") {
                    model.presentPicker(.ownJar)
                }
                LECButton(title: "导入自备资产索引（json）") {
                    model.presentPicker(.ownIndex)
                }
                LECButton(title: "组装完整资源根", filled: true) {
                    model.startAssembly()
                }
                if let fraction = model.assemblyFraction {
                    ProgressView(value: fraction).tint(LECStyle.gold)
                }
                LECButton(title: "高级：微软应用 ID（一般不用管）") {
                    model.beginEditClientID()
                }
                LECNote(
                    "用已保留的表包 + jar/索引（正版下载保留，或上方导入"
                        + "自备文件）在设备端组装"
                        + "（上游 assemble，无 Java）。表包钉死的 jar 版本与"
                        + "已下载 jar 对不上时拒绝组装并明示。组装后重启 App"
                        + "即完整启动。声音资产未下载，组装时跳过（音频未开）。")
            }
        }
        .onAppear {
            model.refresh()
            model.scanDocuments(auto: true)
        }
        .lecAlert($model.alert)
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
            Text("这是开发侧配置，普通使用不用填。保存后会清除旧登录。")
        }
    }
}

// MARK: - 世界

@MainActor
final class WorldsModel: ObservableObject {
    @Published var worlds: [WorldsStore.World] = []
    @Published var alert: LECAlert?
    @Published var pendingDelete: WorldsStore.World?

    func refresh() { worlds = WorldsStore.list() }

    func presentPicker() {
        DocumentPickerPresenter.present(
            types: [.folder],
            onPick: { [weak self] url in self?.picked(url: url) },
            onCancel: {})
    }

    func picked(url: URL) {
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
                    model.presentPicker()
                }
                LECNote(
                    "存档管理已接通（导入/删除/大小）。完整启动后在标题"
                        + "菜单里选存档进世界；从这里点行直达游玩还没接通。")
            }
        }
        .onAppear { model.refresh() }
        .lecAlert($model.alert)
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
