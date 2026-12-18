import AuthenticationServices
import Compression
import CryptoKit
import Foundation
import Security
import UIKit

/// Online resource download (LEC self-written; idea only from other
/// iOS launchers, no code copied).
///
/// Boundary, in order:
/// 1. Microsoft OAuth authorization-code + PKCE sign-in in an
///    ASWebAuthenticationSession (Microsoft's own page; the user
///    types account + password there, LEC never sees or collects
///    the password) -> Xbox Live -> XSTS ->
///    Minecraft services token -> entitlements ownership check.
///    No ownership, no download.
/// 2. Only then download from a domestic mirror (BMCLAPI): version
///    manifest, client jar, asset index and the title-screen asset
///    subset. Every file is SHA-1 verified against the manifest /
///    asset index, downloads resume with HTTP Range, and assembly
///    (unzipping `assets/` out of the client jar, laying asset
///    objects into place) is done here into the sandbox resources
///    root. No game files are bundled with the app or the repo.
/// 3. Assembly inputs are retained under
///    `Documents/game/download-inputs/` (client jar, asset index,
///    downloaded asset objects in store layout, `download-info.json`
///    with the jar SHA-256) so on-device assembly can later combine
///    them with the user's table pack into a complete root. The
///    download itself still covers only the title subset plus
///    panorama/built-in-pack objects; sound objects are not
///    downloaded (audio is off in this build) and assembly logs
///    them as skipped optionals, honestly.
///
/// The Microsoft client id must be LEC's own Azure app registration
/// (Info.plist `LECMicrosoftClientID`, or entered once in the UI and
/// kept in UserDefaults). Refresh tokens live in the Keychain only.
enum ResourceDownloader {
    struct Progress {
        var stage: String
        var fraction: Double // 0...1, -1 = indeterminate
    }

