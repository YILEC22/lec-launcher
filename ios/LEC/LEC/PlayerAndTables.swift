import Compression
import CryptoKit
import Foundation

/// Offline account (local character card) + user-supplied data-table
/// pack import. Both are LEC-written product layer.
///
/// Boundary, unchanged: playing offline needs no login, but
/// *downloading* game files still requires genuine-ownership
/// verification first (ResourceDownloader). Nothing here downloads
/// anything; the table pack is prepared by the user on their own
/// computer (e.g. upstream `pack-facts`) and imported by hand.
/// The repository and the app bundle contain no game files and no
/// table contents.

// MARK: - Offline profile

/// Local character card: display name, stable local UUID, body type
/// and a placeholder skin choice. Persisted as JSON under
/// `Documents/home/offline-profile.json`. At launch main.swift hands
/// name + slim to the bridge (`player_name` / `player_slim`): the
/// engine joins offline under that name and picks the default-skin
/// model from the body type (patch 0013). The stored UUID is
/// display-only — the engine derives its offline UUID from the
/// name, so renaming changes the in-world player identity. Custom
/// skin files are not wired; the skin choice stays a placeholder
/// label for the classic/slim default body.
struct OfflineProfile: Codable {
    var name: String
    var uuid: String
    var slim: Bool
    /// Placeholder skin id until custom skin import lands:
    /// "placeholder-classic" / "placeholder-slim". No Mojang skin
    /// artwork is bundled or fetched.
    var skin: String
    var cape: String?

    static let defaultName = "Player"

    static func fileURL() -> URL {
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        return documents
            .appendingPathComponent("home", isDirectory: true)
            .appendingPathComponent("offline-profile.json")
    }

    /// Load the saved card, or create+persist a default one.
    static func loadOrCreate() -> OfflineProfile {
        if let data = try? Data(contentsOf: fileURL()),
           let profile = try? JSONDecoder().decode(
               OfflineProfile.self, from: data),
           isValidName(profile.name) {
            return profile
        }
        let profile = OfflineProfile(
            name: defaultName,
            uuid: UUID().uuidString.lowercased(),
            slim: false,
            skin: "placeholder-classic",
            cape: nil)
        profile.save()
        return profile
    }

    func save() {
        let url = Self.fileURL()
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Same shape the game expects for a player name: 3-16 chars,
    /// letters/digits/underscore. Offline only; this never claims
    /// the name on any server.
    static func isValidName(_ name: String) -> Bool {
        guard (3...16).contains(name.count) else { return false }
        return name.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_")
        }
    }

    var summary: String {
        "离线账号：\(name) · \(slim ? "纤细" : "经典")体型 · 占位皮肤（免登录游玩）"
    }
}

// MARK: - Data-table pack import

/// Import + validation for a user-prepared facts pack, the missing
/// piece between the title screen and entering a world
/// (docs/DATA_TABLES.md). Accepts the `pack-facts` zip (index
/// `horizon-facts.json` + tables at their relative paths) or a plain
/// folder holding the same layout. Only whitelisted table paths are
/// copied into `Documents/game/data-tables/`; anything else in the
/// pack is ignored, and path traversal is rejected. When the index
/// carries per-table SHA-256 hashes they are verified; JSON tables
/// must parse and NBT tables must be non-empty. A pack missing any
/// required table is rejected whole (previous import kept).
enum DataTablePack {
    /// Root tables (upstream `TABLES`, 21) + the one worldgen file
    /// the integrity check also forces. Directory tables
    /// (biome parameters, worldgen/blocks) are copied when present
    /// and reported, since upstream does not force them file by
    /// file but world generation needs them (our check is stricter
    /// in reporting, not in rejecting).
    static let requiredFiles: [String] = [
        "attributes.json", "block-behaviours.json",
        "cached-collision.nbt", "command-registries.json",
        "commands.json", "creative-inventory.json",
        "damage-catalog.json", "datafix-tables.json",
        "entity-models.json", "entity-types.json",
        "facts.json", "gameplay-facts.json", "items.json",
        "landing-definitions.json", "mob-data.json",
        "model-states.json", "movement-properties.nbt",
        "occlusion.nbt", "player-float-ids.json",
        "registries.json", "render-definitions.json",
        "worldgen/block_flags.json",
    ]
    static let optionalPrefixes = [
        "biome-parameters/", "worldgen/biome_parameters/",
        "worldgen/blocks/",
    ]
    static let optionalFiles = ["worldgen/presets.json"]

    struct Status {
        var present: Int
        var missing: [String]
        var optionalFiles: Int
        var importedAt: String?
        var summary: String {
            if missing.isEmpty {
                return "数据表：必需 \(present)/\(DataTablePack.requiredFiles.count) 齐全"
                    + "（含世界生成表 \(optionalFiles) 个）· 进世界准备就绪"
            }
            if present == 0 {
                return "数据表：尚未导入（进世界需要，标题画面不需要）"
            }
            return "数据表：缺 \(missing.count) 张（\(missing.prefix(3).joined(separator: "、"))…）"
        }
    }

    struct ImportResult {
        var fileCount: Int
        var optionalCount: Int
        var hashesVerified: Int
        var summary: String {
            "数据表导入完成：\(fileCount) 个文件"
                + (hashesVerified > 0 ? "，SHA-256 核对 \(hashesVerified) 张" : "")
                + "。重启 App 后生效。"
        }
    }

