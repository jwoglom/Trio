import Foundation
import Testing
@testable import Trio

// MARK: - Helpers

/// A repeatable random number generator, so jitter tests give the same answer every run.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private func utc(_ string: String) -> Date {
    ISO8601DateFormatter().date(from: string)!
}

private let day: TimeInterval = 24 * 60 * 60
private let hour: TimeInterval = 60 * 60

private func run(
    _ id: Int,
    _ createdAt: Date,
    status: String = "completed",
    conclusion: String?,
    attempt: Int = 1
) -> GitHubActions.WorkflowRun {
    GitHubActions.WorkflowRun(
        id: id,
        status: status,
        conclusion: conclusion,
        event: "workflow_dispatch",
        headBranch: "main",
        runAttempt: attempt,
        createdAt: createdAt,
        updatedAt: createdAt,
        htmlURL: "https://github.com/o/r/actions/runs/\(id)"
    )
}

private func job(
    _ id: Int,
    _ name: String,
    status: String = "completed",
    conclusion: String?,
    runner: String? = "GitHub Actions 1",
    steps: [GitHubActions.Step]? = nil,
    createdAt: Date? = nil
) -> GitHubActions.Job {
    GitHubActions.Job(
        id: id,
        name: name,
        status: status,
        conclusion: conclusion,
        runnerID: runner == nil ? 0 : 7,
        runnerName: runner,
        labels: ["xcode-27"],
        steps: steps ?? (runner == nil ? [] : [GitHubActions.Step(name: "Fastlane Build & Archive", status: "completed", conclusion: conclusion, number: 1)]),
        createdAt: createdAt,
        startedAt: createdAt,
        htmlURL: nil,
        checkRunURL: "https://api.github.com/repos/o/r/check-runs/\(id)"
    )
}

private func report(
    _ id: Int,
    _ outcome: BrowserBuildRunOutcome,
    _ createdAt: Date,
    attempt: Int = 1,
    waitingSince: Date? = nil
) -> BrowserBuildRunReport {
    BrowserBuildRunReport(
        runID: id,
        outcome: outcome,
        createdAt: createdAt,
        runAttempt: attempt,
        htmlURL: nil,
        failedJobName: outcome == .failed ? "Build" : nil,
        failedJobID: outcome == .failed ? id * 10 : nil,
        detail: outcome == .failed ? "Fastlane Build & Archive" : nil,
        waitingForRunnerSince: waitingSince
    )
}

// MARK: - Schedule

@Suite("Browser build schedule") struct BrowserBuildScheduleTests {
    @Test("Weekday business hours run from 08:00 Eastern to 18:00 Pacific") func businessHoursWinter() {
        // Wednesday 13 January 2027, EST (UTC-5) and PST (UTC-8).
        #expect(!BrowserBuildSchedule.isBusinessHours(utc("2027-01-13T12:59:00Z"))) // 07:59 ET
        #expect(BrowserBuildSchedule.isBusinessHours(utc("2027-01-13T13:00:00Z"))) // 08:00 ET
        #expect(BrowserBuildSchedule.isBusinessHours(utc("2027-01-14T01:59:00Z"))) // 17:59 PT
        #expect(!BrowserBuildSchedule.isBusinessHours(utc("2027-01-14T02:00:00Z"))) // 18:00 PT
    }

    @Test("Business hours follow daylight saving time") func businessHoursSummer() {
        // Monday 15 March 2027, the day after DST starts: EDT (UTC-4), PDT (UTC-7).
        #expect(!BrowserBuildSchedule.isBusinessHours(utc("2027-03-15T11:30:00Z"))) // 07:30 ET
        #expect(BrowserBuildSchedule.isBusinessHours(utc("2027-03-15T12:30:00Z"))) // 08:30 ET
        #expect(BrowserBuildSchedule.isBusinessHours(utc("2027-03-16T00:30:00Z"))) // 17:30 PT
        #expect(!BrowserBuildSchedule.isBusinessHours(utc("2027-03-16T01:30:00Z"))) // 18:30 PT
    }