    enum DownloadError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            if case .message(let text) = self { return text }
            return nil
        }
    }

    // Domestic mirror first (user request), official-shape paths.
    private static let mirror = "https://bmclapi2.bangbang93.com"
    private static let clientIDKey = "lec.microsoftClientID"
    private static let keychainService = "app.lec.launcher.microsoft"

    static var configuredClientID: String? {
        if let saved = UserDefaults.standard.string(forKey: clientIDKey),
           !saved.isEmpty { return saved }
        if let bundled = Bundle.main.object(
            forInfoDictionaryKey: "LECMicrosoftClientID") as? String,
           !bundled.isEmpty { return bundled }
        return nil
    }

    /// Whether a Microsoft refresh token is stored (a previous
    /// genuine sign-in succeeded). Ownership is still re-verified
    /// on every download; this only drives account-page status.
    static var hasStoredLogin: Bool { keychainRead() != nil }

    static func clearStoredLogin() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: "refresh-token",
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func saveClientID(_ value: String) {
        UserDefaults.standard.set(
            value.trimmingCharacters(in: .whitespacesAndNewlines),
            forKey: clientIDKey)
    }

    /// Forget a saved client ID (e.g. it was typed wrong), so the
    /// UI asks for it again instead of failing every download.
    static func clearSavedClientID() {
        UserDefaults.standard.removeObject(forKey: clientIDKey)
    }

    /// Sandbox resources root the engine reads on next launch
    /// (main.swift falls back to it when no folder was picked).
    static func downloadedRoot() -> URL {
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent(
            "game/title-resources", isDirectory: true)
    }

    /// Retained assembly inputs (jar / index / object store).
    static func downloadInputsRoot() -> URL {
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent(
            "game/download-inputs", isDirectory: true)
    }

    struct RetainedInputs {
        var jar: URL?
        var index: URL?
        var version: String?
        var jarSHA256: String?
    }

    /// What a previous verified download retained, for assembly
    /// readiness/version wording. Falls back to the pre-retention
    /// `download-staging/` layout so an earlier download still
    /// counts (its object store is empty; optional imports skip).
    static func retainedInputs() -> RetainedInputs {
        let fm = FileManager.default
        let inputs = downloadInputsRoot()
        var result = RetainedInputs()
        if let data = try? Data(contentsOf: inputs.appendingPathComponent(
            "download-info.json")),
           let object = try? JSONSerialization.jsonObject(with: data)
            as? [String: Any] {
            result.version = object["version"] as? String
            result.jarSHA256 = object["clientSHA256"] as? String
            if let name = object["clientJar"] as? String {
                let jar = inputs.appendingPathComponent(name)
                if fm.fileExists(atPath: jar.path) { result.jar = jar }
            }
        }
        let legacy = inputs.deletingLastPathComponent()
            .appendingPathComponent("download-staging", isDirectory: true)
        for dir in [inputs, legacy] {
            if result.jar == nil,
               let children = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil),
               let jar = children
                .filter({ $0.lastPathComponent.hasPrefix("client-")
                    && $0.pathExtension == "jar" })
                .sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
                .last {
                result.jar = jar
                if result.version == nil {
                    result.version = jar.deletingPathExtension()
                        .lastPathComponent
                        .replacingOccurrences(of: "client-", with: "")
                }
            }
            if result.index == nil {
                let index = dir.appendingPathComponent("asset-index.json")
                if fm.fileExists(atPath: index.path) { result.index = index }
            }
        }
        if result.jarSHA256 == nil, let jar = result.jar {
            result.jarSHA256 = sha256Hex(ofFile: jar)
        }
        return result
    }

    // MARK: - Own-file import (no download involved)

    /// Import the user's own client jar (prepared on their computer)
    /// as an assembly input. This is the no-account path: nothing is
    /// downloaded, the file the user picked is copied into the
    /// sandbox and its SHA-256 recorded for the table-pack version
    /// pin check (assembly still refuses a mismatched jar).
    static func importOwnClientJar(from source: URL) throws -> String {
        let fm = FileManager.default
        let head = try Data(contentsOf: source, options: .mappedIfSafe)
            .prefix(2)
        guard head == Data([0x50, 0x4B]) else { // "PK" zip magic
            throw DownloadError.message("所选文件不是 jar/zip（文件头不对）")
        }
        let inputs = downloadInputsRoot()
        try fm.createDirectory(at: inputs, withIntermediateDirectories: true)
        let destination = inputs.appendingPathComponent("client-own.jar")
        try? fm.removeItem(at: destination)
        try fm.copyItem(at: source, to: destination)
        let sha = sha256Hex(ofFile: destination) ?? ""
        writeOwnInfo(jarSHA256: sha)
        return "已导入自备 client jar（SHA-256 \(sha.prefix(12))…），"
            + "再导入资产索引与表包即可组装"
    }

    /// Import the user's own asset index JSON (the `objects` index
    /// matching their jar) as an assembly input.
    static func importOwnAssetIndex(from source: URL) throws -> String {
        let fm = FileManager.default
        let data = try Data(contentsOf: source)
        guard let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              object["objects"] is [String: Any] else {
            throw DownloadError.message(
                "所选文件不是资产索引（缺 objects 字典）")
        }
        let inputs = downloadInputsRoot()
        try fm.createDirectory(at: inputs, withIntermediateDirectories: true)
        let destination = inputs.appendingPathComponent("asset-index.json")
        try data.write(to: destination, options: .atomic)
        return "已导入自备资产索引，表包齐全后即可组装"
    }

    private static func writeOwnInfo(jarSHA256: String) {
        let inputs = downloadInputsRoot()
        let infoURL = inputs.appendingPathComponent("download-info.json")
        var info: [String: Any] = [:]
        if let data = try? Data(contentsOf: infoURL),
           let existing = try? JSONSerialization.jsonObject(with: data)
               as? [String: Any] {
            info = existing
        }
        info["version"] = "自备"
        info["clientJar"] = "client-own.jar"
        info["clientSHA256"] = jarSHA256
        info["importedAt"] = ISO8601DateFormatter().string(from: Date())
        if let data = try? JSONSerialization.data(
            withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: infoURL, options: .atomic)
        }
    }

    // MARK: - Top level

    /// `onProgress` drives the launcher progress UI. Sign-in pops
    /// Microsoft's official page in-app (account + password typed
    /// there, never collected by LEC).
    static func downloadTitleResources(
        onProgress: @escaping (Progress) -> Void
    ) async throws {
        guard let clientID = configuredClientID else {
            throw DownloadError.message(
                "尚未配置微软应用 ID（LECMicrosoftClientID），无法正版验证")
        }
        onProgress(Progress(stage: "正版验证：微软登录…", fraction: -1))
        let minecraftToken = try await authenticate(clientID: clientID)
        onProgress(Progress(stage: "正版验证：查游戏所有权…", fraction: -1))
        try await verifyOwnership(minecraftToken: minecraftToken)

        // Ownership proven: domestic-mirror download may start.
        // Jar/index/objects land in download-inputs and stay there
        // as assembly inputs (not throwaway staging).
        let root = downloadedRoot()
        let staging = downloadInputsRoot()
        try FileManager.default.createDirectory(
            at: staging, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true)

        onProgress(Progress(stage: "国内源：取版本清单…", fraction: 0.02))
        let manifest = try await jsonObject(
            url: URL(string: "\(mirror)/mc/game/version_manifest_v2.json")!)
        guard let latest = (manifest["latest"] as? [String: Any])?["release"]
                as? String,
              let versions = manifest["versions"] as? [[String: Any]],
              let entry = versions.first(where: { $0["id"] as? String == latest }),
              let versionURLText = entry["url"] as? String,
              let versionURL = URL(string: mirrorRewrite(versionURLText))
        else { throw DownloadError.message("版本清单解析失败") }

        let version = try await jsonObject(url: versionURL)
        guard let downloads = version["downloads"] as? [String: Any],
              let client = downloads["client"] as? [String: Any],
              let clientURLText = client["url"] as? String,
              let clientSHA1 = client["sha1"] as? String,
              let assetIndex = version["assetIndex"] as? [String: Any],
              let indexURLText = assetIndex["url"] as? String,
              let indexSHA1 = assetIndex["sha1"] as? String
        else { throw DownloadError.message("版本信息解析失败") }

        let jarURL = staging.appendingPathComponent("client-\(latest).jar")
        try await downloadVerified(
            url: URL(string: mirrorRewrite(clientURLText))!,
            sha1: clientSHA1, to: jarURL, stage: "国内源：下载 client jar",
            base: 0.05, span: 0.45, onProgress: onProgress)

        onProgress(Progress(stage: "组装：解出界面/字体/全景…", fraction: 0.52))
        try extractAssets(fromJar: jarURL, into: root)

        let indexURL = staging.appendingPathComponent("asset-index.json")
        try await downloadVerified(
            url: URL(string: mirrorRewrite(indexURLText))!,
            sha1: indexSHA1, to: indexURL, stage: "国内源：下载资产索引",
            base: 0.55, span: 0.05, onProgress: onProgress)
        let index = try JSONSerialization.jsonObject(
            with: Data(contentsOf: indexURL)) as? [String: Any]
        guard let objects = index?["objects"] as? [String: [String: Any]]
        else { throw DownloadError.message("资产索引解析失败") }

        // Title subset + assembly optionals: language, font,
        // panorama and built-in-pack objects. Each object is laid
        // into the title root and retained in the object store
        // (`assets/objects/<2>/<hash>`) assembly reads. Sound
        // objects stay undownloaded (audio off; assembly skips).
        let wanted = objects.filter { name, _ in
            name.hasPrefix("minecraft/lang/")
                || name.hasPrefix("minecraft/font/")
                || name.hasPrefix("minecraft/textures/gui/title/background/")
                || name.hasPrefix("minecraft/resourcepacks/")
        }.sorted { $0.key < $1.key }
        for (offset, pair) in wanted.enumerated() {
            guard let hash = pair.value["hash"] as? String, hash.count >= 2
            else { continue }
            let destination = root.appendingPathComponent(
                "assets/\(pair.key)")
            let fraction = 0.60 + 0.38 * Double(offset)
                / Double(max(wanted.count, 1))
            try await downloadVerified(
                url: URL(string:
                    "\(mirror)/assets/\(hash.prefix(2))/\(hash)")!,
                sha1: hash, to: destination,
                stage: "国内源：资产 \(offset + 1)/\(wanted.count)",
                base: fraction, span: 0, onProgress: onProgress)
            // Retain in object-store layout for assembly.
            let stored = staging.appendingPathComponent(
                "assets/objects/\(hash.prefix(2))/\(hash)")
            try FileManager.default.createDirectory(
                at: stored.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: stored.path) {
                try? FileManager.default.copyItem(at: destination, to: stored)
            }
        }
        // Record retained inputs + jar SHA-256 for the assembly
        // version-pin check (pack manifest pins this exact jar).
        let info: [String: Any] = [
            "version": latest,
            "clientJar": jarURL.lastPathComponent,
            "clientSHA1": clientSHA1,
            "clientSHA256": sha256Hex(ofFile: jarURL) ?? "",
            "assetIndexSHA1": indexSHA1,
            "downloadedAt": ISO8601DateFormatter().string(from: Date()),
        ]
        if let data = try? JSONSerialization.data(
            withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(
                to: staging.appendingPathComponent("download-info.json"),
                options: .atomic)
        }
        onProgress(Progress(
            stage: "完成（\(latest)）：重启 App 后真标题；jar/索引已保留，"
                + "导入表包后可在版本页组装完整资源",
            fraction: 1))
    }

    /// Point official CDN URLs at the domestic mirror; mirror URLs
    /// pass through unchanged.
    private static func mirrorRewrite(_ text: String) -> String {
        let official = [
            "https://piston-meta.mojang.com",
            "https://piston-data.mojang.com",
            "https://launchermeta.mojang.com",
            "https://launcher.mojang.com",
        ]
        for prefix in official where text.hasPrefix(prefix) {
            return mirror + String(text.dropFirst(prefix.count))
        }
        if text.hasPrefix("https://resources.download.minecraft.net") {
            return mirror + "/assets"
                + String(text.dropFirst(
                    "https://resources.download.minecraft.net".count))
        }
        return text
    }

    // MARK: - Microsoft / Xbox / Minecraft auth

    private static func authenticate(clientID: String) async throws -> String {
        let msToken: String
        if let refresh = keychainRead(),
           let refreshed = try? await refreshMicrosoftToken(
               clientID: clientID, refreshToken: refresh) {
            msToken = refreshed
        } else {
            // Stored token (if any) no longer works: drop it so a
            // failed/cancelled re-login cannot resurrect it later.
            clearStoredLogin()
            msToken = try await webSignIn(clientID: clientID)
        }
        // Xbox Live
        let xbl = try await postJSON(
            url: "https://user.auth.xboxlive.com/user/authenticate",
            body: [
                "Properties": [
                    "AuthMethod": "RPS",
                    "SiteName": "user.auth.xboxlive.com",
                    "RpsTicket": "d=\(msToken)",
                ],
                "RelyingParty": "http://auth.xboxlive.com",
                "TokenType": "JWT",
            ])
        guard let xblToken = xbl["Token"] as? String,
              let uhs = ((xbl["DisplayClaims"] as? [String: Any])?["xui"]
                as? [[String: Any]])?.first?["uhs"] as? String
        else { clearStoredLogin(); throw DownloadError.message("Xbox Live 登录失败，已清除旧登录，可重新登录重试") }
        // XSTS
        let xsts = try await postJSON(
            url: "https://xsts.auth.xboxlive.com/xsts/authorize",
            body: [
                "Properties": [
                    "SandboxId": "RETAIL",
                    "UserTokens": [xblToken],
                ],
                "RelyingParty": "rp://api.minecraftservices.com/",
                "TokenType": "JWT",
            ])
        guard let xstsToken = xsts["Token"] as? String
        else { clearStoredLogin(); throw DownloadError.message("XSTS 授权失败，已清除旧登录，可重新登录重试") }
        // Minecraft services
        let mc = try await postJSON(
            url: "https://api.minecraftservices.com/authentication/login_with_xbox",
            body: ["identityToken": "XBL3.0 x=\(uhs);\(xstsToken)"])
        guard let token = mc["access_token"] as? String
        else { clearStoredLogin(); throw DownloadError.message("Minecraft 服务登录失败，已清除旧登录，可重新登录重试") }
        return token
    }

    /// Redirect URI registered for LEC's Azure app (Mobile and
    /// desktop applications platform). Must match the app
    /// registration exactly, or Microsoft refuses the sign-in.
    private static let redirectURI = "lec-launcher://auth"
    private static let redirectScheme = "lec-launcher"

    /// In-app Microsoft sign-in: ASWebAuthenticationSession shows
    /// Microsoft's official page, the user types account + password
    /// there (LEC never sees or collects the password), OAuth
    /// authorization code + PKCE returns here. Ephemeral session so
    /// every sign-in asks for the account again (wrong-account
    /// retries can actually switch accounts).
    private static func webSignIn(clientID: String) async throws -> String {
        let verifier = pkceVerifier()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8)))
            .base64URLEncodedString()
        let state = UUID().uuidString
        var components = URLComponents(
            string: "https://login.microsoftonline.com/consumers/oauth2/v2.0/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_mode", value: "query"),
            URLQueryItem(
                name: "scope", value: "XboxLive.signin offline_access"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "prompt", value: "select_account"),
        ]
        guard let authorizeURL = components.url else {
            throw DownloadError.message("微软登录地址生成失败")
        }
        let callback = try await WebAuthPresenter()
            .present(url: authorizeURL, scheme: redirectScheme)
        let items = URLComponents(
            url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }
        if let error = value("error") {
            clearStoredLogin()
            let detail = value("error_description") ?? error
            throw DownloadError.message(
                "微软登录未完成：\(detail)。"
                + "可重新登录，或重新输入微软应用 ID 后重试")
        }
        guard value("state") == state, let code = value("code") else {
            clearStoredLogin()
            throw DownloadError.message(
                "微软登录回调校验失败，已清除旧登录，可重新登录重试")
        }
        let result = try await postForm(
            url: "https://login.microsoftonline.com/consumers/oauth2/v2.0/token",
            fields: [
                "grant_type": "authorization_code",
                "client_id": clientID,
                "code": code,
                "redirect_uri": redirectURI,
                "code_verifier": verifier,
                "scope": "XboxLive.signin offline_access",
            ], allowErrorJSON: true)
        guard let token = result["access_token"] as? String else {
            clearStoredLogin()
            let detail = result["error_description"] as? String
                ?? result["error"] as? String ?? "未知错误"
            throw DownloadError.message(
                "微软登录换令牌失败：\(detail)。"
                + "应用 ID 或重定向地址 \(redirectURI) 配置不对时"
                + "会在这里失败，可重新输入应用 ID 后重试")
        }
        if let refresh = result["refresh_token"] as? String {
            keychainWrite(refresh)
        }
        return token
    }

    private static func pkceVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URLEncodedString()
    }

    private static func refreshMicrosoftToken(
        clientID: String, refreshToken: String
    ) async throws -> String {
        let result = try await postForm(
            url: "https://login.microsoftonline.com/consumers/oauth2/v2.0/token",
            fields: [
                "grant_type": "refresh_token",
                "client_id": clientID,
                "refresh_token": refreshToken,
                "scope": "XboxLive.signin offline_access",
            ])
        guard let token = result["access_token"] as? String
        else { throw DownloadError.message("刷新登录失败") }
        if let refresh = result["refresh_token"] as? String {
            keychainWrite(refresh)
        }
        return token
    }

    private static func verifyOwnership(minecraftToken: String) async throws {
        var request = URLRequest(url: URL(
            string: "https://api.minecraftservices.com/entitlements/mcstore")!)
        request.setValue(
            "Bearer \(minecraftToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let items = object["items"] as? [[String: Any]]
        else { throw DownloadError.message("所有权查询失败") }
        let owned = items.contains {
            let name = $0["name"] as? String
            return name == "product_minecraft" || name == "game_minecraft"
        }
        guard owned else {
            // Do not keep reusing this account silently on every
            // retry: clear it so the next attempt signs in afresh.
            clearStoredLogin()
            throw DownloadError.message(
                "该微软账号未拥有 Minecraft Java 版，已停止下载"
                + "并清除该登录，可换账号重新登录")
        }
    }

    // MARK: - Download with resume + SHA-1

    private static func downloadVerified(
        url: URL, sha1 expected: String, to destination: URL,
        stage: String, base: Double, span: Double,
        onProgress: @escaping (Progress) -> Void
    ) async throws {
        let fm = FileManager.default
        try fm.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path),
           sha1Hex(ofFile: destination) == expected.lowercased() {
            onProgress(Progress(stage: "\(stage)（已缓存）", fraction: base + span))
            return
        }
        let part = destination.appendingPathExtension("part")
        var lastError: Error?
        for _ in 0..<3 {
            do {
                try await downloadResuming(
                    url: url, part: part, stage: stage,
                    base: base, span: span, onProgress: onProgress)
                guard sha1Hex(ofFile: part) == expected.lowercased() else {
                    try? fm.removeItem(at: part)
                    throw DownloadError.message("\(stage)：SHA-1 校验不符")
                }
                try? fm.removeItem(at: destination)
                try fm.moveItem(at: part, to: destination)
                onProgress(Progress(stage: stage, fraction: base + span))
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError ?? DownloadError.message("\(stage) 下载失败")
    }

    private static func downloadResuming(
        url: URL, part: URL, stage: String,
        base: Double, span: Double,
        onProgress: @escaping (Progress) -> Void
    ) async throws {
        let fm = FileManager.default
        var existing: Int64 = 0
        if let size = (try? fm.attributesOfItem(atPath: part.path))?[.size]
            as? NSNumber {
            existing = size.int64Value
        }
        var request = URLRequest(url: url)
        if existing > 0 {
            request.setValue(
                "bytes=\(existing)-", forHTTPHeaderField: "Range")
        }
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse,
              [200, 206].contains(http.statusCode)
        else { throw DownloadError.message("\(stage)：HTTP 错误") }
        // Server ignored Range: restart the file from zero.
        let append = http.statusCode == 206 && existing > 0
        if !append {
            existing = 0
            fm.createFile(atPath: part.path, contents: nil)
        } else if !fm.fileExists(atPath: part.path) {
            fm.createFile(atPath: part.path, contents: nil)
        }
        let total = existing + max(http.expectedContentLength, 0)
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        if append { try handle.seekToEnd() }
        var written = existing
        var buffer = Data()
        buffer.reserveCapacity(1 << 18)
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 1 << 18 {
                try Task.checkCancellation()
                try handle.write(contentsOf: buffer)
                written += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if total > 0, span > 0 {
                    onProgress(Progress(
                        stage: stage,
                        fraction: base + span * Double(written) / Double(total)))
                }
            }
        }
        if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
    }

    static func sha256Hex(ofFile url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20),
              !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func sha1Hex(ofFile url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }
        var hasher = Insecure.SHA1()
        while let chunk = try? handle.read(upToCount: 1 << 20),
              !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Jar assembly (self-written zip reader)

    /// Extract `assets/...` entries from the client jar into the
    /// resources root. Stored + raw-deflate entries only (what jar
    /// files use); path traversal entries are skipped.
    private static func extractAssets(fromJar jar: URL, into root: URL) throws {
        let data = try Data(contentsOf: jar, options: .mappedIfSafe)
        func u16(_ offset: Int) -> Int {
            Int(data[offset]) | Int(data[offset + 1]) << 8
        }
        func u32(_ offset: Int) -> Int {
            Int(data[offset]) | Int(data[offset + 1]) << 8
                | Int(data[offset + 2]) << 16 | Int(data[offset + 3]) << 24
        }
        // End of central directory: scan back for its signature.
        var eocd: Int?
        let floor = max(0, data.count - 65_557)
        var cursor = data.count - 22
        while cursor >= floor {
            if u32(cursor) == 0x0605_4b50 { eocd = cursor; break }
            cursor -= 1
        }
        guard let eocd else {
            throw DownloadError.message("client jar 不是有效 zip")
        }
        let count = u16(eocd + 10)
        var entry = u32(eocd + 16)
        let fm = FileManager.default
        for _ in 0..<count {
            guard entry + 46 <= data.count, u32(entry) == 0x0201_4b50
            else { break }
            let method = u16(entry + 10)
            let compressedSize = u32(entry + 20)
            let plainSize = u32(entry + 24)
            let nameLength = u16(entry + 28)
            let extraLength = u16(entry + 30)
            let commentLength = u16(entry + 32)
            let localOffset = u32(entry + 42)
            let nameData = data.subdata(
                in: (entry + 46)..<(entry + 46 + nameLength))
            let name = String(decoding: nameData, as: UTF8.self)
            entry += 46 + nameLength + extraLength + commentLength
            guard name.hasPrefix("assets/"), !name.hasSuffix("/"),
                  !name.contains("..") else { continue }
            // Local header: data starts after its own name/extra.
            guard localOffset + 30 <= data.count,
                  u32(localOffset) == 0x0403_4b50 else { continue }
            let dataStart = localOffset + 30
                + u16(localOffset + 26) + u16(localOffset + 28)
            guard dataStart + compressedSize <= data.count else { continue }
            let payload = data.subdata(
                in: dataStart..<(dataStart + compressedSize))
            let plain: Data
            switch method {
            case 0: plain = payload
            case 8:
                guard let inflated = inflate(payload, plainSize: plainSize)
                else { continue }
                plain = inflated
            default: continue
            }
            let destination = root.appendingPathComponent(name)
            try fm.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try plain.write(to: destination)
        }
    }

    private static func inflate(_ payload: Data, plainSize: Int) -> Data? {
        guard plainSize > 0 else { return Data() }
        var output = Data(count: plainSize)
        let written = output.withUnsafeMutableBytes { dst in
            payload.withUnsafeBytes { src in
                compression_decode_buffer(
                    dst.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    plainSize,
                    src.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    payload.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == plainSize else { return nil }
        return output
    }

    // MARK: - HTTP / Keychain helpers

    private static func jsonObject(url: URL) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try JSONSerialization.jsonObject(with: data)
                as? [String: Any]
        else { throw DownloadError.message("请求失败：\(url.host ?? "")") }
        return object
    }

    private static func postJSON(
        url: String, body: [String: Any]
    ) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try JSONSerialization.jsonObject(with: data)
                as? [String: Any]
        else { throw DownloadError.message("登录请求失败") }
        return object
    }

    private static func postForm(
        url: String, fields: [String: String],
        allowErrorJSON: Bool = false
    ) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type")
        request.httpBody = fields.map { key, value in
            let encoded = value.addingPercentEncoding(
                withAllowedCharacters: .alphanumerics
                    .union(CharacterSet(charactersIn: "-._~"))) ?? value
            return "\(key)=\(encoded)"
        }.joined(separator: "&").data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              allowErrorJSON || status == 200
        else {
            let detail = ((try? JSONSerialization.jsonObject(with: data))
                as? [String: Any])?["error_description"] as? String
            throw DownloadError.message(
                "微软登录请求失败"
                + (detail.map { "：\($0)" } ?? "")
                + "。应用 ID 输错时可重新输入后重试")
        }
        return object
    }

    private static func keychainWrite(_ refreshToken: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: "refresh-token",
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = Data(refreshToken.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func keychainRead() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: "refresh-token",
            kSecReturnData as String: true,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item)
                == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }
}