    enum PackError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let text): return text }
        }
    }

    static func installRoot() -> URL {
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        return documents
            .appendingPathComponent("game", isDirectory: true)
            .appendingPathComponent("data-tables", isDirectory: true)
    }

    static func status() -> Status {
        let root = installRoot()
        let fm = FileManager.default
        var missing: [String] = []
        for file in requiredFiles
        where !fm.fileExists(atPath: root.appendingPathComponent(file).path) {
            missing.append(file)
        }
        var optional = 0
        if let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in walker {
                let relative = String(url.path.dropFirst(root.path.count + 1))
                if optionalPrefixes.contains(where: relative.hasPrefix)
                    || optionalFiles.contains(relative) {
                    optional += 1
                }
            }
        }
        var importedAt: String?
        if let data = try? Data(contentsOf: root.appendingPathComponent(
            "lec-tables-import.json")),
           let object = try? JSONSerialization.jsonObject(with: data)
               as? [String: Any] {
            importedAt = object["importedAt"] as? String
        }
        return Status(
            present: requiredFiles.count - missing.count,
            missing: missing, optionalFiles: optional,
            importedAt: importedAt)
    }

    /// Import from a picked zip file or folder. Throws with a
    /// user-readable reason; on any failure the previous import is
    /// left untouched (staging dir is swapped in only at the end).
    /// Retained assembly inputs: the original pack zip (or one
    /// rebuilt stored-zip from a folder import) and its index.
    /// Assembly (`ResourceAssembly`) needs both; importing tables
    /// alone no longer throws the index away.
    static func retainedPackURL() -> URL {
        installRoot().deletingLastPathComponent()
            .appendingPathComponent("data-tables-pack.zip")
    }

    static func retainedIndexURL() -> URL {
        installRoot().deletingLastPathComponent()
            .appendingPathComponent("data-tables-index.json")
    }

    /// Parsed retained index (`horizon-facts.json`): Minecraft
    /// version + the manifest assembly will write back, whose
    /// `client_sha256` pins the exact client jar.
    struct PackIndex {
        var minecraft: String?
        var clientSHA256: String?
        var outputVersion: Int?
    }

    static func packIndex() -> PackIndex? {
        guard let data = try? Data(contentsOf: retainedIndexURL()),
              let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any]
        else { return nil }
        let manifest = object["manifest"] as? [String: Any]
        return PackIndex(
            minecraft: object["minecraft"] as? String,
            clientSHA256: manifest?["client_sha256"] as? String,
            outputVersion: (object["output_version"] as? NSNumber)?.intValue)
    }

    static func importPack(from picked: URL) throws -> ImportResult {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: picked.path, isDirectory: &isDirectory)
        else { throw PackError.message("选中的文件不存在") }

        let staging = installRoot().deletingLastPathComponent()
            .appendingPathComponent("data-tables-staging", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            let source: Source
            if isDirectory.boolValue {
                source = try copyFromFolder(picked, into: staging)
            } else {
                source = try extractFromZip(picked, into: staging)
            }
            let result = try validate(staging: staging, hashes: source.hashes)
            // Swap in only after full validation.
            try? fm.removeItem(at: installRoot())
            try fm.moveItem(at: staging, to: installRoot())
            writeImportRecord(result)
            retainAssemblyInputs(picked: picked, isDirectory: isDirectory.boolValue,
                                 indexData: source.indexData)
            return result
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    /// What an import source carried besides the tables themselves.
    private struct Source {
        var hashes: [String: String]
        var indexData: Data?
    }

    /// Keep the pack + index for on-device assembly. A zip import
    /// retains the original archive byte for byte; a folder import
    /// with an index gets a rebuilt stored zip (tables + index).
    /// Without an index there is no manifest to assemble with, so
    /// stale retained inputs are removed and the version page says
    /// assembly is unavailable for this import.
    private static func retainAssemblyInputs(
        picked: URL, isDirectory: Bool, indexData: Data?
    ) {
        let fm = FileManager.default
        guard let indexData else {
            try? fm.removeItem(at: retainedPackURL())
            try? fm.removeItem(at: retainedIndexURL())
            return
        }
        try? indexData.write(to: retainedIndexURL(), options: .atomic)
        if !isDirectory {
            try? fm.removeItem(at: retainedPackURL())
            try? fm.copyItem(at: picked, to: retainedPackURL())
            return
        }
        // Folder source: rebuild the archive assembly reads, from
        // the just-installed tables (whitelist already applied).
        var entries: [(name: String, data: Data)] = [
            ("horizon-facts.json", indexData),
        ]
        if let walker = fm.enumerator(
            at: installRoot(), includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in walker {
                let relative = String(
                    url.path.dropFirst(installRoot().path.count + 1))
                guard isAllowedTablePath(relative),
                      let data = try? Data(contentsOf: url)
                else { continue }
                entries.append((relative, data))
            }
        }
        entries.sort { $0.name < $1.name }
        if let zip = StoredZip.make(entries: entries) {
            try? zip.write(to: retainedPackURL(), options: .atomic)
        } else {
            try? fm.removeItem(at: retainedPackURL())
        }
    }

    // MARK: Folder source

    private static func copyFromFolder(
        _ folder: URL, into staging: URL
    ) throws -> Source {
        let fm = FileManager.default
        // Accept the tables at the folder root or one level down.
        var root = folder
        if !fm.fileExists(atPath: root.appendingPathComponent("facts.json").path),
           let children = try? fm.contentsOfDirectory(
               at: folder, includingPropertiesForKeys: [.isDirectoryKey]),
           let nested = children.first(where: {
               fm.fileExists(
                   atPath: $0.appendingPathComponent("facts.json").path)
           }) {
            root = nested
        }
        var hashes: [String: String] = [:]
        var indexData: Data?
        if let data = try? Data(contentsOf: root.appendingPathComponent(
            "horizon-facts.json")) {
            indexData = data
            hashes = parseIndexHashes(data)
        }
        guard let walker = fm.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey])
        else { throw PackError.message("读不了这个文件夹") }
        var copied = 0
        for case let url as URL in walker {
            let relative = String(url.path.dropFirst(root.path.count + 1))
            guard isAllowedTablePath(relative) else { continue }
            let destination = staging.appendingPathComponent(relative)
            try fm.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try fm.copyItem(at: url, to: destination)
            copied += 1
        }
        guard copied > 0 else {
            throw PackError.message(
                "文件夹里没找到数据表（应含 facts.json 等 21 张表）")
        }
        return Source(hashes: hashes, indexData: indexData)
    }

    // MARK: Zip source (self-written reader, stored + deflate)

    private static func extractFromZip(
        _ zip: URL, into staging: URL
    ) throws -> Source {
        let data = try Data(contentsOf: zip, options: .mappedIfSafe)
        func u16(_ offset: Int) -> Int {
            Int(data[offset]) | Int(data[offset + 1]) << 8
        }
        func u32(_ offset: Int) -> Int {
            Int(data[offset]) | Int(data[offset + 1]) << 8
                | Int(data[offset + 2]) << 16 | Int(data[offset + 3]) << 24
        }
        var eocd: Int?
        let floor = max(0, data.count - 65_557)
        var cursor = data.count - 22
        while cursor >= floor {
            if u32(cursor) == 0x0605_4b50 { eocd = cursor; break }
            cursor -= 1
        }
        guard let eocd else {
            throw PackError.message("这不是有效的 zip 表包")
        }
        let count = u16(eocd + 10)
        var entry = u32(eocd + 16)
        let fm = FileManager.default
        var hashes: [String: String] = [:]
        var indexData: Data?
        var extracted = 0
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
            let name = String(
                decoding: data.subdata(
                    in: (entry + 46)..<(entry + 46 + nameLength)),
                as: UTF8.self)
            entry += 46 + nameLength + extraLength + commentLength
            guard !name.hasSuffix("/"), !name.contains(".."),
                  !name.hasPrefix("/") else { continue }
            let isIndex = name == "horizon-facts.json"
            guard isIndex || isAllowedTablePath(name) else { continue }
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
                else {
                    throw PackError.message("表包里 \(name) 解压失败")
                }
                plain = inflated
            default:
                throw PackError.message("表包用了不支持的压缩方式")
            }
            if isIndex {
                indexData = plain
                hashes = parseIndexHashes(plain)
                continue
            }
            let destination = staging.appendingPathComponent(name)
            try fm.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try plain.write(to: destination)
            extracted += 1
        }
        guard extracted > 0 else {
            throw PackError.message(
                "表包里没找到数据表（应为 pack-facts 打出的 zip）")
        }
        return Source(hashes: hashes, indexData: indexData)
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

    // MARK: Validation

    private static func isAllowedTablePath(_ relative: String) -> Bool {
        if requiredFiles.contains(relative)
            || optionalFiles.contains(relative) {
            return true
        }
        return optionalPrefixes.contains(where: relative.hasPrefix)
            && (relative.hasSuffix(".json") || relative.hasSuffix(".nbt"))
            && !relative.contains("..")
    }

    /// The pack index schema is upstream's; collect any
    /// path -> 64-hex SHA-256 mapping found anywhere in it rather
    /// than hard-coding one layout, and verify what we find.
    private static func parseIndexHashes(_ data: Data) -> [String: String] {
        guard let object = try? JSONSerialization.jsonObject(with: data)
        else { return [:] }
        var hashes: [String: String] = [:]
        func walk(_ value: Any, key: String?) {
            switch value {
            case let dict as [String: Any]:
                for (k, v) in dict { walk(v, key: k) }
            case let array as [Any]:
                for v in array { walk(v, key: key) }
            case let text as String:
                if let key, text.count == 64,
                   text.allSatisfy({ $0.isHexDigit }),
                   isAllowedTablePath(key) {
                    hashes[key] = text.lowercased()
                }
            default:
                break
            }
        }
        walk(object, key: nil)
        return hashes
    }

    private static func validate(
        staging: URL, hashes: [String: String]
    ) throws -> ImportResult {
        let fm = FileManager.default
        var missing: [String] = []
        for file in requiredFiles {
            let url = staging.appendingPathComponent(file)
            guard let data = try? Data(contentsOf: url), !data.isEmpty
            else { missing.append(file); continue }
            if file.hasSuffix(".json"),
               (try? JSONSerialization.jsonObject(with: data)) == nil {
                throw PackError.message("\(file) 不是有效 JSON，表包可能损坏")
            }
        }
        guard missing.isEmpty else {
            throw PackError.message(
                "表包缺 \(missing.count) 张必需表："
                    + missing.prefix(4).joined(separator: "、")
                    + (missing.count > 4 ? "…" : ""))
        }
        var verified = 0
        for (path, expected) in hashes {
            let url = staging.appendingPathComponent(path)
            guard let data = try? Data(contentsOf: url) else { continue }
            let actual = SHA256.hash(data: data)
                .map { String(format: "%02x", $0) }.joined()
            guard actual == expected else {
                throw PackError.message("\(path) SHA-256 对不上，表包可能损坏")
            }
            verified += 1
        }
        var total = 0
        var optional = 0
        if let walker = fm.enumerator(at: staging, includingPropertiesForKeys: nil) {
            for case let url as URL in walker
            where url.pathExtension == "json" || url.pathExtension == "nbt" {
                total += 1
                let relative = String(
                    url.path.dropFirst(staging.path.count + 1))
                if optionalPrefixes.contains(where: relative.hasPrefix)
                    || optionalFiles.contains(relative) {
                    optional += 1
                }
            }
        }
        return ImportResult(
            fileCount: total, optionalCount: optional,
            hashesVerified: verified)
    }

    private static func writeImportRecord(_ result: ImportResult) {
        let record: [String: Any] = [
            "importedAt": ISO8601DateFormatter().string(from: Date()),
            "fileCount": result.fileCount,
            "optionalCount": result.optionalCount,
            "hashesVerified": result.hashesVerified,
            "requiredCount": requiredFiles.count,
        ]
        if let data = try? JSONSerialization.data(
            withJSONObject: record, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(
                to: installRoot().appendingPathComponent(
                    "lec-tables-import.json"),
                options: .atomic)
        }
    }
}