    @Test("Weekends are not business hours") func weekend() {
        #expect(!BrowserBuildSchedule.isBusinessHours(utc("2027-01-16T17:00:00Z"))) // Saturday noon ET
        #expect(!BrowserBuildSchedule.isBusinessHours(utc("2027-01-17T17:00:00Z"))) // Sunday noon ET
    }

    @Test("During business hours the next window starts when they end") func windowFromBusinessHours() {
        let window = BrowserBuildSchedule.nextOffHoursWindow(startingAt: utc("2027-01-13T15:00:00Z"))
        #expect(window.start == utc("2027-01-14T02:00:00Z"))
        #expect(window.end == utc("2027-01-14T13:00:00Z"))
    }

    @Test("Off-hours, the window starts now") func windowFromOffHours() {
        let window = BrowserBuildSchedule.nextOffHoursWindow(startingAt: utc("2027-01-14T04:00:00Z"))
        #expect(window.start == utc("2027-01-14T04:00:00Z"))
        #expect(window.end == utc("2027-01-14T13:00:00Z"))
    }

    @Test("A sliver of off-hours shorter than an hour is skipped") func shortWindowSkipped() {
        // 07:30 ET Thursday: only 30 minutes until business hours.
        let window = BrowserBuildSchedule.nextOffHoursWindow(startingAt: utc("2027-01-14T12:30:00Z"))
        #expect(window.start == utc("2027-01-15T02:00:00Z"))
    }

    @Test("Friday evening's window runs to Monday morning") func weekendWindow() {
        let window = BrowserBuildSchedule.nextOffHoursWindow(startingAt: utc("2027-01-15T15:00:00Z"))
        #expect(window.start == utc("2027-01-16T02:00:00Z"))
        #expect(window.end == utc("2027-01-18T13:00:00Z"))
    }

    @Test("Jittered starts land off-hours, within the spread, and vary") func jitter() {
        var generator = SeededGenerator(seed: 42)
        let from = utc("2027-01-13T15:00:00Z")
        var starts = Set<Date>()
        for _ in 0 ..< 200 {
            let start = BrowserBuildSchedule.jitteredStart(after: from, using: &generator)
            #expect(!BrowserBuildSchedule.isBusinessHours(start))
            #expect(start >= utc("2027-01-14T02:00:00Z"))
            #expect(start < utc("2027-01-14T10:00:00Z"))
            starts.insert(start)
        }
        #expect(starts.count > 150)
    }

    @Test("Jitter over a weekend is capped at the first 8 hours") func jitterWeekend() {
        var generator = SeededGenerator(seed: 7)
        let from = utc("2027-01-16T18:00:00Z") // Saturday
        for _ in 0 ..< 100 {
            let start = BrowserBuildSchedule.jitteredStart(after: from, using: &generator)
            #expect(start >= from.addingTimeInterval(BrowserBuildSchedule.minimumLead))
            #expect(start < from.addingTimeInterval(BrowserBuildSchedule.minimumLead + 8 * hour))
        }
    }

    @Test("Jitter is repeatable with the same seed") func jitterRepeatable() {
        var a = SeededGenerator(seed: 99)
        var b = SeededGenerator(seed: 99)
        let from = utc("2027-01-13T15:00:00Z")
        #expect(
            BrowserBuildSchedule.jitteredStart(after: from, using: &a) ==
                BrowserBuildSchedule.jitteredStart(after: from, using: &b)
        )
    }
}

// MARK: - Classification

@Suite("Browser build failure classification") struct BrowserBuildClassifierTests {
    let created = utc("2027-01-10T06:43:00Z")

    @Test("A green run is a build") func success() {
        let result = BrowserBuildClassifier.classify(run: run(1, created, conclusion: "success"), jobs: [])
        #expect(result.outcome == .built)
    }

