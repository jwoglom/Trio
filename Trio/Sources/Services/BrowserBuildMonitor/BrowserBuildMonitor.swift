import Foundation
import UserNotifications

/// Shows or clears the "Browser Build needs attention" notification. A protocol so tests can count posts.
protocol BrowserBuildNotifier: Sendable {
    func post(problem: BrowserBuildProblem) async
    func clear() async
}

struct UserNotificationBrowserBuildNotifier: BrowserBuildNotifier {
    static let identifier = "Trio.browserBuildMonitor.needsAttention"
    static let userInfoKey = "trio.browserBuildMonitor"

    func post(problem: BrowserBuildProblem) async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Browser Build needs attention")
        content.body = String(
            localized: "There may be an issue with your Trio Browser Build which is blocking it from automatically updating Trio. Click for more details"
        )
        content.sound = .default
        content.userInfo = [Self.userInfoKey: problem.kind.rawValue]
        let request = UNNotificationRequest(identifier: Self.identifier, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            warning(.lifecycle, "Browser build monitor could not post its notification: \(error.localizedDescription)")
        }
    }

    func clear() async {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
        center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
    }
}

/// Keeps an eye on the GitHub Actions workflow that builds this copy of Trio.
///
/// - Watch-only (no token in the build): reads the public fork's workflow state and runs, and tells
///   the user when the build workflow is disabled or no build has succeeded for a long time.
/// - Maintenance (token in the build, switch on): also turns a disabled workflow back on, starts a
///   build when the last good one is over 7 days old, re-runs builds that GitHub could not find a
///   macOS runner for, and cancels runs that have waited for a runner for 6 hours. Everything it
///   starts is timed outside US business hours with random jitter (see `BrowserBuildSchedule`).
///
/// Nothing here touches dosing, the pump, the CGM or Core Data. It runs from app launch, every
/// foreground transition, and a 15-minute in-process timer; each of those only does work when a
/// check is due. iOS does not guarantee any of them run at a particular time.
actor BrowserBuildMonitor {
    static let shared = BrowserBuildMonitor(
        configuration: BrowserBuildConfiguration.fromBundle(),
        store: UserDefaultsBrowserBuildStateStore(),
        notifier: UserNotificationBrowserBuildNotifier()
    )

    enum Reason: String {
        case launch
        case foreground
        case timer
        case user
    }

    static let checkInterval: TimeInterval = 7 * 24 * 60 * 60
    static let followUpInterval: TimeInterval = 24 * 60 * 60
    static let afterActionInterval: TimeInterval = 2 * 60 * 60
    static let whileRunningInterval: TimeInterval = 60 * 60
    static let afterNetworkErrorInterval: TimeInterval = 60 * 60
    static let readFailureAlertAfter: TimeInterval = 5 * 24 * 60 * 60
    static let runsToRead = 20
    static let runsToClassify = 10

    nonisolated let configuration: BrowserBuildConfiguration?
    private let api: BrowserBuildGitHubAPI?
    private let store: BrowserBuildStateStore
    private let notifier: BrowserBuildNotifier
    private let now: @Sendable () -> Date
    private var generator: BrowserBuildRandomSource

    private var state: BrowserBuildMonitorState
    private var isEvaluating = false
    private var timer: DispatchTimer?

    init(
        configuration: BrowserBuildConfiguration?,
        api: BrowserBuildGitHubAPI? = nil,
        store: BrowserBuildStateStore,
        notifier: BrowserBuildNotifier,
        now: @escaping @Sendable () -> Date = { Date() },
        generator: any RandomNumberGenerator = SystemRandomNumberGenerator()
    ) {
        self.configuration = configuration
        if let api {
            self.api = api
        } else if let configuration {
            self.api = GitHubActionsClient(configuration: configuration)
        } else {
            self.api = nil
        }
        self.store = store
        self.notifier = notifier
        self.now = now
        self.generator = BrowserBuildRandomSource(generator)
        state = store.load()
    }

    nonisolated var isConfigured: Bool { configuration != nil }

    var currentState: BrowserBuildMonitorState { state }

    func setAutomaticMaintenance(_ enabled: Bool) {
        state.automaticMaintenanceEnabled = enabled
        if !enabled { state.pendingAction = nil }
        state.log(enabled ? "Automatic builds switched on" : "Automatic builds switched off", at: now())
        store.save(state)
    }

    /// Starts the in-process timer and runs a first check if one is due.
    func start() async {
        guard configuration != nil else { return }
        if timer == nil {
            let timer = DispatchTimer(timeInterval: 15 * 60)
            timer.eventHandler = { [weak self] in
                guard let self else { return }
                Task { await self.evaluate(reason: .timer) }
            }
            timer.resume()
            self.timer = timer
        }
        await evaluate(reason: .launch)
    }

    /// Runs a check when one is due, or always when `force` is set ("Check now").
    func evaluate(reason: Reason, force: Bool = false) async {
        guard let configuration, let api else { return }
        guard !isEvaluating else { return }
        let started = now()
        if !force, let next = state.nextCheckAt, started < next { return }

        isEvaluating = true
        defer { isEvaluating = false }
        debug(.lifecycle, "Browser build monitor: checking (\(reason.rawValue))")

        let canWrite = configuration.canWrite && state.automaticMaintenanceEnabled
        do {
            let snapshot = try await readSnapshot(api: api)
            state.lastCheckAt = started
            state.lastCheckSucceeded = true
            state.lastCheckError = nil
            state.readFailingSince = nil
            state.workflowState = snapshot.workflowState
            state.reports = snapshot.reports
            if let built = BrowserBuildPlanner.lastBuild(in: snapshot.reports) {
                state.lastBuiltAt = built.createdAt
                state.lastBuiltRunURL = built.htmlURL
            }
            state.tokenExpiresAt = await api.tokenExpiresAt ?? state.tokenExpiresAt

            var plan = BrowserBuildPlanner.plan(
                snapshot: snapshot,
                pendingAction: state.pendingAction,
                canWrite: canWrite,
                now: started,
                generator: &generator
            )
            await carryOut(&plan, api: api, at: started)
            await refreshErrorExcerpt(api: api)
            updateProblems(plan.problems, at: started)
        } catch {
            state.lastCheckAt = started
            state.lastCheckSucceeded = false
            state.lastCheckError = error.localizedDescription
            warning(.lifecycle, "Browser build monitor: check failed: \(error.localizedDescription)")
            if Self.isLastingReadFailure(error) {
                let since = state.readFailingSince ?? started
                state.readFailingSince = since
                var problems = state.problems.map(\.problem).filter { $0.kind != .cannotReachRepository }
                if started.timeIntervalSince(since) >= Self.readFailureAlertAfter {
                    problems.append(BrowserBuildProblem(
                        kind: .cannotReachRepository,
                        since: since,
                        detail: error.localizedDescription,
                        runURL: nil
                    ))
                }
                updateProblems(problems, at: started)
            }
        }

        state.nextCheckAt = nextCheckDate(after: started)
        store.save(state)
        await syncNotification()
    }

    // MARK: - Steps

    private func readSnapshot(api: BrowserBuildGitHubAPI) async throws -> BrowserBuildSnapshot {
        let workflow = try await api.workflow()
        let runs = try await api.recentRuns(limit: Self.runsToRead)
        let cancelledByMonitor = Set(state.monitorCancelledRunIDs)

        var reports: [BrowserBuildRunReport] = []
        var reachedBuilt = false
        for run in runs {
            // Classify the newest runs in detail; older ones only by their conclusion, which is
            // enough to find the last good build.
            if reachedBuilt || reports.count >= Self.runsToClassify {
                if run.status == "completed", run.conclusion == "success" {
                    reports.append(BrowserBuildClassifier.classify(run: run, jobs: []))
                    break
                }
                continue
            }
            if let cached = state.reports.first(where: {
                $0.runID == run.id && $0.runAttempt == (run.runAttempt ?? 1) && $0.outcome != .inProgress
            }), run.status == "completed" {
                reports.append(cached)
            } else {
                let jobs = try await api.jobs(runID: run.id)
                var messages: [String] = []
                if run.status == "completed", run.conclusion != "success", run.conclusion != "cancelled" {
                    for job in jobs where job.conclusion == "failure" || job.conclusion == "cancelled" {
                        if let url = job.checkRunURL {
                            let annotations = (try? await api.annotations(checkRunURL: url)) ?? []
                            messages += annotations.compactMap(\.message)
                        }
                    }
                }
                reports.append(BrowserBuildClassifier.classify(
                    run: run,
                    jobs: jobs,
                    annotationMessages: messages,
                    runsCancelledByMonitor: cancelledByMonitor
                ))
            }
            if reports.last?.outcome == .built { reachedBuilt = true }
        }
        return BrowserBuildSnapshot(workflowState: workflow.state, reports: reports)
    }

    private func carryOut(_ plan: inout BrowserBuildPlan, api: BrowserBuildGitHubAPI, at date: Date) async {
        if plan.enableWorkflow {
            do {
                try await api.enableWorkflow()
                state.workflowState = "active"
                state.log("Turned the build workflow back on", at: date)
            } catch {
                state.log("Could not turn the build workflow back on: \(error.localizedDescription)", at: date)
                plan.problems.append(BrowserBuildProblem(
                    kind: .workflowDisabled,
                    since: date,
                    detail: error.localizedDescription,
                    runURL: nil
                ))
                plan.actionDueNow = false
            }
        }

        if let runID = plan.cancelRunID {
            do {
                try await api.cancelRun(runID: runID)
                state.monitorCancelledRunIDs = Array(([runID] + state.monitorCancelledRunIDs).prefix(20))
                state.log("Cancelled a build that waited over 6 hours for a macOS runner", at: date)
            } catch {
                state.log("Could not cancel a stuck build: \(error.localizedDescription)", at: date)
            }
        }

        state.pendingAction = plan.pendingAction
        guard plan.actionDueNow, let action = plan.pendingAction else {
            if let pending = plan.pendingAction, state.lastActionDescription != pending.reason {
                debug(.lifecycle, "Browser build monitor: next action at \(pending.notBefore)")
            }
            return
        }

        do {
            switch action.kind {
            case .dispatch:
                try await api.dispatchWorkflow()
                state.lastActionDescription = "Started a build: \(action.reason)"
            case let .rerunFailedJobs(runID):
                try await api.rerunFailedJobs(runID: runID)
                state.lastActionDescription = "Re-ran a build: \(action.reason)"
            }
            state.lastActionAt = date
            state.pendingAction = nil
            state.log(state.lastActionDescription ?? "", at: date)
            info(.lifecycle, "Browser build monitor: \(state.lastActionDescription ?? "")")
        } catch {
            state.log("Could not start a build: \(error.localizedDescription)", at: date)
            // Try again in the next off-hours window rather than at once.
            state.pendingAction = BrowserBuildPendingAction(
                kind: action.kind,
                notBefore: BrowserBuildSchedule.jitteredStart(after: date.addingTimeInterval(60 * 60), using: &generator),
                reason: action.reason
            )
        }
    }

    private func refreshErrorExcerpt(api: BrowserBuildGitHubAPI) async {
        guard let streak = BrowserBuildPlanner.failureStreak(in: state.reports) else {
            state.errorExcerpt = nil
            state.errorExcerptRunID = nil
            return
        }
        let latest = streak.latest
        guard latest.runID != state.errorExcerptRunID || state.errorExcerpt == nil, let jobID = latest.failedJobID else { return }
        // Logs of public repositories can be read without a token; private ones need Actions: read.
        state.errorExcerpt = (try? await api.errorExcerpt(jobID: jobID)) ?? latest.detail
        state.errorExcerptRunID = latest.runID
    }

    private func updateProblems(_ problems: [BrowserBuildProblem], at date: Date) {
        var tracked: [BrowserBuildMonitorState.TrackedProblem] = []
        for problem in problems where !tracked.contains(where: { $0.problem.kind == problem.kind }) {
            let firstSeen = state.problems.first(where: { $0.problem.kind == problem.kind })?.firstSeen ?? date
            tracked.append(.init(problem: problem, firstSeen: firstSeen))
        }
        for gone in state.problems where !tracked.contains(where: { $0.problem.kind == gone.problem.kind }) {
            state.log("Cleared: \(gone.problem.kind.rawValue)", at: date)
        }
        for new in tracked where !state.problems.contains(where: { $0.problem.kind == new.problem.kind }) {
            state.log("Needs attention: \(new.problem.kind.rawValue)", at: date)
        }
        state.problems = tracked
    }

    private func syncNotification() async {
        guard let problem = state.primaryProblem else {
            if state.lastNotifiedProblemKey != nil {
                state.lastNotifiedProblemKey = nil
                store.save(state)
                await notifier.clear()
            }
            return
        }
        // One notification per problem: the same failing streak does not notify again every check.
        let key = "\(problem.kind.rawValue)@\(Int(problem.since.timeIntervalSince1970))"
        guard key != state.lastNotifiedProblemKey else { return }
        state.lastNotifiedProblemKey = key
        store.save(state)
        await notifier.post(problem: problem)
    }

    // MARK: - Timing

    func nextCheckDate(after date: Date) -> Date {
        var candidates = [date.addingTimeInterval(Self.checkInterval)]

        if state.lastCheckSucceeded == false {
            candidates.append(date.addingTimeInterval(
                state.readFailingSince == nil ? Self.afterNetworkErrorInterval : Self.followUpInterval
            ))
        }
        if let pending = state.pendingAction {
            candidates.append(max(pending.notBefore, date.addingTimeInterval(BrowserBuildSchedule.minimumLead)))
        }
        if let lastAction = state.lastActionAt, date.timeIntervalSince(lastAction) < Self.followUpInterval {
            candidates.append(date.addingTimeInterval(Self.afterActionInterval))
        }
        if state.reports.contains(where: { $0.outcome == .inProgress }) {
            candidates.append(date.addingTimeInterval(Self.whileRunningInterval))
        }
        if let newest = state.reports.first(where: { [.built, .failed, .runnerUnavailable].contains($0.outcome) }),
           newest.outcome != .built
        {
            candidates.append(date.addingTimeInterval(Self.followUpInterval))
        }
        if state.pendingAction == nil, let built = state.lastBuiltAt {
            let rebuildDue = built.addingTimeInterval(BrowserBuildPlanner.Policy.standard.rebuildAfter)
            if rebuildDue > date { candidates.append(rebuildDue) }
        }
        return candidates.min() ?? date.addingTimeInterval(Self.checkInterval)
    }

    static func isLastingReadFailure(_ error: Error) -> Bool {
        switch error as? GitHubActionsError {
        case .forbidden,
             .notFound,
             .unauthorized:
            return true
        default:
            return false
        }
    }
}