/// Presents ASWebAuthenticationSession anchored to the key window.
/// Retained by the caller across the await; cancellation dismisses
/// the Microsoft sign-in sheet.
@MainActor
private final class WebAuthPresenter: NSObject,
    ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func present(url: URL, scheme: String) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let session = ASWebAuthenticationSession(
                    url: url, callbackURLScheme: scheme
                ) { callbackURL, error in
                    if let callbackURL {
                        continuation.resume(returning: callbackURL)
                    } else if let error = error as? ASWebAuthenticationSessionError,
                              error.code == .canceledLogin {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(throwing:
                            ResourceDownloader.DownloadError.message(
                                "微软登录页未完成："
                                + (error?.localizedDescription ?? "未知错误")
                                + "。可重新登录重试"))
                    }
                }
                session.presentationContextProvider = self
                // Force account + password entry every sign-in, and
                // let a wrong-account retry really switch accounts.
                session.prefersEphemeralWebBrowserSession = true
                self.session = session
                if !session.start() {
                    continuation.resume(throwing:
                        ResourceDownloader.DownloadError.message(
                            "微软登录页打不开，可重新登录重试"))
                }
            }
        } onCancel: {
            Task { @MainActor in self.session?.cancel() }
        }
    }

    func presentationAnchor(
        for session: ASWebAuthenticationSession
    ) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let window = scene.windows.first(where: { $0.isKeyWindow }) {
                return window
            }
        }
        return scenes.first?.windows.first ?? ASPresentationAnchor()
    }
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