    @Test("A scheduled run with nothing to build is not a failure") func nothingToBuild() {
        let jobs = [
            job(1, "Check status to decide whether to build", conclusion: "success"),
            job(2, BrowserBuildClassifier.nothingToBuildJobName, conclusion: "success")
        ]
        let result = BrowserBuildClassifier.classify(run: run(1, created, conclusion: "cancelled"), jobs: jobs)
        #expect(result.outcome == .nothingToBuild)
    }

    @Test("A run cancelled by hand is neither good nor bad") func cancelledByPerson() {
        let result = BrowserBuildClassifier.classify(
            run: run(1, created, conclusion: "cancelled"),
            jobs: [job(1, "Build", conclusion: "cancelled")]
        )
        #expect(result.outcome == .cancelled)
    }

    @Test("A run the monitor cancelled for waiting too long counts as no runner") func cancelledByMonitor() {
        let result = BrowserBuildClassifier.classify(
            run: run(5, created, conclusion: "cancelled"),
            jobs: [job(1, "Build", conclusion: "cancelled", runner: nil)],
            runsCancelledByMonitor: [5]
        )
        #expect(result.outcome == .runnerUnavailable)
    }

    @Test("GitHub's 'not acquired by Runner' message means no runner") func runnerAnnotation() {
        let result = BrowserBuildClassifier.classify(
            run: run(1, created, conclusion: "failure"),
            jobs: [job(1, "Build", conclusion: "failure", runner: nil)],
            annotationMessages: ["The job was not acquired by Runner of type hosted even after multiple attempts"]
        )
        #expect(result.outcome == .runnerUnavailable)
        #expect(result.detail?.contains("not acquired") == true)
    }

    @Test("A failed job that never reached a runner means no runner, even without a message") func neverReachedRunner() {
        let result = BrowserBuildClassifier.classify(
            run: run(1, created, conclusion: "failure"),
            jobs: [job(1, "Build", conclusion: "failure", runner: nil)]
        )
        #expect(result.outcome == .runnerUnavailable)
    }

    @Test("A billing problem is a real failure, not a runner shortage") func billing() {
        let result = BrowserBuildClassifier.classify(
            run: run(1, created, conclusion: "failure"),
            jobs: [job(1, "Build", conclusion: "failure", runner: nil)],
            annotationMessages: [
                "The job was not started because your account payments have failed or your spending limit needs to be increased."
            ]
        )
        #expect(result.outcome == .failed)
    }

    @Test("A failed build step is a real failure with the step named") func buildFailure() {
        let jobs = [
            job(1, "Check status to decide whether to build", conclusion: "success"),
            job(2, "Build", conclusion: "failure")
        ]
        let result = BrowserBuildClassifier.classify(run: run(1, created, conclusion: "failure"), jobs: jobs)
        #expect(result.outcome == .failed)
        #expect(result.failedJobName == "Build")
        #expect(result.failedJobID == 2)
        #expect(result.detail == "Fastlane Build & Archive")
    }

    @Test("A real failure next to a job cancelled before its runner is still a failure") func mixedFailure() {
        let jobs = [
            job(1, "Check Certificates", conclusion: "failure"),
            job(2, "Build", conclusion: "cancelled", runner: nil)
        ]
        let result = BrowserBuildClassifier.classify(run: run(1, created, conclusion: "failure"), jobs: jobs)
        #expect(result.outcome == .failed)
        #expect(result.failedJobName == "Check Certificates")
    }

    @Test("A queued run reports when it started waiting for a runner") func queued() {
        let queuedAt = created.addingTimeInterval(5 * 60)
        let result = BrowserBuildClassifier.classify(
            run: run(1, created, status: "in_progress", conclusion: nil),
            jobs: [
                job(1, "Check status to decide whether to build", conclusion: "success"),
                job(2, "Build", status: "queued", conclusion: nil, runner: nil, createdAt: queuedAt)
            ]
        )
        #expect(result.outcome == .inProgress)
        #expect(result.waitingForRunnerSince == queuedAt)
    }
}

