import Foundation

/// Everything the browser build monitor remembers between checks. Kept in UserDefaults as JSON.
///
/// The token is never stored here: it lives only in the app bundle's BuildDetails.plist.
struct BrowserBuildMonitorState: Codable, Equatable {
    struct Event: Codable, Equatable {
        let date: Date
        let message: String
    }

    struct TrackedProblem: Codable, Equatable {
        var problem: BrowserBuildProblem
        /// When the monitor first saw this problem (the problem's own `since` may be earlier).
        var firstSeen: Date
    }

    var lastCheckAt: Date?
    var lastCheckSucceeded: Bool?
    var lastCheckError: String?
    /// When reads started failing (401, 404, 403...), for the 5-day rule on reaching GitHub.
    var readFailingSince: Date?
    var nextCheckAt: Date?

    var workflowState: String?
    var lastBuiltAt: Date?
    var lastBuiltRunURL: String?
    /// Classified runs, newest first, as of the last successful check.
    var reports: [BrowserBuildRunReport] = []

    var pendingAction: BrowserBuildPendingAction?
    var lastActionAt: Date?
    var lastActionDescription: String?
    /// Runs the monitor cancelled because they waited too long for a runner. Kept so the
    /// classifier counts them as runner shortages, not as a person cancelling.
    var monitorCancelledRunIDs: [Int] = []

    var problems: [TrackedProblem] = []
    var lastNotifiedProblemKey: String?
    /// The `##[error]` lines and tail of the newest failed job's log.
    var errorExcerpt: String?
    var errorExcerptRunID: Int?

    var tokenExpiresAt: Date?
    /// The user can switch off the parts that change the repository and keep only the watching.
    var automaticMaintenanceEnabled = true

    var events: [Event] = []

    mutating func log(_ message: String, at date: Date) {
        events.insert(Event(date: date, message: message), at: 0)
        if events.count > 20 { events.removeLast(events.count - 20) }
    }

    /// The problem to show first.
    var primaryProblem: BrowserBuildProblem? {
        let order: [BrowserBuildProblem.Kind] = [.cannotReachRepository, .workflowDisabled, .buildFailing, .noRecentBuild]
        return problems.map(\.problem).min { a, b in
            (order.firstIndex(of: a.kind) ?? 99) < (order.firstIndex(of: b.kind) ?? 99)
        }
    }
}

protocol BrowserBuildStateStore: Sendable {
    func load() -> BrowserBuildMonitorState
    func save(_ state: BrowserBuildMonitorState)
}

struct UserDefaultsBrowserBuildStateStore: BrowserBuildStateStore, @unchecked Sendable {
    static let key = "Trio.browserBuildMonitor.state"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> BrowserBuildMonitorState {
        guard let data = defaults.data(forKey: Self.key) else { return BrowserBuildMonitorState() }
        return (try? JSONDecoder().decode(BrowserBuildMonitorState.self, from: data)) ?? BrowserBuildMonitorState()
    }

    func save(_ state: BrowserBuildMonitorState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
