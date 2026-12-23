import AppKit
import UniformTypeIdentifiers

// MARK: - Drop target

final class DropView: NSView {
    var onDrop: (([URL]) -> Void)?
    var onClick: (() -> Void)?
    private var hot = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSRect(x: 16, y: 16, width: bounds.width - 32, height: bounds.height - 16 - 38)
        let path = NSBezierPath(roundedRect: box, xRadius: 16, yRadius: 16)
        path.lineWidth = 1.5
        path.setLineDash([6, 4], count: 2, phase: 0)
        if hot {
            NSColor.controlAccentColor.withAlphaComponent(0.10).setFill()
            path.fill()
            NSColor.controlAccentColor.setStroke()
        } else {
            NSColor.tertiaryLabelColor.setStroke()
        }
        path.stroke()
    }

    private func apks(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { APK.supported.contains($0.pathExtension.lowercased()) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        hot = !apks(sender).isEmpty
        return hot ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { hot = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hot = false
        let files = apks(sender)
        guard !files.isEmpty else { return false }
        onDrop?(files)
        return true
    }
    override func mouseUp(with event: NSEvent) { onClick?() }
}

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var window: NSWindow!
    private let drop = DropView()
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "把 APK 拖到这里")
    private let hint = NSTextField(labelWithString: "也可以点击选择文件 · 支持 .apk .xapk .apks .apkm")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let bar = NSProgressIndicator()

    private var android: Android?
    private var busy = false
    private var ready = false
    private var queued: [URL] = []

    // MARK: lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
        ready = true
        let cli = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
            .filter { APK.supported.contains($0.pathExtension.lowercased()) }
        handle(queued + cli)
        queued = []
        if !busy { window.makeKeyAndOrderFront(nil) }
        Task { await adoptRunning() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter { APK.supported.contains($0.pathExtension.lowercased()) }
        if ready { handle(files) } else { queued += files }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(android?.isRunning ?? false)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let a = android, a.isRunning else { return .terminateNow }
        present("正在保存并关闭 Android…", working: true)
        window.makeKeyAndOrderFront(nil)
        Task {
            await a.stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: window

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 270),
                          styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "APK Runner"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.center()

        icon.image = NSImage(systemSymbolName: "arrow.down.app", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 44, weight: .light))
        icon.contentTintColor = .secondaryLabelColor

        title.font = .systemFont(ofSize: 17, weight: .semibold)
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.alignment = .center
        status.isHidden = true
        bar.style = .bar
        bar.controlSize = .small
        bar.isIndeterminate = true
        bar.isHidden = true

        let stack = NSStackView(views: [icon, title, hint, bar, status])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(14, after: hint)
        stack.translatesAutoresizingMaskIntoConstraints = false
        drop.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: drop.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: drop.centerYAnchor, constant: -10),
            stack.widthAnchor.constraint(equalToConstant: 300),
            bar.widthAnchor.constraint(equalToConstant: 220),
            status.widthAnchor.constraint(equalToConstant: 300),
        ])

        drop.onDrop = { [weak self] in self?.handle($0) }
        drop.onClick = { [weak self] in self?.pickFile() }
        window.contentView = drop
    }

    private func present(_ text: String, working: Bool) {
        status.stringValue = text
        status.isHidden = text.isEmpty
        if working { bar.isHidden = false; bar.startAnimation(nil) } else { bar.stopAnimation(nil); bar.isHidden = true }
    }

    // MARK: menu

    private func buildMenu() {
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(); main.addItem(item)
            let m = NSMenu(title: title); item.submenu = m
            return m
        }
        func add(_ m: NSMenu, _ title: String, _ action: Selector, _ key: String = "", tag: Int = 0) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            item.tag = tag
            m.addItem(item)
        }

        let app = submenu("APK Runner")
        app.addItem(withTitle: "关于 APK Runner", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏 APK Runner", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: "退出 APK Runner", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu("文件")
        add(file, "打开 APK…", #selector(pickFileAction), "o")

        let droid = submenu("Android")
        let perf = NSMenu(title: "性能档位")
        for p in Profile.allCases { add(perf, p.title, #selector(chooseProfile(_:)), tag: 100 + p.rawValue) }
        let perfItem = NSMenuItem(title: "性能档位", action: nil, keyEquivalent: "")
        perfItem.submenu = perf
        droid.addItem(perfItem)
        droid.addItem(.separator())
        add(droid, "停止 Android", #selector(stopAndroid), tag: 1)
        add(droid, "重置 Android 数据…", #selector(resetAndroid), tag: 2)
        droid.addItem(.separator())
        add(droid, "在 Finder 中显示数据文件夹", #selector(revealData))
        add(droid, "显示模拟器日志", #selector(revealLog))

        let win = submenu("窗口")
        win.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.windowsMenu = win
        NSApp.mainMenu = main
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.tag {
        case 100...102:
            item.state = item.tag - 100 == Profile.current.rawValue ? .on : .off
            return true
        case 1: return android?.isRunning ?? false
        case 2: return !busy
        default: return true
        }
    }

    @objc private func pickFileAction() { pickFile() }

    private func pickFile() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = APK.supported.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.message = "选择要运行的 APK"
        if panel.runModal() == .OK { handle(panel.urls) }
    }

    @objc private func chooseProfile(_ sender: NSMenuItem) {
        Profile.current = Profile(rawValue: sender.tag - 100) ?? .light
        if android?.isRunning == true {
            notify("已切换档位", "下次启动 Android 时生效（菜单 ▸ Android ▸ 停止 Android）。")
        }
    }

    @objc private func stopAndroid() {
        guard let a = android, !busy else { return }
        busy = true
        window.makeKeyAndOrderFront(nil)
        present("正在保存并关闭 Android…", working: true)
        Task {
            await a.stop()
            busy = false
            present("Android 已关闭", working: false)
        }
    }

    @objc private func resetAndroid() {
        let alert = NSAlert()
        alert.messageText = "重置 Android 数据？"
        alert.informativeText = "会关闭 Android，并删除里面装过的应用和它们的数据。APK 文件本身不受影响。"
        alert.addButton(withTitle: "重置")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        busy = true
        window.makeKeyAndOrderFront(nil)
        present("正在重置…", working: true)
        Task {
            await android?.stop()
            try? FileManager.default.removeItem(at: AVD.dir)
            busy = false
            present("已重置，下次启动会重新初始化", working: false)
        }
    }

    @objc private func revealData() {
        try? FileManager.default.createDirectory(at: Paths.root, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([Paths.root])
    }

    @objc private func revealLog() {
        if FileManager.default.fileExists(atPath: Paths.log.path) {
            NSWorkspace.shared.activateFileViewerSelecting([Paths.log])
        } else {
            notify("还没有日志", "启动过一次 Android 之后才会有。")
        }
    }

    // MARK: pipeline

    private func handle(_ files: [URL]) {
        guard !files.isEmpty else { return }
        guard !busy else { NSSound.beep(); return }
        busy = true
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "Starting Android")
        Task {
            defer { ProcessInfo.processInfo.endActivity(activity); busy = false }
            do {
                try await run(files)
            } catch AndroidError.cancelled {
                present("", working: false)
            } catch {
                present("", working: false)
                fail(error)
            }
        }
    }

    private func run(_ files: [URL]) async throws {
        guard let sdk = SDKLocator.locate() else { throw AndroidError.sdkMissing }
        if android == nil || android?.sdk.root != sdk.root { android = makeAndroid(sdk) }
        let droid = android!
        try? FileManager.default.createDirectory(at: Paths.tmp, withIntermediateDirectories: true)

        var payloads: [Payload] = []
        for file in files {
            present("读取 \(file.lastPathComponent)…", working: true)
            payloads.append(try await Task.detached { try APK.prepare(file) }.value)
        }
        defer { payloads.forEach { $0.cleanup() } }

        try await droid.boot(profile: .current) { [weak self] text in
            DispatchQueue.main.async { self?.present(text, working: true) }
        }

        for p in payloads {
            present("正在安装 \(p.info.package)…", working: true)
            try await droid.install(p) { [weak self] pkg in self?.askUninstall(pkg) ?? false }
        }

        guard let last = payloads.last else { return }
        present("正在打开应用…", working: true)
        let launched = await droid.launch(last.info)
        present("", working: false)
        if launched {
            droid.bringToFront()
            try? await Task.sleep(nanoseconds: 700_000_000)
            window.orderOut(nil)
        } else {
            notify("已安装，但没有可打开的界面", "\(last.info.package) 没有声明启动入口，可以在 Android 的应用列表里查看。")
            droid.bringToFront()
        }
    }

    private func makeAndroid(_ sdk: SDK) -> Android {
        let a = Android(sdk: sdk)
        a.onExit = { [weak self] in self?.emulatorExited() }
        return a
    }

    /// If Android survived a previous launcher, take it over so Quit / Stop still save its state.
    private func adoptRunning() async {
        guard android == nil, let sdk = SDKLocator.locate() else { return }
        let a = makeAndroid(sdk)
        if await a.adopt(), android == nil { android = a }
    }

    private func emulatorExited() {
        guard !busy else { return }
        present("Android 已关闭", working: false)
        window.orderFrontRegardless()
    }

    // MARK: alerts

    private func askUninstall(_ pkg: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "签名与已安装的版本不同"
        alert.informativeText = "\(pkg) 已经装过，但签名不一样，无法直接覆盖。卸载旧版本（会清除它的数据）再安装吗？"
        alert.addButton(withTitle: "卸载并安装")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func notify(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    private func fail(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "没能运行这个应用"
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.informativeText = text.count > 700 ? String(text.prefix(700)) + "…" : text
        alert.addButton(withTitle: "好")
        if FileManager.default.fileExists(atPath: Paths.log.path) { alert.addButton(withTitle: "查看日志") }
        window.makeKeyAndOrderFront(nil)
        if alert.runModal() == .alertSecondButtonReturn { revealLog() }
    }
}

@main
enum Entry {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}