// MARK: - Settings store

/// Launcher settings, persisted to `Documents/home/lec-settings.json`.
/// At launch main.swift translates them into the files the engine
/// actually reads (`Documents/game/options.txt` +
/// `horizon-touch.json`, see `applyToEngine`): quality, render
/// distance, fps cap and touch sensitivity/opacity/visibility are
/// wired; the memory limit has no engine knob and stays a
/// recommendation only. One-way sync: launcher values overwrite the
/// mapped keys on every launch, so in-engine changes to those keys
/// do not stick (the settings page says so).
struct LECSettings: Codable {
    var quality: Int = 1            // 0 低 / 1 中 / 2 高
    var renderDistance: Int = 8     // chunks
    var fpsCap: Int = 60            // 30 / 60 / 120
    var touchSensitivity: Double = 1.0
    var touchOpacity: Double = 0.8
    var memoryLimitMB: Int = 3072
    var showTouchControls: Bool = true

    static func fileURL() -> URL {
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        return documents
            .appendingPathComponent("home", isDirectory: true)
            .appendingPathComponent("lec-settings.json")
    }

    static func load() -> LECSettings {
        guard let data = try? Data(contentsOf: fileURL()),
              let settings = try? JSONDecoder().decode(
                  LECSettings.self, from: data)
        else { return LECSettings() }
        return settings
    }

