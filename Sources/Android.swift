import AppKit
import Foundation

// MARK: - SDK discovery

struct SystemImage {
    let api: Int
    let tag: String
    let abi: String
    let relPath: String   // relative to the SDK root, trailing slash
}

struct SDK {
    let root: URL
    let image: SystemImage
    var emulator: URL { root.appendingPathComponent("emulator/emulator") }
    var adb: URL { root.appendingPathComponent("platform-tools/adb") }
}

/// Reuses an Android SDK that is already on the machine (Android Studio or command-line tools).
enum SDKLocator {
    #if arch(arm64)
    static let hostABI = "arm64-v8a"
    #else
    static let hostABI = "x86_64"
    #endif

    // Prefer Google APIs (best app compatibility), then plain AOSP; Play Store images are locked-down builds.
    private static let tagRank = ["google_apis": 0, "default": 1, "google_apis_playstore": 2]

    static func locate() -> SDK? {
        let env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        let candidates = [
            env["ANDROID_SDK_ROOT"], env["ANDROID_HOME"],
            home + "/Library/Android/sdk", home + "/Android/Sdk",
            "/opt/homebrew/share/android-commandlinetools", "/usr/local/share/android-commandlinetools",
        ].compactMap { $0 }.filter { !$0.isEmpty }

        let fm = FileManager.default
        for path in candidates {
            let root = URL(fileURLWithPath: path)
            guard fm.isExecutableFile(atPath: root.appendingPathComponent("emulator/emulator").path),
                  fm.isExecutableFile(atPath: root.appendingPathComponent("platform-tools/adb").path),
                  let image = bestImage(in: root) else { continue }
            return SDK(root: root, image: image)
        }
        return nil
    }

    private static func bestImage(in root: URL) -> SystemImage? {
        let fm = FileManager.default
        let base = root.appendingPathComponent("system-images")
        var found: [SystemImage] = []
        for apiDir in (try? fm.contentsOfDirectory(atPath: base.path)) ?? [] where apiDir.hasPrefix("android-") {
            guard let api = Int(apiDir.dropFirst("android-".count)) else { continue }   // skips previews
            for tag in (try? fm.contentsOfDirectory(atPath: base.appendingPathComponent(apiDir).path)) ?? []
            where tagRank[tag] != nil {
                let rel = "system-images/\(apiDir)/\(tag)/\(hostABI)/"
                if fm.fileExists(atPath: root.appendingPathComponent(rel + "system.img").path) {
                    found.append(SystemImage(api: api, tag: tag, abi: hostABI, relPath: rel))
                }
            }
        }
        func score(_ i: SystemImage) -> (Int, Int) { (tagRank[i.tag] ?? 9, abs(i.api - 34)) }
        return found.min { score($0) < score($1) }
    }
}

// MARK: - Performance presets

enum Profile: Int, CaseIterable {
    case light, balanced, performance

    var title: String {
        switch self {
        case .light: return "轻量（2 核 · 2 GB · 720p）"
        case .balanced: return "均衡（4 核 · 3 GB · 1080p）"
        case .performance: return "性能（4 核 · 4 GB · 1080p）"
        }
    }
    var cores: Int { self == .light ? 2 : 4 }
    var ramMB: Int { [2048, 3072, 4096][rawValue] }
    var screen: (w: Int, h: Int, dpi: Int) { self == .light ? (720, 1560, 280) : (1080, 2340, 420) }

    static var current: Profile {
        get { Profile(rawValue: UserDefaults.standard.integer(forKey: "profile")) ?? .light }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "profile") }
    }
}

// MARK: - AVD definition

enum AVD {
    static let name = "apkrunner"
    static var dir: URL { Paths.avd.appendingPathComponent("\(name).avd", isDirectory: true) }

