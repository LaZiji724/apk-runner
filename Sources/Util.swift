import Foundation

enum Paths {
    static let root = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/APKRunner", isDirectory: true)
    static let avd = root.appendingPathComponent("avd", isDirectory: true)
    static let home = root.appendingPathComponent("home", isDirectory: true)
    static let tmp = root.appendingPathComponent("tmp", isDirectory: true)
    static let log = root.appendingPathComponent("emulator.log")
}

struct ExecResult {
    let status: Int32
    let output: String
    var text: String { output.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Runs a tool to completion. Output goes through a temp file rather than a pipe:
/// adb forks a background server that inherits the pipe and would keep a reader waiting forever.
func exec(_ exe: URL, _ args: [String], env: [String: String] = [:]) async -> ExecResult {
    await withCheckedContinuation { (cont: CheckedContinuation<ExecResult, Never>) in
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let out = fm.temporaryDirectory.appendingPathComponent("apkrunner-\(UUID().uuidString).out")
            fm.createFile(atPath: out.path, contents: nil)
            let sink = try? FileHandle(forWritingTo: out)
            defer { try? sink?.close(); try? fm.removeItem(at: out) }

            let p = Process()
            p.executableURL = exe
            p.arguments = args
            p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = sink
            p.standardError = sink
            do {
                try p.run()
                p.waitUntilExit()
                let text = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
                cont.resume(returning: ExecResult(status: p.terminationStatus, output: text))
            } catch {
                cont.resume(returning: ExecResult(status: -1, output: "\(error)"))
            }
        }
    }
}

/// Blocking helper for short, pipe-safe tools (unzip) where the raw bytes matter.
func execSync(_ path: String, _ args: [String]) -> (status: Int32, data: Data) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, Data()) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, data)
}