// MARK: - Streak and planning

@Suite("Browser build planning") struct BrowserBuildPlannerTests {
    let now = utc("2027-01-14T04:00:00Z") // Thursday 23:00 ET: off-hours

    func plan(
        _ reports: [BrowserBuildRunReport],
        workflowState: String = "active",
        pending: BrowserBuildPendingAction? = nil,
        canWrite: Bool = true,
        at date: Date? = nil
    ) -> BrowserBuildPlan {
        var generator = SeededGenerator(seed: 1)
        return BrowserBuildPlanner.plan(
            snapshot: BrowserBuildSnapshot(workflowState: workflowState, reports: reports),
            pendingAction: pending,
            canWrite: canWrite,
            now: date ?? now,
            generator: &generator
        )
    }

    @Test("Streak counts real failures back to the last build") func streak() {
        let reports = [
            report(5, .failed, now - 1 * day),
            report(4, .runnerUnavailable, now - 2 * day),
            report(3, .failed, now - 3 * day),
            report(2, .built, now - 10 * day),
            report(1, .failed, now - 20 * day)
        ]
        let streak = BrowserBuildPlanner.failureStreak(in: reports)
        #expect(streak?.count == 2)
        #expect(streak?.since == now - 3 * day)
        #expect(streak?.latest.runID == 5)
    }

    @Test("No streak when the newest finished run built") func noStreak() {
        let reports = [report(2, .built, now - 1 * day), report(1, .failed, now - 2 * day)]
        #expect(BrowserBuildPlanner.failureStreak(in: reports) == nil)
    }

    @Test("Runner shortages alone never start a streak") func runnerShortagesOnly() {
        let reports = [
            report(3, .runnerUnavailable, now - 1 * day),
            report(2, .runnerUnavailable, now - 6 * day),
            report(1, .built, now - 8 * day)
        ]
        #expect(BrowserBuildPlanner.failureStreak(in: reports) == nil)
        #expect(!plan(reports).problems.contains { $0.kind == .buildFailing })
    }

    @Test("Failures for under 5 days do not need attention yet") func fourDays() {
        let reports = [report(2, .failed, now - 1 * day), report(1, .failed, now - 4 * day)]
        #expect(!plan(reports).problems.contains { $0.kind == .buildFailing })
    }

    @Test("Failures for 5 days or more need attention") func fiveDays() {
        let reports = [report(2, .failed, now - 1 * day), report(1, .failed, now - 5 * day)]
        let problem = plan(reports).problems.first { $0.kind == .buildFailing }
        #expect(problem?.since == now - 5 * day)
        #expect(problem?.detail == "Build: Fastlane Build & Archive")
    }

    @Test("A disabled workflow is turned back on when the monitor may write") func enable() {
        let result = plan([report(1, .built, now - 1 * day)], workflowState: "disabled_inactivity")
        #expect(result.enableWorkflow)
        #expect(!result.problems.contains { $0.kind == .workflowDisabled })
    }

    @Test("A disabled workflow needs attention when the monitor only watches") func disabledWatchOnly() {
        let result = plan([report(1, .built, now - 1 * day)], workflowState: "disabled_fork", canWrite: false)
        #expect(!result.enableWorkflow)
        #expect(result.problems.contains { $0.kind == .workflowDisabled })
    }

    @Test("A deleted workflow is never re-enabled") func deleted() {
        let result = plan([], workflowState: "deleted")
        #expect(!result.enableWorkflow)
        #expect(result.problems.contains { $0.kind == .workflowDisabled })
    }

    @Test("A recent build needs nothing") func recentBuild() {
        let result = plan([report(1, .built, now - 3 * day)])
        #expect(result.pendingAction == nil)
        #expect(!result.actionDueNow)
    }