    static func write(sdk: SDK, profile: Profile) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: Paths.home, withIntermediateDirectories: true)

        // A different system image invalidates old userdata and snapshots.
        let stamp = dir.appendingPathComponent(".image")
        if let old = try? String(contentsOf: stamp, encoding: .utf8), old != sdk.image.relPath {
            try? fm.removeItem(at: dir)
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try put(sdk.image.relPath, to: stamp)

        try put("""
        avd.ini.encoding=UTF-8
        path=\(dir.path)
        path.rel=avd/\(name).avd
        target=android-\(sdk.image.api)

        """, to: Paths.avd.appendingPathComponent("\(name).ini"))
        try put(config(sdk, profile), to: dir.appendingPathComponent("config.ini"))
    }

    private static func put(_ text: String, to url: URL) throws {
        if (try? String(contentsOf: url, encoding: .utf8)) == text { return }
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func config(_ sdk: SDK, _ p: Profile) -> String {
        let img = sdk.image
        let ram = max(p.ramMB, img.tag == "default" ? 1536 : 2048)   // the emulator enforces a floor anyway
        let display = ["default": "Default Android System Image", "google_apis": "Google APIs",
                       "google_apis_playstore": "Google Play"][img.tag] ?? img.tag
        #if arch(arm64)
        let cpu = "arm64"
        #else
        let cpu = "x86_64"
        #endif
        // Lean device: no SD card, no front/back hardware extras, no skin frame, host GPU.
        return """
        AvdId = \(name)
        avd.ini.displayname = APK Runner
        avd.ini.encoding = UTF-8
        PlayStore.enabled = \(img.tag == "google_apis_playstore" ? "yes" : "no")
        abi.type = \(img.abi)
        hw.cpu.arch = \(cpu)
        hw.cpu.ncore = \(p.cores)
        hw.ramSize = \(ram)
        vm.heapSize = 256
        disk.dataPartition.size = 6G
        fastboot.forceColdBoot = no
        fastboot.forceFastBoot = yes
        fastboot.forceChosenSnapshotBoot = no
        hw.accelerometer = yes
        hw.gyroscope = yes
        hw.audioInput = no
        hw.audioOutput = yes
        hw.battery = yes
        hw.camera.back = emulated
        hw.camera.front = emulated
        hw.dPad = no
        hw.gps = yes
        hw.gpu.enabled = yes
        hw.gpu.mode = host
        hw.initialOrientation = portrait
        hw.keyboard = yes
        hw.lcd.density = \(p.screen.dpi)
        hw.lcd.width = \(p.screen.w)
        hw.lcd.height = \(p.screen.h)
        hw.lcd.vsync = 60
        hw.mainKeys = no
        hw.sdCard = no
        hw.sensors.orientation = yes
        hw.trackBall = no
        image.sysdir.1 = \(img.relPath)
        tag.id = \(img.tag)
        tag.display = \(display)
        showDeviceFrame = no
        skin.name = \(p.screen.w)x\(p.screen.h)
        skin.path = _no_skin
        runtime.network.latency = none
        runtime.network.speed = full
        userdata.useQcow2 = no

        """
    }
}

// MARK: - Trimming the guest

enum Slim {
    /// Consumer Google apps that start at boot and eat ~1 GB of a 2 GB guest while a third-party app runs.
    /// Play services (gms), the launcher, keyboard, WebView, Chrome and the dialer stay.
    static let packages = [
        "com.google.android.googlequicksearchbox", "com.google.android.apps.messaging",
        "com.google.android.apps.wellbeing", "com.google.android.apps.youtube.music",
        "com.google.android.youtube", "com.google.android.gm", "com.google.android.apps.photos",
        "com.google.android.apps.maps", "com.google.android.apps.docs", "com.google.android.contacts",
        "com.google.android.as", "com.google.android.as.oss", "com.google.android.apps.restore",
        "com.google.android.apps.customization.pixel", "com.google.android.apps.wallpaper",
        "com.google.android.apps.wallpaper.nexus", "com.google.android.marvin.talkback",
        "com.google.android.marvin.talkbackoverlay", "com.google.android.projection.gearhead",
        "com.google.android.printservice.recommendation", "com.google.android.feedback",
        "com.google.android.onetimeinitializer", "com.google.android.partnersetup",
        "com.google.android.videos", "com.google.android.music", "com.google.android.apps.tachyon",
        "com.google.android.apps.magazines", "com.google.android.apps.googleassistant",
        "com.google.android.apps.chromecast.app",
    ]

    static let settings = [
        "settings put global window_animation_scale 0.5",
        "settings put global transition_animation_scale 0.5",
        "settings put global animator_duration_scale 0.5",
        "settings put global hidden_api_policy 1",              // old apps that poke hidden APIs keep working
        "settings put global package_verifier_enable 0",
        "settings put global verifier_verify_adb_installs 0",
        "settings put global stay_on_while_plugged_in 7",
    ]
}

// MARK: - Emulator + adb

enum AndroidError: LocalizedError {
    case sdkMissing
    case exited(String)
    case timeout
    case install(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .sdkMissing:
            return "没有找到可用的 Android SDK。需要 emulator、platform-tools 和一个 arm64 系统镜像（装在 ~/Library/Android/sdk 即可，Android Studio 的 SDK Manager 可以装）。"
        case .exited(let tail): return "Android 模拟器意外退出。\n\(tail)"
        case .timeout: return "等待 Android 启动超时。"
        case .install(let why): return why
        case .cancelled: return "已取消。"
        }
    }
}

