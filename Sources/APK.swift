import Foundation

struct APKInfo {
    var package = ""
    var launcher: String?      // fully qualified launcher activity (or activity-alias)
    var minSDK = 0
    var isSplit = false
    var abis: [String] = []    // native-code ABIs shipped in lib/
}

/// What actually gets handed to adb: one APK, or a base + splits, plus optional OBB expansion files.
struct Payload {
    var apks: [URL]
    var obbs: [URL] = []
    var info: APKInfo
    var scratch: URL?

    func cleanup() { if let s = scratch { try? FileManager.default.removeItem(at: s) } }
}

enum APKError: LocalizedError {
    case unreadable, noAPK
    var errorDescription: String? {
        switch self {
        case .unreadable: return "无法读取这个文件，它不是有效的 APK。"
        case .noAPK: return "压缩包里没有找到 APK。"
        }
    }
}

enum APK {
    static let supported: Set<String> = ["apk", "xapk", "apks", "apkm"]

    /// Plain APKs are read in place; .xapk/.apks/.apkm bundles are unpacked to a scratch folder.
    static func prepare(_ file: URL) throws -> Payload {
        let names = listing(file)
        guard !names.isEmpty else { throw APKError.unreadable }

        if names.contains("AndroidManifest.xml") {
            return Payload(apks: [file], info: try inspect(file, names: names))
        }

        let scratch = Paths.tmp.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let r = execSync("/usr/bin/unzip", ["-q", "-o", file.path, "-d", scratch.path])
        guard r.status <= 1 else { try? FileManager.default.removeItem(at: scratch); throw APKError.unreadable }

        var apks = files(in: scratch, ext: "apk")
        let obbs = files(in: scratch, ext: "obb")
        guard !apks.isEmpty else { try? FileManager.default.removeItem(at: scratch); throw APKError.noAPK }

        if let universal = apks.first(where: { $0.lastPathComponent.lowercased() == "universal.apk" }) {
            apks = [universal]
        } else if apks.contains(where: { $0.path.contains("/splits/") }) {
            apks = apks.filter { $0.path.contains("/splits/") }
        }

        var base: APKInfo?
        for a in apks {
            guard let i = try? inspect(a), !i.isSplit else { continue }
            if base == nil || (base?.launcher == nil && i.launcher != nil) { base = i }
        }
        guard let info = base else { try? FileManager.default.removeItem(at: scratch); throw APKError.unreadable }
        return Payload(apks: apks.sorted { $0.path < $1.path }, obbs: obbs, info: info, scratch: scratch)
    }

    static func inspect(_ apk: URL, names: [String]? = nil) throws -> APKInfo {
        let r = execSync("/usr/bin/unzip", ["-p", apk.path, "AndroidManifest.xml"])
        guard r.status == 0, var info = AXML.parseManifest(r.data), isIdentifier(info.package) else { throw APKError.unreadable }
        // Both values end up in a shell command inside the guest, so only accept plain Java identifiers.
        if let l = info.launcher, !isIdentifier(l, allowing: "$") { info.launcher = nil }
        var abis = Set<String>()
        for n in names ?? listing(apk) where n.hasPrefix("lib/") {
            let parts = n.split(separator: "/")
            if parts.count >= 3 { abis.insert(String(parts[1])) }
        }
        info.abis = abis.sorted()
        return info
    }

    private static func isIdentifier(_ s: String, allowing extra: String = "") -> Bool {
        let allowed = Set("_." + extra)
        return !s.isEmpty && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || allowed.contains($0)) }
    }

    private static func listing(_ zip: URL) -> [String] {
        let r = execSync("/usr/bin/unzip", ["-Z1", zip.path])
        guard r.status == 0 else { return [] }
        return String(decoding: r.data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
    }

    private static func files(in dir: URL, ext: String) -> [URL] {
        guard let it = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        return it.compactMap { $0 as? URL }.filter {
            $0.pathExtension.lowercased() == ext && !$0.path.contains("__MACOSX")
        }
    }
}

// MARK: - Binary AndroidManifest.xml (AXML) reader

/// Just enough of the binary XML format to read the package name, min SDK and launcher activity.
enum AXML {
    private static let resNames: [UInt32: String] = [
        0x0101_0003: "name", 0x0101_000e: "enabled", 0x0101_020c: "minSdkVersion",
    ]