    @Test("A build over 7 days old gets an off-hours build planned") func staleBuild() throws {
        let result = plan([report(1, .built, now - 8 * day)], at: utc("2027-01-13T15:00:00Z"))
        let pending = try #require(result.pendingAction)
        #expect(pending.kind == .dispatch)
        #expect(!BrowserBuildSchedule.isBusinessHours(pending.notBefore))
        #expect(!result.actionDueNow)
    }

    @Test("A planned build whose time has come is due now") func dueNow() {
        let pending = BrowserBuildPendingAction(kind: .dispatch, notBefore: now - 60, reason: "test")
        let result = plan([report(1, .built, now - 8 * day)], pending: pending)
        #expect(result.pendingAction == pending)
        #expect(result.actionDueNow)
    }

    @Test("A run with no Mac is re-run, then started fresh after 5 tries") func rerun() {
        let rerun = plan([report(2, .runnerUnavailable, now - hour, attempt: 2), report(1, .built, now - 8 * day)])
        #expect(rerun.pendingAction?.kind == .rerunFailedJobs(runID: 2))

        let fresh = plan([report(2, .runnerUnavailable, now - hour, attempt: 5), report(1, .built, now - 8 * day)])
        #expect(fresh.pendingAction?.kind == .dispatch)
    }

    @Test("A run stuck waiting for a Mac for 6 hours is cancelled") func stuck() {
        let reports = [report(2, .inProgress, now - 7 * hour, waitingSince: now - 7 * hour), report(1, .built, now - 8 * day)]
        let result = plan(reports)
        #expect(result.cancelRunID == 2)
        #expect(result.pendingAction == nil)
    }

    @Test("A running build is left alone") func running() {
        let reports = [report(2, .inProgress, now - hour), report(1, .built, now - 8 * day)]
        let result = plan(reports)
        #expect(result.cancelRunID == nil)
        #expect(result.pendingAction == nil)
    }

    @Test("Retries back off after real failures") func backoff() throws {
        // Three failures in a row, newest a day ago: wait 4 days after it.
        let reports = [
            report(4, .failed, now - 1 * day),
            report(3, .failed, now - 2 * day),
            report(2, .failed, now - 3 * day),
            report(1, .built, now - 9 * day)
        ]
        let pending = try #require(plan(reports).pendingAction)
        #expect(pending.notBefore >= now - 1 * day + 4 * day)
    }

    @Test("Watch-only never plans an action") func watchOnly() {
        let result = plan([report(1, .built, now - 20 * day)], canWrite: false)
        #expect(result.pendingAction == nil)
        #expect(!result.actionDueNow)
        #expect(!result.problems.contains { $0.kind == .noRecentBuild }) // 35 days for watch-only
    }

    @Test("No build for 14 days needs attention when the monitor can build") func noRecentBuild() {
        #expect(plan([report(1, .built, now - 15 * day)]).problems.contains { $0.kind == .noRecentBuild })
    }
}

// MARK: - Configuration

@Suite("Browser build configuration") struct BrowserBuildConfigurationTests {
    @Test("The token survives conceal and reveal") func roundTrip() {
        let token = "github_pat_11ABCDEFG0123456789_abcdefghijklmnopqrstuvwxyz"
        let stored = BrowserBuildConfiguration.conceal(token)
        #expect(!stored.contains("github_pat"))
        #expect(BrowserBuildConfiguration.reveal(stored) == token)
    }

    @Test("Matches what the workflow's Python writes") func matchesWorkflow() {
        // Python: base64(bytes(b ^ key[i % len(key)])) for "github_pat_TEST".
        #expect(BrowserBuildConfiguration.reveal("ExsdB1gALR8WBzomaDEh") == "github_pat_TEST")
    }

