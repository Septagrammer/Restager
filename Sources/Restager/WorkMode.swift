import AppKit

enum WorkMode: String, CaseIterable {
    case home = "Home", work = "Work"
}

enum WorkModeApp: String, CaseIterable {
    case idea = "IDEA", toolbox = "JetBrains Toolbox", slack = "Slack"

    var bundleIDs: [String] {
        switch self {
        case .idea: return ["com.jetbrains.intellij-EAP", "com.jetbrains.intellij", "com.jetbrains.intellij.ce"]
        case .toolbox: return ["com.jetbrains.toolbox"]
        case .slack: return ["com.tinyspeck.slackmacgap"]
        }
    }

    static func from(bundleID: String) -> Self? {
        allCases.first { $0.bundleIDs.contains(bundleID) }
    }
}

struct WorkModeProcess {
    let pid: pid_t
    let app: WorkModeApp
    let url: URL?
}

/// All callbacks arrive on the main queue. Tests replace only the OS boundary.
protocol WorkModeAccess {
    func running() -> [WorkModeProcess]
    func applicationURL(for app: WorkModeApp, preferred: URL?) -> URL?
    func terminate(_ process: WorkModeProcess) -> Bool
    func launch(_ url: URL, app: WorkModeApp, completion: @escaping (String?) -> Void)
}

struct NativeWorkModeAccess: WorkModeAccess {
    func running() -> [WorkModeProcess] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard let id = app.bundleIdentifier, let role = WorkModeApp.from(bundleID: id),
                  !app.isTerminated else { return nil }
            return WorkModeProcess(pid: app.processIdentifier, app: role, url: app.bundleURL)
        }
    }

    func applicationURL(for app: WorkModeApp, preferred: URL?) -> URL? {
        if let preferred, let id = Bundle(url: preferred)?.bundleIdentifier, app.bundleIDs.contains(id) { return preferred }
        for id in app.bundleIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
               let actual = Bundle(url: url)?.bundleIdentifier, app.bundleIDs.contains(actual) { return url }
        }
        return nil
    }

    func terminate(_ process: WorkModeProcess) -> Bool {
        guard let live = NSRunningApplication(processIdentifier: process.pid), !live.isTerminated else { return true }
        guard let id = live.bundleIdentifier, WorkModeApp.from(bundleID: id) == process.app else { return false }
        return live.terminate() // Never forceTerminate: apps own save/confirmation dialogs.
    }

    func launch(_ url: URL, app: WorkModeApp, completion: @escaping (String?) -> Void) {
        guard let id = Bundle(url: url)?.bundleIdentifier, app.bundleIDs.contains(id) else {
            completion("The installed application changed. Retry switching to Work.")
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            DispatchQueue.main.async { completion(error?.localizedDescription) }
        }
    }
}

final class WorkModeController {
    enum State: Equatable {
        case home, work, mixed, switching(WorkMode)

        var title: String {
            switch self {
            case .home: return "Mode: Home"
            case .work: return "Mode: Work"
            case .mixed: return "Mode: Mixed"
            case .switching(let mode): return "Switching to \(mode.rawValue)..."
            }
        }
    }

    private struct Operation {
        let id: UUID
        let mode: WorkMode
        let deadline: TimeInterval
        var stableSince: TimeInterval?
    }
    private let access: WorkModeAccess
    private let clock: () -> TimeInterval
    private let automaticallyPoll: Bool
    private var operation: Operation?
    private var timer: Timer?
    private var rememberedURLs: [WorkModeApp: URL] = [:]
    private(set) var state: State = .mixed
    private(set) var lastError: String?
    var isBusy: Bool { operation != nil }
    var onChange: (() -> Void)?
    var onResult: ((String) -> Void)?

    init(access: WorkModeAccess = NativeWorkModeAccess(),
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         automaticallyPoll: Bool = true) {
        self.access = access
        self.clock = clock
        self.automaticallyPoll = automaticallyPoll
        refresh()
    }

    func refresh() {
        guard !isBusy else { return }
        let live = access.running()
        remember(live)
        if live.isEmpty { state = .home }
        else if Set(live.map(\.app)) == Set(WorkModeApp.allCases) { state = .work }
        else { state = .mixed }
    }

    func setMode(_ mode: WorkMode) {
        guard !isBusy else { return }
        let live = access.running()
        remember(live)
        // Resolve the whole launch set before changing anything. Never launch
        // an arbitrary replacement when a target installation cannot be found.
        var launches: [(WorkModeApp, URL)] = []
        if mode == .work {
            for app in WorkModeApp.allCases where !live.contains(where: { $0.app == app }) {
                guard let url = access.applicationURL(for: app, preferred: rememberedURLs[app]) else {
                    fail("Work incomplete: \(app.rawValue) is not installed or could not be found.")
                    return
                }
                launches.append((app, url))
            }
        }
        let id = UUID()
        operation = Operation(id: id, mode: mode, deadline: clock() + 30)
        lastError = nil
        state = .switching(mode)
        onChange?()
        if mode == .home {
            var refused: [String] = []
            for process in live {
                if !access.terminate(process) { refused.append(process.app.rawValue) }
            }
            if !refused.isEmpty {
                fail("Home incomplete: \(refused.joined(separator: ", ")) refused to quit. Finish its dialogs and retry Home.")
                return
            }
        } else {
            for (app, url) in launches {
                guard operation?.id == id else { return }
                access.launch(url, app: app) { [weak self] error in
                    guard let self, self.operation?.id == id, let error else { return }
                    self.fail("Work incomplete: \(app.rawValue): \(error)")
                }
            }
        }
        guard operation?.id == id else { return }
        if automaticallyPoll {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.poll() }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        poll()
    }

    func poll() {
        guard var pending = operation else { return }
        let live = access.running()
        let roles = Set(live.map(\.app))
        if clock() >= pending.deadline {
            let remaining = WorkModeApp.allCases.filter { pending.mode == .home ? roles.contains($0) : !roles.contains($0) }
                .map(\.rawValue).joined(separator: ", ")
            fail(remaining.isEmpty ? "\(pending.mode.rawValue) verification timed out. Retry switching modes."
                : "\(pending.mode.rawValue) incomplete: \(remaining). Check application dialogs and retry.")
            return
        }
        let complete = pending.mode == .home ? live.isEmpty : roles == Set(WorkModeApp.allCases)
        if complete {
            if pending.stableSince == nil { pending.stableSince = clock() }
            if clock() - pending.stableSince! >= 1 {
                let mode = pending.mode
                stop()
                refresh()
                onChange?()
                onResult?("\(mode.rawValue) mode is ready.")
                return
            }
        } else { pending.stableSince = nil }
        operation = pending
    }

    private func remember(_ processes: [WorkModeProcess]) {
        for process in processes {
            if let url = process.url { rememberedURLs[process.app] = url }
        }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        operation = nil
    }

    private func fail(_ message: String) {
        stop()
        lastError = message
        refresh()
        onChange?()
        onResult?(message)
    }

    deinit { timer?.invalidate() }
}