    func save() {
        let url = Self.fileURL()
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Render-distance recommendation for the memory limit. The
    /// engine has no memory knob, so this is advice on the settings
    /// page, never silently applied over the user's distance.
    var recommendedRenderDistance: Int {
        switch memoryLimitMB {
        case ..<1536: return 6
        case ..<2048: return 8
        case ..<3072: return 12
        default: return 16
        }
    }

    /// Translate into the engine's own files under `gameDir`
    /// (`options.txt` beside the saves, `horizon-touch.json` next
    /// to it). Only mapped keys are overwritten; every other line /
    /// JSON key the engine wrote is preserved. Returns boot-log
    /// lines describing exactly what was mapped and what was not.
    func applyToEngine(gameDir: URL) -> [String] {
        var lines: [String] = []
        let preset = ["fast", "fancy", "fabulous"][min(max(quality, 0), 2)]
        let distance = min(max(renderDistance, 2), 32)
        // Engine frame limit: 10...260 in steps of 10.
        let fps = min(max(fpsCap / 10 * 10, 10), 260)
        let mapped: [(String, String)] = [
            ("graphicsPreset", "\"\(preset)\""),
            ("renderDistance", "\(distance)"),
            ("maxFps", "\(fps)"),
            // iOS focus loss (call, app switch) must not drop the
            // player into a pause screen they may not be able to
            // leave; the overlay pause button is the way in.
            ("pauseOnLostFocus", "false"),
        ]
        let optionsURL = gameDir.appendingPathComponent("options.txt")
        let existing = (try? String(contentsOf: optionsURL, encoding: .utf8)) ?? ""
        var seen = Set<String>()
        var out: [String] = []
        for line in existing.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(line)
            if let colon = text.firstIndex(of: ":") {
                let key = String(text[..<colon])
                if let pair = mapped.first(where: { $0.0 == key }) {
                    if seen.insert(key).inserted {
                        out.append("\(key):\(pair.1)")
                    }
                    continue
                }
            }
            if !text.isEmpty { out.append(text) }
        }
        for pair in mapped where !seen.contains(pair.0) {
            out.append("\(pair.0):\(pair.1)")
        }
        do {
            try (out.joined(separator: "\n") + "\n").write(
                to: optionsURL, atomically: true, encoding: .utf8)
            lines.append(
                "settings -> options.txt: graphicsPreset=\(preset) "
                    + "renderDistance=\(distance) maxFps=\(fps)")
        } catch {
            lines.append("settings -> options.txt FAILED: \(error.localizedDescription)")
        }

        // Touch layout: merge into the engine's JSON, preserving
        // layout/editor keys. Opacity lives per placement; only
        // rewrite it when the layouts shape is exactly the
        // engine's 3 modes x 14 controls, never fabricate a layout.
        let touchURL = gameDir.appendingPathComponent("horizon-touch.json")
        var touch: [String: Any] = [:]
        if let data = try? Data(contentsOf: touchURL),
           let object = try? JSONSerialization.jsonObject(with: data)
            as? [String: Any] {
            touch = object
        } else if FileManager.default.fileExists(atPath: touchURL.path) {
            lines.append(
                "settings: existing horizon-touch.json unreadable, "
                    + "replaced with mapped keys only")
        }
        let sensitivity = min(max(touchSensitivity, 0.1), 3.0)
        let opacity = min(max(touchOpacity, 0.0), 1.0)
        touch["sensitivity"] = sensitivity
        // Total visibility switch: 0 = follow scheme, 2 = hidden
        // (engine touch layout constants). One-way: per-button
        // choices made in the engine editor are overwritten.
        touch["button_visibility"] = [Int](
            repeating: showTouchControls ? 0 : 2, count: 14)
        var opacityApplied = false
        if var layouts = touch["layouts"] as? [[[String: Any]]],
           layouts.count == 3,
           layouts.allSatisfy({ $0.count == 14 }) {
            for mode in layouts.indices {
                for control in layouts[mode].indices {
                    layouts[mode][control]["opacity"] = opacity
                }
            }
            touch["layouts"] = layouts
            opacityApplied = true
        }
        do {
            let data = try JSONSerialization.data(
                withJSONObject: touch, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: touchURL, options: .atomic)
            lines.append(
                "settings -> horizon-touch.json: sensitivity="
                    + String(format: "%.2f", sensitivity)
                    + " showTouchControls=\(showTouchControls)"
                    + (opacityApplied
                        ? " opacity=" + String(format: "%.2f", opacity)
                        : " opacity=deferred (no engine layout yet; "
                            + "applies once the engine writes one)"))
        } catch {
            lines.append(
                "settings -> horizon-touch.json FAILED: \(error.localizedDescription)")
        }
        lines.append(
            "settings: memoryLimitMB=\(memoryLimitMB) has no engine knob, "
                + "not applied (recommended renderDistance "
                + "\(recommendedRenderDistance))")
        return lines
    }
}

// MARK: - Worlds store

/// World saves visible to the launcher. Scans the sandbox locations
/// the engine is given (`Documents/game/worlds`, `Documents/home/worlds`)
/// for folders containing `level.dat`. Importing copies a user-picked
/// world folder in; nothing is downloaded and no save format is
/// parsed beyond presence of `level.dat`. Rows are
/// management-only; entering a world happens from the title menu
/// on a full start, and the page says so.
enum WorldsStore {
    struct World {
        var name: String
        var url: URL
        var sizeBytes: Int64
        var modified: Date?
        var summary: String {
            let size = ByteCountFormatter.string(
                fromByteCount: sizeBytes, countStyle: .file)
            var text = "\(name) · \(size)"
            if let modified {
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd HH:mm"
                text += " · \(formatter.string(from: modified))"
            }
            return text
        }
    }

    static func roots() -> [URL] {
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        // The engine reads/writes saves under game_dir/saves
        // (cwd is game_dir); that is the import root and first
        // listing root. The old worlds/ roots stay listed so
        // earlier imports remain visible/deletable.
        return [
            documents.appendingPathComponent("game/saves", isDirectory: true),
            documents.appendingPathComponent("game/worlds", isDirectory: true),
            documents.appendingPathComponent("home/worlds", isDirectory: true),
        ]
    }

    static func importRoot() -> URL { roots()[0] }