    @Test("Reads build details and rejects odd values") func parse() {
        let good = BrowserBuildConfiguration(buildDetails: [
            BrowserBuildConfiguration.repositoryKey: "someone/Trio",
            BrowserBuildConfiguration.refKey: "main"
        ])
        #expect(good?.workflowFile == "build_trio.yml")
        #expect(good?.canWrite == false)

        #expect(BrowserBuildConfiguration(buildDetails: [:]) == nil)
        #expect(BrowserBuildConfiguration(buildDetails: [
            BrowserBuildConfiguration.repositoryKey: "../evil",
            BrowserBuildConfiguration.refKey: "main"
        ]) == nil)
        #expect(BrowserBuildConfiguration(buildDetails: [
            BrowserBuildConfiguration.repositoryKey: "a/b",
            BrowserBuildConfiguration.refKey: "main",
            BrowserBuildConfiguration.workflowKey: "../x.yml"
        ]) == nil)
    }

    @Test("Token expiry header formats") func tokenExpiry() {
        #expect(GitHubActionsClient.parseTokenExpiration("2027-03-16 18:12:34 UTC") == utc("2027-03-16T18:12:34Z"))
        #expect(GitHubActionsClient.parseTokenExpiration("2027-03-16 18:12:34 -0500") == utc("2027-03-16T23:12:34Z"))
        #expect(GitHubActionsClient.parseTokenExpiration("nonsense") == nil)
    }

    @Test("Log excerpt keeps error lines and the tail") func excerpt() {
        let log = (1 ... 100).map { "line \($0)" }.joined(separator: "\n") + "\n##[error]Process completed with exit code 1."
        let excerpt = GitHubActionsClient.excerpt(fromLog: log)
        #expect(excerpt.hasPrefix("##[error]Process completed"))
        #expect(excerpt.contains("line 100"))
        #expect(!excerpt.contains("line 50\n"))
    }
}

// MARK: - Monitor

private final class FakeGitHub: BrowserBuildGitHubAPI, @unchecked Sendable {
    var workflowState = "active"
    var runs: [GitHubActions.WorkflowRun] = []
    var jobsByRun: [Int: [GitHubActions.Job]] = [:]
    var readError: GitHubActionsError?
    var dispatched = 0
    var reruns: [Int] = []
    var enabled = 0
    var cancelled: [Int] = []

    func workflow() async throws -> GitHubActions.Workflow {
        if let readError { throw readError }
        return GitHubActions.Workflow(id: 1, name: "4. Build Trio", path: ".github/workflows/build_trio.yml", state: workflowState)
    }

    func recentRuns(limit _: Int) async throws -> [GitHubActions.WorkflowRun] { runs }
    func jobs(runID: Int) async throws -> [GitHubActions.Job] { jobsByRun[runID] ?? [] }
    func annotations(checkRunURL _: String) async throws -> [GitHubActions.Annotation] { [] }
    func errorExcerpt(jobID _: Int) async throws -> String? { "##[error]boom" }
    func enableWorkflow() async throws { enabled += 1 }
    func dispatchWorkflow() async throws { dispatched += 1 }
    func rerunFailedJobs(runID: Int) async throws { reruns.append(runID) }
    func cancelRun(runID: Int) async throws { cancelled.append(runID) }
    var tokenExpiresAt: Date? { get async { nil } }
}

private final class MemoryStore: BrowserBuildStateStore, @unchecked Sendable {
    var state = BrowserBuildMonitorState()
    func load() -> BrowserBuildMonitorState { state }
    func save(_ state: BrowserBuildMonitorState) { self.state = state }
}

private actor CountingNotifier: BrowserBuildNotifier {
    var posts: [BrowserBuildProblem.Kind] = []
    var clears = 0
    func post(problem: BrowserBuildProblem) async { posts.append(problem.kind) }
    func clear() async { clears += 1 }
}

private final class TestClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@Suite("Browser build monitor") struct BrowserBuildMonitorServiceTests {
    let configuration = BrowserBuildConfiguration(repository: "someone/Trio", ref: "main", token: "token")

