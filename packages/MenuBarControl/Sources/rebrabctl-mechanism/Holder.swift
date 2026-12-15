import AppKit
import Darwin
import Foundation
import MenuBarControl
import MenuBarControlCore

/// Assessment mode lasts only while a process holds the assertion, so the CLI keeps it in a detached holder
/// process. Commands change `assessment.json`; the holder applies each new generation and acknowledges it in
/// `assessment-applied.json`. The holder exits (releasing everything) when nothing is hidden.
struct AssessmentState: Codable, Equatable {
    var generation = 0
    /// Standard hiding: apps hidden from an allow-list of everything running.
    var hidden: [String] = []
    /// Apps shown for a moment by `present`, with the CLI process presenting them: the holder drops an entry
    /// whose process died, so a killed `present` never leaves an app revealed.
    var presenting: [Presenting] = []

    struct Presenting: Codable, Equatable {
        var bundleID: String
        var owner: ProcessIdentity
    }
    /// Direct assessment mode (`assess on --allow`): only these apps.
    var explicitAllow: [String]?
    var systemItems: [Int] = AssessmentSystemItem.allCases.map(\.rawValue)

    var isNeeded: Bool { explicitAllow != nil || !hidden.isEmpty }

    static var url: URL { State.directory.appendingPathComponent("assessment.json") }
    static var appliedURL: URL { State.directory.appendingPathComponent("assessment-applied.json") }
    static var holderURL: URL { State.directory.appendingPathComponent("holder.json") }

    static func load() -> AssessmentState {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(AssessmentState.self, from: $0) } ?? AssessmentState()
    }

    func save() throws {
        try AtomicFile.write(try JSONEncoder().encode(self), to: Self.url)
    }
}

struct AppliedState: Codable {
    var generation: Int
    var at: Date
    var allowCount: Int
    var error: String?

    static func load() -> AppliedState? {
        (try? Data(contentsOf: AssessmentState.appliedURL)).flatMap { try? JSONDecoder().decode(AppliedState.self, from: $0) }
    }
}

enum Holder {
    static func record() -> ProcessIdentity? {
        (try? Data(contentsOf: AssessmentState.holderURL)).flatMap { try? JSONDecoder().decode(ProcessIdentity.self, from: $0) }
    }

    static func live() -> ProcessIdentity? {
        guard let record = record(), record.isAlive else { return nil }
        return record
    }

    /// Changes the state, makes sure a holder runs if needed, and waits until the holder applied it.
    @discardableResult
    static func update(_ change: (inout AssessmentState) -> Void, timeout: TimeInterval = 5) throws -> AppliedState? {
        // The read-modify-write holds the shared mechanism lock; waiting for the holder does not.
        let state: AssessmentState = try MechanismLock.shared.withLock {
            var state = AssessmentState.load()
            change(&state)
            state.generation += 1
            try state.save()
            return state
        }
        if state.isNeeded, live() == nil { try spawn() }
        guard let holder = live() ?? waitForHolder(timeout: 2) else {
            if state.isNeeded { throw CLIError(code: .failure, message: "the assessment holder did not start") }
            return nil
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let applied = AppliedState.load(), applied.generation >= state.generation {
                if let error = applied.error { throw CLIError(code: .failure, message: error) }
                return applied
            }
            if !state.isNeeded, !holder.isAlive { return nil }
            usleep(10_000)
        }
        throw CLIError(code: .failure, message: "the assessment holder did not apply the change in \(timeout) s")
    }

    static func waitForHolder(timeout: TimeInterval) -> ProcessIdentity? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let holder = live() { return holder }
            usleep(10_000)
        }
        return nil
    }

    static func spawn() throws {
        let executable = currentExecutablePath()
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(executable), strdup("_hold"), nil]
        defer { argv.forEach { free($0) } }
        let result = posix_spawn(&pid, executable, &actions, &attributes, argv, environ)
        guard result == 0 else { throw CLIError(code: .failure, message: "could not start the assessment holder (\(result))") }
    }

    /// Stops the recorded holder after checking it is the same process (PID, start time, executable).
    static func stop(timeout: TimeInterval = 3) -> Bool {
        guard let holder = live() else { return false }
        kill(holder.pid, SIGTERM)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, holder.isAlive { usleep(10_000) }
        return !holder.isAlive
    }

    /// The holder process: applies state generations until nothing needs hiding.
    @MainActor
    static func run() -> Never {
        try? State.ensureDirectory()
        if let other = live(), other.pid != getpid() { exit(0) }
        guard let me = ProcessIdentity.of(getpid()),
              (try? AtomicFile.write(JSONEncoder().encode(me), to: AssessmentState.holderURL)) != nil else { exit(1) }
        _ = NSApplication.shared
        let hiding = StandardHiding()
        hiding.observeLaunches()

        func finish() -> Never {
            hiding.stop()
            if record() == me { try? FileManager.default.removeItem(at: AssessmentState.holderURL) }
            exit(0)
        }
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        var sources: [any DispatchSourceSignal] = []
        for number in [SIGTERM, SIGINT, SIGHUP] {
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { finish() } }
            source.resume()
            sources.append(source)
        }

        Task { @MainActor in
            var applied = -1
            var tick = 0
            while true {
                var state = AssessmentState.load()
                let stale = state.presenting.filter { !$0.owner.isAlive }
                if !stale.isEmpty {
                    // A `present` died before hiding its app again.
                    _ = try? MechanismLock.shared.withLock(timeout: 1) {
                        var fresh = AssessmentState.load()
                        fresh.presenting.removeAll { entry in stale.contains(entry) }
                        fresh.generation += 1
                        try fresh.save()
                    }
                    state = AssessmentState.load()
                }
                if !state.isNeeded {
                    let ack = AppliedState(generation: state.generation, at: Date(), allowCount: 0, error: nil)
                    try? AtomicFile.write(JSONEncoder().encode(ack), to: AssessmentState.appliedURL)
                    finish()
                }
                if state.generation != applied {
                    var failure: String?
                    do {
                        try await hiding.configure(
                            hidden: Set(state.hidden), presenting: Set(state.presenting.map(\.bundleID)), explicitAllow: state.explicitAllow,
                            systemItems: state.systemItems.compactMap(AssessmentSystemItem.init(rawValue:)))
                    } catch {
                        failure = String(describing: error)
                    }
                    let ack = AppliedState(generation: state.generation, at: Date(), allowCount: hiding.allowList().count, error: failure)
                    try? AtomicFile.write(JSONEncoder().encode(ack), to: AssessmentState.appliedURL)
                    applied = state.generation
                } else if tick % 20 == 0 {
                    try? await hiding.apply()
                }
                tick += 1
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        withExtendedLifetime(sources) { RunLoop.main.run() }
        exit(0)
    }
}