    static func list() -> [World] {
        let fm = FileManager.default
        var worlds: [World] = []
        for root in roots() {
            guard let children = try? fm.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [
                    .isDirectoryKey, .contentModificationDateKey,
                ]) else { continue }
            for child in children {
                let isDir = (try? child.resourceValues(
                    forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                guard isDir,
                      fm.fileExists(atPath: child.appendingPathComponent(
                          "level.dat").path)
                else { continue }
                var size: Int64 = 0
                if let walker = fm.enumerator(
                    at: child, includingPropertiesForKeys: [.fileSizeKey]) {
                    for case let file as URL in walker {
                        size += Int64((try? file.resourceValues(
                            forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                    }
                }
                worlds.append(World(
                    name: child.lastPathComponent, url: child,
                    sizeBytes: size,
                    modified: (try? child.resourceValues(
                        forKeys: [.contentModificationDateKey]))?
                        .contentModificationDate))
            }
        }
        return worlds.sorted {
            ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast)
        }
    }

    /// Copy a picked world folder into the import root. The folder
    /// itself or one nested level may hold `level.dat`.
    static func importWorld(from picked: URL) throws -> String {
        let fm = FileManager.default
        var source = picked
        if !fm.fileExists(
            atPath: source.appendingPathComponent("level.dat").path),
           let children = try? fm.contentsOfDirectory(
               at: picked, includingPropertiesForKeys: nil),
           let nested = children.first(where: {
               fm.fileExists(
                   atPath: $0.appendingPathComponent("level.dat").path)
           }) {
            source = nested
        }
        guard fm.fileExists(
            atPath: source.appendingPathComponent("level.dat").path)
        else {
            throw DataTablePack.PackError.message(
                "这个文件夹里没有 level.dat，不是世界存档")
        }
        let root = importRoot()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var destination = root.appendingPathComponent(
            source.lastPathComponent, isDirectory: true)
        var suffix = 2
        while fm.fileExists(atPath: destination.path) {
            destination = root.appendingPathComponent(
                "\(source.lastPathComponent)-\(suffix)", isDirectory: true)
            suffix += 1
        }
        try fm.copyItem(at: source, to: destination)
        return destination.lastPathComponent
    }
}

// MARK: - Stored zip writer (folder table-pack retention)

/// Minimal self-written zip writer (stored entries only) so a
/// folder-imported table pack can be retained in the archive shape
/// assembly reads. Not a general archiver: no compression, no
/// zip64 (packs are far below 4 GB; oversize returns nil).
enum StoredZip {
    static func make(entries: [(name: String, data: Data)]) -> Data? {
        var out = Data()
        var central = Data()
        for entry in entries {
            let name = Array(entry.name.utf8)
            guard entry.data.count < 0xFFFF_FFFF, out.count < 0xFFFF_FFFF
            else { return nil }
            let crc = crc32(entry.data)
            let offset = out.count
            append32(&out, 0x0403_4b50)
            append16(&out, 20) // version needed
            append16(&out, 0x0800) // UTF-8 names
            append16(&out, 0) // stored
            append16(&out, 0) // time
            append16(&out, 0x21) // date: 1980-01-01
            append32(&out, crc)
            append32(&out, UInt32(entry.data.count))
            append32(&out, UInt32(entry.data.count))
            append16(&out, UInt16(name.count))
            append16(&out, 0) // extra
            out.append(contentsOf: name)
            out.append(entry.data)

            append32(&central, 0x0201_4b50)
            append16(&central, 20) // version made by
            append16(&central, 20)
            append16(&central, 0x0800)
            append16(&central, 0)
            append16(&central, 0)
            append16(&central, 0x21)
            append32(&central, crc)
            append32(&central, UInt32(entry.data.count))
            append32(&central, UInt32(entry.data.count))
            append16(&central, UInt16(name.count))
            append16(&central, 0) // extra
            append16(&central, 0) // comment
            append16(&central, 0) // disk
            append16(&central, 0) // internal attrs
            append32(&central, 0) // external attrs
            append32(&central, UInt32(offset))
            central.append(contentsOf: name)
        }
        let centralOffset = out.count
        out.append(central)
        append32(&out, 0x0605_4b50)
        append16(&out, 0)
        append16(&out, 0)
        append16(&out, UInt16(entries.count))
        append16(&out, UInt16(entries.count))
        append32(&out, UInt32(central.count))
        append32(&out, UInt32(centralOffset))
        append16(&out, 0)
        return out
    }

    private static func append16(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8(value >> 8))
    }

    private static func append32(_ data: inout Data, _ value: UInt32) {
        append16(&data, UInt16(value & 0xFFFF))
        append16(&data, UInt16(value >> 16))
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var table: [UInt32] = []
        table.reserveCapacity(256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1
            }
            table.append(c)
        }
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

// MARK: - Complete prepared root + launch mode

/// Complete-root判定, mirrored in the bridge (`prepared::check`)
/// which decides the effective mode authoritatively at launch.
/// Complete = manifest (schema 7) + every computed table + font +
/// `data/minecraft/`. Presence/shape only; contents were verified
/// at import/assembly and the engine loader judges the rest.
enum PreparedRoot {
    struct Check {
        var missing: [String]
        var minecraftVersion: String?
        var isComplete: Bool { missing.isEmpty }
    }

    static func preparedURL() -> URL {
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent(
            "game/prepared-resources", isDirectory: true)
    }

    /// Engine-pinned manifest data version (upstream DATA_VERSION
    /// for Minecraft 26.3). The engine hard-fails resource load
    /// on any other value, so the gate checks it too — schema=7
    /// alone let wrong-version roots through to a frozen loader.
    static let requiredDataVersion = 5023

    /// Worldgen bundles the generator hard-reads on world entry.
    static let requiredWorldgenBundles = [
        "block_tags", "biomes", "biome_tags", "conditions",
        "carvers", "noises", "densities", "rules", "settings",
        "world_presets",
    ]

    static func check(_ root: URL) -> Check {
        let fm = FileManager.default
        var missing: [String] = []
        var version: String?
        func nonemptyFile(_ relative: String) -> Bool {
            let url = root.appendingPathComponent(relative)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue,
                  let size = (try? fm.attributesOfItem(
                      atPath: url.path))?[.size] as? NSNumber
            else { return false }
            return size.intValue > 0
        }
        let manifestURL = root.appendingPathComponent("horizon-resources.json")
        if let data = try? Data(contentsOf: manifestURL),
           let object = try? JSONSerialization.jsonObject(with: data)
            as? [String: Any] {
            let schema = (object["schema"] as? NSNumber)?.intValue
            if schema != 7 {
                missing.append(
                    "horizon-resources.json schema=7（当前 \(schema.map(String.init) ?? "无")）")
            }
            let dataVersion = (object["data_version"] as? NSNumber)?.intValue
            if dataVersion != requiredDataVersion {
                missing.append(
                    "horizon-resources.json data_version=\(requiredDataVersion)"
                        + "（当前 \(dataVersion.map(String.init) ?? "无")，版本不匹配）")
            }
            version = object["minecraft"] as? String
        } else {
            missing.append("horizon-resources.json")
        }
        for table in DataTablePack.requiredFiles
        where !nonemptyFile(table) {
            missing.append(table)
        }
        // Engine hard requirements beyond the tables (audit
        // 2026-12-18): each of these failing used to pass this
        // gate and die silently in the resource loader.
        for bundle in requiredWorldgenBundles
        where !nonemptyFile("worldgen/\(bundle).json") {
            missing.append("worldgen/\(bundle).json")
        }
        for extra in [
            "block-tags.json",
            "assets/minecraft/font/default.json",
            "assets/minecraft/textures/colormap/grass.png",
            "assets/minecraft/textures/colormap/foliage.png",
            "assets/minecraft/textures/colormap/dry_foliage.png",
            "data/minecraft/dimension_type/overworld.json",
            "data/minecraft/dimension_type/the_nether.json",
            "data/minecraft/dimension_type/the_end.json",
        ] where !nonemptyFile(extra) {
            missing.append(extra)
        }
        let presets = nonemptyFile("worldgen/presets.json")
        let biomeParams = (try? fm.contentsOfDirectory(
            atPath: root.appendingPathComponent(
                "worldgen/biome_parameters").path))?.isEmpty == false
        if !presets && !biomeParams {
            missing.append("worldgen/presets.json（或 biome_parameters/）")
        }
        var isDirectory: ObjCBool = false
        if !fm.fileExists(
            atPath: root.appendingPathComponent("data/minecraft").path,
            isDirectory: &isDirectory) || !isDirectory.boolValue {
            missing.append("data/minecraft/")
        }
        let biomeData = (try? fm.contentsOfDirectory(
            atPath: root.appendingPathComponent(
                "data/minecraft/worldgen/biome").path))?.isEmpty == false
        if !biomeData {
            missing.append("data/minecraft/worldgen/biome/")
        }
        // The engine's damaged-root gate rejects a root holding
        // ANY empty top-level .json; name it here instead.
        if let children = try? fm.contentsOfDirectory(
            atPath: root.path) {
            for child in children where child.hasSuffix(".json") {
                if !nonemptyFile(child) {
                    missing.append("\(child)（空文件）")
                }
            }
        }
        return Check(missing: missing, minecraftVersion: version)
    }

    /// One search depth for every recognition path (Documents
    /// scan, picker bundle, bookmark, launch, diagnostics).
    /// Scan used to reach one level deeper than launch via its
    /// per-child importBundle, so a root at depth 5 was
    /// "已识别完整" yet launch stayed title-only.
    static let searchDepth = 5

    /// THE single complete-root finder. Every recognition path
    /// (Documents scan, picker bundle, launch plan) must go
    /// through here so "scan recognized it" and "launch uses it"
    /// can never disagree again. They did on device 2026-12-18
    /// (#18 and #19): the scan checked two levels below
    /// Documents (wrapper/26.3) while LaunchPlan checked only
    /// one (wrapper), so a root copied inside its parent folder
    /// was "已识别完整" yet launch stayed title-only. Breadth-
    /// first to `maxDepth` below `base`, bounded candidate count,
    /// directory-ness from the filesystem (never
    /// `URL.hasDirectoryPath`, which only reflects a trailing
    /// slash). Top-level `excludeTopLevel` names (internal
    /// game/ + home/) are never entered.
    static func candidates(
        under base: URL, maxDepth: Int,
        excludeTopLevel: Set<String> = []
    ) -> [URL] {
        let fm = FileManager.default
        func isDirectory(_ url: URL) -> Bool {
            var flag: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &flag)
                && flag.boolValue
        }
        var result: [URL] = []
        var queue: [(URL, Int)] = [(base, 0)]
        var head = 0
        while head < queue.count, result.count < 300 {
            let (url, depth) = queue[head]
            head += 1
            result.append(url)
            guard depth < maxDepth else { continue }
            let children = (try? fm.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isDirectoryKey],
                options: [])) ?? []
            for child in children.sorted(by: {
                let aHidden = $0.lastPathComponent.hasPrefix(".")
                let bHidden = $1.lastPathComponent.hasPrefix(".")
                if aHidden != bHidden { return !aHidden }
                return $0.lastPathComponent < $1.lastPathComponent
            }) {
                if depth == 0,
                   excludeTopLevel.contains(child.lastPathComponent) {
                    continue
                }
                if isDirectory(child) {
                    queue.append((child, depth + 1))
                }
            }
        }
        return result
    }