final class Android {
    let sdk: SDK
    let serial = "emulator-5584"
    private(set) var process: Process?
    var onExit: (() -> Void)?

    // An emulator left running by a launcher that was force-quit; we watch it instead of starting a second one.
    private let lock = NSLock()
    private var _adopted: (pid: pid_t, watch: DispatchSourceProcess)?
    private var adopted: (pid: pid_t, watch: DispatchSourceProcess)? {
        get { lock.lock(); defer { lock.unlock() }; return _adopted }
        set { lock.lock(); defer { lock.unlock() }; _adopted = newValue }
    }

    init(sdk: SDK) { self.sdk = sdk }

    var isRunning: Bool { process?.isRunning == true || adopted != nil }
    private var pid: pid_t? { process?.isRunning == true ? process?.processIdentifier : adopted?.pid }

    /// Picks up an emulator that is already running our AVD. Returns false when there is none.
    @discardableResult
    func adopt() async -> Bool {
        if isRunning { return true }
        let r = await exec(URL(fileURLWithPath: "/usr/bin/pgrep"), ["-f", "qemu-system.* -avd \(AVD.name) "])
        guard let first = r.output.split(whereSeparator: \.isNewline).first, let pid = pid_t(first) else { return false }
        let watch = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        watch.setEventHandler { [weak self] in
            self?.adopted = nil
            self?.onExit?()
        }
        watch.resume()
        adopted = (pid, watch)
        return true
    }

    private var env: [String: String] {
        [
            "ANDROID_SDK_ROOT": sdk.root.path, "ANDROID_HOME": sdk.root.path,
            "ANDROID_AVD_HOME": Paths.avd.path,
            "ANDROID_USER_HOME": Paths.home.path, "ANDROID_EMULATOR_HOME": Paths.home.path,
            "ANDROID_ADB_SERVER_PORT": "5038",   // private adb server, never fights with Android Studio's
        ]
    }

    @discardableResult
    func adb(_ args: [String], device: Bool = true) async -> ExecResult {
        await exec(sdk.adb, (device ? ["-s", serial] : []) + args, env: env)
    }

    @discardableResult
    func shell(_ cmd: String) async -> ExecResult { await adb(["shell", cmd]) }

    func isOnline() async -> Bool {
        await adb(["devices"], device: false).output.contains("\(serial)\tdevice")
    }

    var hasSnapshot: Bool {
        FileManager.default.fileExists(atPath: AVD.dir.appendingPathComponent("snapshots/default_boot").path)
    }

    // MARK: boot

    func boot(profile: Profile, report: @escaping (String) -> Void) async throws {
        if await isOnline() {
            await adopt()
            await tune()
            return
        }

        try AVD.write(sdk: sdk, profile: profile)
        let fm = FileManager.default
        fm.createFile(atPath: Paths.log.path, contents: nil)
        let log = try? FileHandle(forWritingTo: Paths.log)

        let p = Process()
        p.executableURL = sdk.emulator
        p.arguments = ["-avd", AVD.name, "-port", "5584", "-no-boot-anim", "-no-metrics",
                       "-gpu", "host", "-netdelay", "none", "-netspeed", "full"]
        p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = log
        p.standardError = log
        p.terminationHandler = { [weak self] _ in DispatchQueue.main.async { self?.onExit?() } }
        try p.run()
        process = p

        let first = !hasSnapshot
        let started = Date()
        while true {
            if !p.isRunning { throw AndroidError.exited(logTail()) }
            if await shell("getprop sys.boot_completed").text == "1" { break }
            let secs = Int(Date().timeIntervalSince(started))
            if secs > 300 { throw AndroidError.timeout }
            report(first ? "首次启动 Android，约需 1 分钟…（\(secs) 秒）" : "正在恢复 Android…")
            try await Task.sleep(nanoseconds: 400_000_000)
        }
        report("正在优化运行环境…")
        await tune()
    }

    /// One-time trimming (persisted in the guest) plus a per-boot cleanup of leftover UI.
    private func tune() async {
        if await shell("settings get global apkrunner_tuned").text != "1" {
            let installed = Set(await shell("pm list packages").output
                .split(whereSeparator: \.isNewline).map { $0.replacingOccurrences(of: "package:", with: "") })
            var cmds = Slim.packages.filter(installed.contains).map { "pm disable-user --user 0 \($0)" }
            cmds += Slim.settings
            cmds.append("settings put global apkrunner_tuned 1")
            await shell(cmds.joined(separator: "; "))
        }
        await shell("cmd statusbar collapse; wm dismiss-keyguard")
    }