    static func parseManifest(_ d: Data) -> APKInfo? {
        guard d.u16(0) == 0x0003 else { return nil }
        let total = min(Int(d.u32(4)), d.count)
        var pos = d.u16(2)
        var strings: [String] = []
        var resMap: [UInt32] = []
        var info = APKInfo()

        var component: (name: String, enabled: Bool)?
        var filter = (main: false, launcher: false)
        var inFilter = false
        var launchers: [String] = []

        func str(_ i: Int) -> String { i >= 0 && i < strings.count ? strings[i] : "" }
        func key(_ i: Int) -> String {
            if i >= 0, i < resMap.count, let k = resNames[resMap[i]] { return k }
            return str(i)
        }
        func value(_ a: Int) -> String {
            let raw = d.u32(a + 8)
            if raw != 0xFFFF_FFFF { return str(Int(raw)) }
            let data = d.u32(a + 16)
            switch d.u8(a + 15) {
            case 0x03: return str(Int(data))
            case 0x10, 0x11: return String(Int32(bitPattern: data))
            case 0x12: return data != 0 ? "true" : "false"
            default: return ""
            }
        }

        while pos + 8 <= total {
            let type = d.u16(pos), header = d.u16(pos + 2), size = Int(d.u32(pos + 4))
            if size < 8 { break }
            switch type {
            case 0x0001:
                strings = readPool(d, pos)
            case 0x0180:
                resMap = (0..<max(0, (size - header) / 4)).map { d.u32(pos + header + $0 * 4) }
            case 0x0102:
                let tag = str(Int(d.u32(pos + 20)))
                let first = pos + 16 + d.u16(pos + 24), stride = d.u16(pos + 26), count = d.u16(pos + 28)
                var attrs: [String: String] = [:]
                for i in 0..<count where stride > 0 {
                    let a = first + i * stride
                    attrs[key(Int(d.u32(a + 4)))] = value(a)
                }
                switch tag {
                case "manifest":
                    info.package = attrs["package"] ?? ""
                    info.isSplit = attrs["split"] != nil
                case "uses-sdk":
                    info.minSDK = Int(attrs["minSdkVersion"] ?? "") ?? 0
                case "activity", "activity-alias":
                    component = (attrs["name"] ?? "", attrs["enabled"] != "false")
                case "intent-filter":
                    inFilter = true
                    filter = (false, false)
                case "action" where inFilter:
                    if attrs["name"] == "android.intent.action.MAIN" { filter.main = true }
                case "category" where inFilter:
                    if attrs["name"] == "android.intent.category.LAUNCHER" { filter.launcher = true }
                default: break
                }
            case 0x0103:
                switch str(Int(d.u32(pos + 20))) {
                case "intent-filter":
                    if inFilter, filter.main, filter.launcher, let c = component, c.enabled, !c.name.isEmpty {
                        launchers.append(c.name)
                    }
                    inFilter = false
                case "activity", "activity-alias":
                    component = nil
                default: break
                }
            default: break
            }
            pos += size
        }

        if let name = launchers.first {
            if name.hasPrefix(".") { info.launcher = info.package + name }
            else if name.contains(".") { info.launcher = name }
            else { info.launcher = info.package + "." + name }
        }
        return info
    }

    private static func readPool(_ d: Data, _ base: Int) -> [String] {
        let count = Int(d.u32(base + 8)), utf8 = d.u32(base + 16) & 0x100 != 0
        let strings = base + Int(d.u32(base + 20)), offsets = base + d.u16(base + 2)
        guard count >= 0, count < 1_000_000 else { return [] }
        var out: [String] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            var p = strings + Int(d.u32(offsets + i * 4))
            if utf8 {
                if d.u8(p) & 0x80 != 0 { p += 1 }
                p += 1
                var len = Int(d.u8(p)); p += 1
                if len & 0x80 != 0 { len = ((len & 0x7f) << 8) | Int(d.u8(p)); p += 1 }
                out.append(d.string(p, len))
            } else {
                var len = d.u16(p); p += 2
                if len & 0x8000 != 0 { len = ((len & 0x7fff) << 16) | d.u16(p); p += 2 }
                let units = (0..<min(len, 4096)).map { UInt16(d.u16(p + $0 * 2)) }
                out.append(String(decoding: units, as: UTF16.self))
            }
        }
        return out
    }
}

private extension Data {
    func u8(_ o: Int) -> UInt8 { o >= 0 && o < count ? self[startIndex + o] : 0 }
    func u16(_ o: Int) -> Int { Int(u8(o)) | Int(u8(o + 1)) << 8 }
    func u32(_ o: Int) -> UInt32 {
        UInt32(u8(o)) | UInt32(u8(o + 1)) << 8 | UInt32(u8(o + 2)) << 16 | UInt32(u8(o + 3)) << 24
    }
    func string(_ o: Int, _ len: Int) -> String {
        guard o >= 0, len >= 0, o + len <= count else { return "" }
        return String(decoding: self[(startIndex + o)..<(startIndex + o + len)], as: UTF8.self)
    }
}