    static func findComplete(
        under base: URL, maxDepth: Int,
        excludeTopLevel: Set<String> = []
    ) -> (URL, Check)? {
        for candidate in candidates(
            under: base, maxDepth: maxDepth,
            excludeTopLevel: excludeTopLevel) {
            let check = check(candidate)
            if check.isComplete { return (candidate, check) }
        }
        return nil
    }
}

/// Which resources root this launch uses and in which mode. The
/// bridge re-checks and decides finally; this is the same rule for
/// UI wording and for main.swift's requested mode. Order: a
/// complete picked folder wins, then a complete on-device assembly,
/// then the downloaded title subset, then whatever was picked
/// (title-only, placeholder if unreadable), then zero-asset.
enum LaunchPlan {
    struct Plan {
        var root: URL?
        var titleOnly: Bool
        var source: String
        var missingForFull: [String]
        var minecraftVersion: String?

        var summary: String {
            if !titleOnly {
                let version = minecraftVersion.map { "，Minecraft \($0)" } ?? ""
                return "启动模式：完整启动（\(source)\(version)）· 可进世界"
            }
            if missingForFull.isEmpty {
                return "启动模式：标题画面（\(source)）"
            }
            let shown = missingForFull.prefix(3).joined(separator: "、")
            let more = missingForFull.count > 3
                ? "…共 \(missingForFull.count) 项" : ""
            return "启动模式：标题画面（\(source)）· 完整启动缺：\(shown)\(more)"
        }
    }

    /// Complete root copied into the app's own Documents (Files →
    /// 我的 iPhone → LEC), found by scanning at launch. This must
    /// NOT depend on a bookmark: a bookmark to a folder inside
    /// our own container can fail to resolve / start security-
    /// scoped access, which silently dropped a recognized
    /// complete root back to title-only after restart (device
    /// 2026-12-18, root "26.3"). Same finder and same depth as
    /// the Documents scan (PreparedRoot.findComplete, 3 levels:
    /// Documents/26.3, Documents/horizon-client/26.3, one more
    /// wrapper) — #19 checked only one level here while the
    /// scan checked two, so recognition and launch disagreed.
    /// Internal game/ + home/ are excluded.
    static func documentsURL() -> URL {
        FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
    }

    static func documentsCompleteRoot() -> (URL, PreparedRoot.Check)? {
        PreparedRoot.findComplete(
            under: documentsURL(), maxDepth: PreparedRoot.searchDepth,
            excludeTopLevel: ["game", "home"])
    }

    /// One-line diagnostic for the version page: what sits in
    /// Documents and how close the nearest candidate is, so a
    /// device screenshot alone identifies the failure instead of
    /// another guess-and-build round.
    static func diagnostics() -> String {
        let fm = FileManager.default
        let documents = documentsURL()
        let children = ((try? fm.contentsOfDirectory(
            at: documents, includingPropertiesForKeys: nil,
            options: [])) ?? [])
            .map(\.lastPathComponent)
            .filter { $0 != "game" && $0 != "home" }
            .sorted()
        let listing = children.isEmpty
            ? "空" : children.prefix(6).joined(separator: "、")
        func relative(_ url: URL) -> String {
            let base = documents.path.hasSuffix("/")
                ? documents.path : documents.path + "/"
            return url.path.hasPrefix(base)
                ? String(url.path.dropFirst(base.count))
                : url.lastPathComponent
        }
        if let (root, _) = documentsCompleteRoot() {
            return "诊断：LEC 文件夹含 \(listing)；完整根 "
                + "\(relative(root)) 已识别"
        }
        var best: (URL, PreparedRoot.Check)?
        for candidate in PreparedRoot.candidates(
            under: documents, maxDepth: PreparedRoot.searchDepth,
            excludeTopLevel: ["game", "home"]) {
            let check = PreparedRoot.check(candidate)
            if best == nil
                || check.missing.count < best!.1.missing.count {
                best = (candidate, check)
            }
        }
        guard let (url, check) = best, !check.missing.isEmpty else {
            return "诊断：LEC 文件夹含 \(listing)；未找到完整根"
        }
        return "诊断：LEC 文件夹含 \(listing)；最接近 "
            + "\(relative(url)) 缺 \(check.missing.count) 项："
            + check.missing.prefix(3).joined(separator: "、")
    }

