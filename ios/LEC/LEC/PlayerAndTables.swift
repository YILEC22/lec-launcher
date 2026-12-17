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
/// `Documents/home/offline-profile.json` so the engine side can read
/// the same file once entering a world is wired; today the title
/// screen does not consume it yet, and the launcher says so.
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
            let hashes: [String: String]
            if isDirectory.boolValue {
                hashes = try copyFromFolder(picked, into: staging)
            } else {
                hashes = try extractFromZip(picked, into: staging)
            }
            let result = try validate(staging: staging, hashes: hashes)
            // Swap in only after full validation.
            try? fm.removeItem(at: installRoot())
            try fm.moveItem(at: staging, to: installRoot())
            writeImportRecord(result)
            return result
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    // MARK: Folder source

    private static func copyFromFolder(
        _ folder: URL, into staging: URL
    ) throws -> [String: String] {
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
        if let index = readIndexHashes(
            at: root.appendingPathComponent("horizon-facts.json")) {
            hashes = index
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
        return hashes
    }

    // MARK: Zip source (self-written reader, stored + deflate)

    private static func extractFromZip(
        _ zip: URL, into staging: URL
    ) throws -> [String: String] {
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
        return hashes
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

    private static func readIndexHashes(at url: URL) -> [String: String]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return parseIndexHashes(data)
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
/// Honest state: the shell saves and shows them; the engine does not
/// read this file yet (graphics/touch/memory wiring lands with the
/// enter-world build), and the settings page says so.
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
}

// MARK: - Worlds store

/// World saves visible to the launcher. Scans the sandbox locations
/// the engine is given (`Documents/game/worlds`, `Documents/home/worlds`)
/// for folders containing `level.dat`. Importing copies a user-picked
/// world folder in; nothing is downloaded and no save format is
/// parsed beyond presence of `level.dat`. Entering a world is not
/// wired yet (needs data tables + full startup), so rows are
/// management-only and the page says so.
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
        return [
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
