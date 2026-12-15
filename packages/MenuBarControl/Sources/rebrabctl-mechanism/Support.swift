import Darwin
import Foundation
import MenuBarControl
import MenuBarControlCore

enum ExitCode: Int32 {
    case ok = 0
    case failure = 1
    case usage = 2
    case unsupported = 3
    case notPermitted = 4
}

struct CLIError: Error, CustomStringConvertible {
    var code: ExitCode
    var message: String
    var description: String { message }

    static func usage(_ message: String) -> CLIError { CLIError(code: .usage, message: message) }
}

/// Minimal argument reader: positionals plus `--flag` and `--option value`.
struct Arguments {
    private(set) var positionals: [String] = []
    private var options: [String: String] = [:]
    private var flags: Set<String> = []

    init(_ raw: [String], valued: Set<String>) throws {
        var index = 0
        while index < raw.count {
            let arg = raw[index]
            if arg.hasPrefix("--") {
                let name = String(arg.dropFirst(2))
                if valued.contains(name) {
                    guard index + 1 < raw.count else { throw CLIError.usage("--\(name) needs a value") }
                    options[name] = raw[index + 1]
                    index += 1
                } else {
                    flags.insert(name)
                }
            } else {
                positionals.append(arg)
            }
            index += 1
        }
    }

    func flag(_ name: String) -> Bool { flags.contains(name) }
    func option(_ name: String) -> String? { options[name] }
    func list(_ name: String) -> [String]? {
        options[name].map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    }
}

func parseKey(_ text: String) -> ItemKey {
    if text.hasPrefix(ItemKey.statusPrefix) || text.hasPrefix(ItemKey.modulePrefix) { return ItemKey(text) }
    if text.contains(ItemKey.separator) { return ItemKey(ItemKey.statusPrefix + text) }
    return ItemKey(text)
}

func fmt(_ value: Double?) -> String { value.map { String(format: "%g", $0) } ?? "-" }
func ms(_ seconds: TimeInterval?) -> String { seconds.map { String(format: "%.0f ms", $0 * 1000) } ?? "timeout" }

func printJSON(_ value: some Encodable) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    FileHandle.standardOutput.write(try encoder.encode(value))
    print()
}

func stderr(_ text: String) {
    FileHandle.standardError.write((text + "\n").data(using: .utf8)!)
}

// MARK: - State directory and locking

enum State {
    static var directory: URL {
        if let override = ProcessInfo.processInfo.environment["REBRAB_MECHANISM_STATE_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Rebrab/rebrabctl-mechanism", isDirectory: true)
    }

    static func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

}

// MARK: - Process identity

struct ProcessIdentity: Codable, Equatable {
    var pid: Int32
    var startSeconds: UInt64
    var startMicros: UInt64
    var executable: String

    static func of(_ pid: Int32) -> ProcessIdentity? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, let path = executablePath(pid) else { return nil }
        return ProcessIdentity(pid: pid, startSeconds: info.pbi_start_tvsec, startMicros: info.pbi_start_tvusec, executable: path)
    }

    static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Whether this exact process (same PID, start time and executable) is still alive.
    var isAlive: Bool { ProcessIdentity.of(pid) == self }
}

func currentExecutablePath() -> String {
    var size: UInt32 = 4096
    var buffer = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&buffer, &size) == 0 else { return CommandLine.arguments[0] }
    let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    return (path as NSString).resolvingSymlinksInPath
}