    /// `bookmark` is the already-resolved picked folder (caller
    /// holds security-scoped access while this reads it), or nil.
    /// The plan this process actually launched with, set by
    /// main.swift before the engine starts. The home page
    /// compares it with the current plan: material imported
    /// mid-run only takes effect next launch, and the UI must
    /// say so instead of promising a full start it cannot give.
    static var launchedPlan: Plan?

    static func resolve(bookmark: URL?) -> Plan {
        let fm = FileManager.default
        // Freshly copied material in Documents wins over an old
        // bookmarked root; there is no clear-bookmark UI, so the
        // old order pinned launches to the first complete folder
        // ever picked.
        if let (documentsRoot, documentsCheck) = documentsCompleteRoot() {
            return Plan(
                root: documentsRoot, titleOnly: false,
                source: "LEC 文件夹「\(documentsRoot.lastPathComponent)」",
                missingForFull: [],
                minecraftVersion: documentsCheck.minecraftVersion)
        }
        var bookmarkRoot: URL?
        var bookmarkCheck: PreparedRoot.Check?
        if let bookmark {
            // Same finder/depth as every other path: picking the
            // wrapper (horizon-client) must find 26.3 inside it.
            if let (found, check) = PreparedRoot.findComplete(
                under: bookmark, maxDepth: PreparedRoot.searchDepth) {
                return Plan(
                    root: found, titleOnly: false,
                    source: "自备文件夹", missingForFull: [],
                    minecraftVersion: check.minecraftVersion)
            }
            bookmarkRoot = ResourceRoot.detect(under: bookmark)
            bookmarkCheck = PreparedRoot.check(bookmarkRoot!)
        }
        let prepared = PreparedRoot.preparedURL()
        var preparedCheck: PreparedRoot.Check?
        if fm.fileExists(atPath: prepared.path) {
            preparedCheck = PreparedRoot.check(prepared)
            if preparedCheck!.isComplete {
                return Plan(
                    root: prepared, titleOnly: false,
                    source: "设备端组装", missingForFull: [],
                    minecraftVersion: preparedCheck!.minecraftVersion)
            }
        }
        let missing = preparedCheck?.missing
            ?? bookmarkCheck?.missing
            ?? ["完整资源根（导入整棵目录，或下载+表包后组装）"]
        let downloaded = ResourceDownloader.downloadedRoot()
        if ResourceRoot.check(downloaded).missing.isEmpty {
            return Plan(
                root: downloaded, titleOnly: true, source: "在线下载",
                missingForFull: missing, minecraftVersion: nil)
        }
        if let bookmarkRoot {
            return Plan(
                root: bookmarkRoot, titleOnly: true, source: "自备文件夹",
                missingForFull: missing, minecraftVersion: nil)
        }
        if preparedCheck != nil {
            return Plan(
                root: prepared, titleOnly: true, source: "设备端组装（不完整）",
                missingForFull: missing, minecraftVersion: nil)
        }
        return Plan(
            root: nil, titleOnly: true, source: "零资产占位",
            missingForFull: missing, minecraftVersion: nil)
    }

    /// Current plan for UI wording (resolves the saved bookmark and
    /// holds access only for the check).
    static func current() -> Plan {
        guard let data = UserDefaults.standard.data(
            forKey: ShellCallbacks.bookmarkKey) else {
            return resolve(bookmark: nil)
        }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data, options: [],
            relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            return resolve(bookmark: nil)
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        return resolve(bookmark: url)
    }
}

/// Boot-log append from the shell side (bridge appends its own
/// lines to the same file) + last terminal error for the home page.
enum BootLog {
    static func append(homeDir: URL, lines: [String]) {
        let url = homeDir.appendingPathComponent("lec-boot.log")
        let text = lines.joined(separator: "\n") + "\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    static func clearLastError() {
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(
            at: documents.appendingPathComponent("home/lec-last-error.txt"))
    }