    private func logTail() -> String {
        let text = (try? String(contentsOf: Paths.log, encoding: .utf8)) ?? ""
        return text.split(whereSeparator: \.isNewline).suffix(6).joined(separator: "\n")
    }

    // MARK: install + launch

    func install(_ payload: Payload, confirmReinstall: @escaping (String) async -> Bool) async throws {
        var flags = ["-r", "-t", "-g"]   // replace, allow test builds, pre-grant runtime permissions
        var bypassed = false, downgraded = false, uninstalled = false
        while true {
            let verb = payload.apks.count == 1 ? "install" : "install-multiple"
            let out = await adb([verb] + flags + payload.apks.map(\.path)).output
            if out.contains("Success") { break }

            if out.contains("INSTALL_FAILED_DEPRECATED_SDK_VERSION"), !bypassed {
                bypassed = true; flags.append("--bypass-low-target-sdk-block"); continue
            }
            if out.contains("INSTALL_FAILED_VERSION_DOWNGRADE"), !downgraded {
                downgraded = true; flags.append("-d"); continue
            }
            if out.contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE") || out.contains("INSTALL_FAILED_SHARED_USER_INCOMPATIBLE"),
               !uninstalled {
                guard await confirmReinstall(payload.info.package) else { throw AndroidError.cancelled }
                uninstalled = true
                await adb(["uninstall", payload.info.package])
                continue
            }
            throw AndroidError.install(explain(out, payload.info))
        }

        if !payload.obbs.isEmpty {
            let dir = "/sdcard/Android/obb/\(payload.info.package)"
            await shell("mkdir -p \(dir)")
            for obb in payload.obbs { await adb(["push", obb.path, "\(dir)/\(obb.lastPathComponent)"]) }
        }
    }

    private func explain(_ out: String, _ info: APKInfo) -> String {
        let code = out.range(of: "INSTALL_[A-Z_]+", options: .regularExpression).map { String(out[$0]) } ?? ""
        switch code {
        case "INSTALL_FAILED_NO_MATCHING_ABIS":
            let have = info.abis.isEmpty ? "未知" : info.abis.joined(separator: "、")
            return "这个应用的原生库架构（\(have)）和本机不匹配。Apple 芯片只能运行 arm64-v8a，不支持 32 位 ARM（armeabi-v7a），请换一个带 arm64 的版本。"
        case "INSTALL_FAILED_OLDER_SDK":
            return "这个应用要求 Android API \(info.minSDK) 或更高，当前系统镜像 API 为 \(sdk.image.api)。需要在 SDK Manager 里装更新的 arm64 镜像。"
        case "INSTALL_FAILED_INSUFFICIENT_STORAGE":
            return "Android 内部存储已满。可以在菜单里选择“重置 Android 数据…”。"
        case let c where c.hasPrefix("INSTALL_PARSE_FAILED"):
            return "APK 文件已损坏或签名无效（\(c)）。"
        default:
            return out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Returns false when the app has no launchable screen.
    func launch(_ info: APKInfo) async -> Bool {
        var ok = false
        if let activity = info.launcher {
            let out = await shell("am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n '\(info.package)/\(activity)'").output
            ok = !out.contains("Error type") && !out.contains("Error:") && !out.contains("Exception")
        }
        if !ok {
            ok = await shell("monkey -p \(info.package) -c android.intent.category.LAUNCHER 1").output.contains("Events injected: 1")
        }
        await shell("cmd statusbar collapse")
        return ok
    }

    // MARK: stop

    /// `emu kill` makes the emulator save its quick-boot snapshot first, so the next start takes seconds.
    func stop() async {
        var online = await isOnline()
        guard isRunning || online else { return }
        await adb(["emu", "kill"])
        for _ in 0..<80 {
            online = await isOnline()
            if !isRunning, !online { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        if isRunning, let p = pid { kill(p, SIGTERM) }
        await adb(["kill-server"], device: false)
    }

    @MainActor func bringToFront() {
        guard let p = pid, let target = NSRunningApplication(processIdentifier: p) else { return }
        if #available(macOS 14.0, *) {
            NSApp.yieldActivation(to: target)
            target.activate()
        } else {
            target.activate(options: [.activateIgnoringOtherApps])
        }
    }
}