    @Test("Notifies once for a 5-day failure streak, then clears when a build succeeds") func notifyOnce() async {
        let start = utc("2027-01-14T04:00:00Z")
        let github = FakeGitHub()
        github.runs = [
            run(3, start - 1 * day, conclusion: "failure"),
            run(2, start - 6 * day, conclusion: "failure"),
            run(1, start - 9 * day, conclusion: "success")
        ]
        github.jobsByRun = [3: [job(30, "Build", conclusion: "failure")], 2: [job(20, "Build", conclusion: "failure")]]
        let store = MemoryStore()
        let notifier = CountingNotifier()
        let clock = TestClock(start)
        let monitor = BrowserBuildMonitor(
            configuration: configuration,
            api: github,
            store: store,
            notifier: notifier,
            now: { clock.now },
            generator: SeededGenerator(seed: 3)
        )

        await monitor.evaluate(reason: .user, force: true)
        #expect(await notifier.posts == [.buildFailing])
        #expect(store.state.errorExcerpt == "##[error]boom")

        clock.now = start + hour
        await monitor.evaluate(reason: .user, force: true)
        #expect(await notifier.posts == [.buildFailing])

        github.runs.insert(run(4, start + 2 * hour, conclusion: "success"), at: 0)
        clock.now = start + 3 * hour
        await monitor.evaluate(reason: .user, force: true)
        #expect(await notifier.clears == 1)
        #expect(store.state.problems.isEmpty)
    }

    @Test("Starts a build in off-hours when the last one is over a week old") func dispatches() async throws {
        let start = utc("2027-01-13T15:00:00Z") // Wednesday 10:00 ET
        let github = FakeGitHub()
        github.runs = [run(1, start - 8 * day, conclusion: "success")]
        let store = MemoryStore()
        let clock = TestClock(start)
        let monitor = BrowserBuildMonitor(
            configuration: configuration,
            api: github,
            store: store,
            notifier: CountingNotifier(),
            now: { clock.now },
            generator: SeededGenerator(seed: 5)
        )

        await monitor.evaluate(reason: .launch)
        #expect(github.dispatched == 0)
        let pending = try #require(store.state.pendingAction)
        #expect(store.state.nextCheckAt == pending.notBefore)

        // Not due yet: nothing happens.
        clock.now = pending.notBefore - 60
        await monitor.evaluate(reason: .timer)
        #expect(github.dispatched == 0)

        clock.now = pending.notBefore + 60
        await monitor.evaluate(reason: .timer)
        #expect(github.dispatched == 1)
        #expect(store.state.pendingAction == nil)
    }

    @Test("Turning automatic builds off stops builds and re-enabling") func maintenanceOff() async {
        let start = utc("2027-01-14T04:00:00Z")
        let github = FakeGitHub()
        github.workflowState = "disabled_inactivity"
        github.runs = [run(1, start - 8 * day, conclusion: "success")]
        let store = MemoryStore()
        let notifier = CountingNotifier()
        let monitor = BrowserBuildMonitor(
            configuration: configuration,
            api: github,
            store: store,
            notifier: notifier,
            now: { start },
            generator: SeededGenerator(seed: 5)
        )
        await monitor.setAutomaticMaintenance(false)
        await monitor.evaluate(reason: .user, force: true)
        #expect(github.enabled == 0)
        #expect(store.state.pendingAction == nil)
        #expect(await notifier.posts == [.workflowDisabled])
    }

    @Test("A revoked token needs attention only after 5 days") func revoked() async {
        let start = utc("2027-01-14T04:00:00Z")
        let github = FakeGitHub()
        github.readError = .unauthorized
        let store = MemoryStore()
        let notifier = CountingNotifier()
        let clock = TestClock(start)
        let monitor = BrowserBuildMonitor(
            configuration: configuration,
            api: github,
            store: store,
            notifier: notifier,
            now: { clock.now },
            generator: SeededGenerator(seed: 5)
        )
        await monitor.evaluate(reason: .user, force: true)
        #expect(await notifier.posts.isEmpty)
        clock.now = start + 5 * day
        await monitor.evaluate(reason: .user, force: true)
        #expect(await notifier.posts == [.cannotReachRepository])
    }
}