    static func lastError() -> String? {
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        let url = documents.appendingPathComponent("home/lec-last-error.txt")
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - On-device assembly

/// Device-side assembly: retained table pack + retained verified
/// download inputs -> `Documents/game/prepared-resources/`, via the
/// bridge's horizon-prepare `facts::assemble`. Version pinning is
/// checked here for wording and again inside assemble (the pack
/// manifest's client SHA-256 must match the jar) — a mismatch is
/// refused, never assembled around. Staging + complete-root
/// verification + swap, same discipline as table import.
enum ResourceAssembly {
    struct Status {
        var ready: Bool
        var summary: String
        var hasPack = false
        var hasJar = false
        var hasIndex = false
        var assembled = false
        var mismatch = false
        /// Plain-language checklist for the one-tap card.
        var checklist: String {
            func mark(_ ok: Bool) -> String { ok ? "✓" : "○" }
            return "\(mark(hasJar && hasIndex)) 游戏文件（jar+索引）  "
                + "\(mark(hasPack)) 数据表  "
                + "\(mark(assembled)) 组装完成"
        }
    }

    private struct Inputs {
        var factsZip: URL
        var clientJar: URL
        var assetIndex: URL
        var assetsDir: URL
        var jarVersion: String?
        var jarSHA256: String?
    }

    private static func inputs() -> (inputs: Inputs?, missing: [String]) {
        let fm = FileManager.default
        var missing: [String] = []
        let facts = DataTablePack.retainedPackURL()
        if !fm.fileExists(atPath: facts.path) {
            missing.append("表包（先导入带 horizon-facts.json 索引的表包）")
        }
        let download = ResourceDownloader.retainedInputs()
        if download.jar == nil {
            missing.append("client jar（正版下载保留，或导入自备 jar）")
        }
        if download.index == nil {
            missing.append("资产索引（随下载保留，或导入自备索引）")
        }
        guard missing.isEmpty, let jar = download.jar,
              let index = download.index else {
            return (nil, missing)
        }
        return (Inputs(
            factsZip: facts, clientJar: jar, assetIndex: index,
            assetsDir: ResourceDownloader.downloadInputsRoot()
                .appendingPathComponent("assets", isDirectory: true),
            jarVersion: download.version, jarSHA256: download.jarSHA256),
            [])
    }

    static func status() -> Status {
        let (resolvedInputs, missing) = inputs()
        let fm = FileManager.default
        let retained = ResourceDownloader.retainedInputs()
        var flags = Status(ready: false, summary: "")
        flags.hasPack = fm.fileExists(
            atPath: DataTablePack.retainedPackURL().path)
        flags.hasJar = retained.jar != nil
        flags.hasIndex = retained.index != nil
        flags.assembled = PreparedRoot.check(
            PreparedRoot.preparedURL()).isComplete
        let pack = DataTablePack.packIndex()
        var versionLine = ""
        if let packVersion = pack?.minecraft {
            versionLine = "表包版本 Minecraft \(packVersion)"
        }
        if let inputs = resolvedInputs, let jarVersion = inputs.jarVersion {
            versionLine += (versionLine.isEmpty ? "" : " · ")
                + "已备 jar \(jarVersion)"
        }
        if let inputs = resolvedInputs, let pack, let pinned = pack.clientSHA256,
           let actual = inputs.jarSHA256,
           pinned.lowercased() != actual.lowercased() {
            flags.mismatch = true
            flags.summary = "组装不可用：版本对不上（\(versionLine)）。"
                    + "表包钉死的 client jar 与已备 jar 的 SHA-256 不同，"
                + "需备齐与表包同版本的 jar 或换同版本表包。"
            return flags
        }
        guard resolvedInputs != nil else {
            flags.summary = "还差：" + missing.joined(separator: "、")
                + (versionLine.isEmpty ? "" : "（\(versionLine)）")
            return flags
        }
        flags.ready = true
        flags.summary = flags.assembled
            ? "已准备好（\(versionLine)），重启 App 即完整启动，可进世界。"
            : "材料齐全（\(versionLine)），将自动组装。"
        return flags
    }

    private final class ProgressBox {
        var handler: (Double, String) -> Void
        init(_ handler: @escaping (Double, String) -> Void) {
            self.handler = handler
        }
    }

    /// Assemble into staging, verify complete, swap in. Progress
    /// handler is called on a background queue; UI hops itself.
    static func assemble(
        progress: @escaping (Double, String) -> Void
    ) async throws -> String {
        let (resolvedInputs, missing) = inputs()
        guard let inputs = resolvedInputs else {
            throw DataTablePack.PackError.message(
                "组装输入不齐：" + missing.joined(separator: "、"))
        }
        if let pack = DataTablePack.packIndex(),
           let pinned = pack.clientSHA256, let actual = inputs.jarSHA256,
           pinned.lowercased() != actual.lowercased() {
            throw DataTablePack.PackError.message(
                "版本对不上：表包（Minecraft \(pack.minecraft ?? "?")）钉死的 "
                    + "client jar 与已下载 jar（\(inputs.jarVersion ?? "?")）"
                    + "SHA-256 不同，已拒绝组装")
        }
        // Free-space check with a stated estimate: prepared tree is
        // roughly the jar unpacked plus tables; require headroom.
        let fm = FileManager.default
        func fileSize(_ url: URL) -> Int64 {
            ((try? fm.attributesOfItem(atPath: url.path))?[.size]
                as? NSNumber)?.int64Value ?? 0
        }
        let estimate = fileSize(inputs.clientJar) * 4
            + fileSize(inputs.factsZip) * 2 + 512 * 1024 * 1024
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let free = (try? documents.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        guard free > estimate else {
            let formatter = ByteCountFormatter()
            throw DataTablePack.PackError.message(
                "剩余空间不足：组装约需 \(formatter.string(fromByteCount: estimate))，"
                    + "可用 \(formatter.string(fromByteCount: free))")
        }

        let staging = PreparedRoot.preparedURL()
            .deletingLastPathComponent()
            .appendingPathComponent("prepared-resources-staging", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            try await runBridgeAssemble(inputs: inputs, out: staging,
                                        progress: progress)
            let check = PreparedRoot.check(staging)
            guard check.isComplete else {
                throw DataTablePack.PackError.message(
                    "组装结果不完整，缺：" + check.missing.prefix(4)
                        .joined(separator: "、"))
            }
            let destination = PreparedRoot.preparedURL()
            let previous = destination.deletingLastPathComponent()
                .appendingPathComponent("prepared-resources-previous",
                                        isDirectory: true)
            try? fm.removeItem(at: previous)
            if fm.fileExists(atPath: destination.path) {
                try fm.moveItem(at: destination, to: previous)
            }
            do {
                try fm.moveItem(at: staging, to: destination)
            } catch {
                if fm.fileExists(atPath: previous.path) {
                    try? fm.moveItem(at: previous, to: destination)
                }
                throw error
            }
            try? fm.removeItem(at: previous)
            let version = check.minecraftVersion.map { "（Minecraft \($0)）" } ?? ""
            return "组装完成\(version)：重启 App 后完整启动，可进世界。"
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    private static func runBridgeAssemble(
        inputs: Inputs, out: URL,
        progress: @escaping (Double, String) -> Void
    ) async throws {
        #if LEC_BRIDGE_LINKED
        let box = ProgressBox(progress)
        let context = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<ProgressBox>.fromOpaque(context).release() }
        let callback: lec_progress_fn = { context, fraction, message in
            guard let context else { return }
            let box = Unmanaged<ProgressBox>.fromOpaque(context)
                .takeUnretainedValue()
            let text = message.map { String(cString: $0) } ?? ""
            box.handler(fraction, text)
        }
        let outcome: (code: Int32, reason: String) =
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    var errorBuffer = [CChar](repeating: 0, count: 1024)
                    let result = inputs.factsZip.path.withCString { facts in
                        inputs.clientJar.path.withCString { jar in
                            inputs.assetIndex.path.withCString { index in
                                inputs.assetsDir.path.withCString { assets in
                                    out.path.withCString { outPath in
                                        lec_assemble_resources(
                                            facts, jar, index, assets, outPath,
                                            callback, context,
                                            &errorBuffer, errorBuffer.count)
                                    }
                                }
                            }
                        }
                    }
                    continuation.resume(returning: (
                        code: result, reason: String(cString: errorBuffer)))
                }
            }
        guard outcome.code == 0 else {
            throw DataTablePack.PackError.message(
                outcome.reason.isEmpty
                    ? "组装失败（代码 \(outcome.code)）"
                    : "组装失败：\(outcome.reason)")
        }
        #else
        throw DataTablePack.PackError.message(
            "这是外壳构建，组装器未接入（需引擎构建）")
        #endif
    }
}
