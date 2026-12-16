import Foundation

// MARK: - Run outcomes

/// What one run of the browser build workflow came to, as far as the monitor can tell.
enum BrowserBuildRunOutcome: String, Codable, Equatable {
    /// The run finished green: a build was made and uploaded.
    case built
    /// A scheduled run that found nothing new and cancelled itself on purpose.
    case nothingToBuild
    /// GitHub had no macOS runner for a job (or lost the runner). Worth trying again later.
    case runnerUnavailable
    /// The run failed for any other reason: secrets, certificates, the code, Apple, billing...
    case failed
    /// Cancelled by a person, or skipped. Neither good nor bad news.
    case cancelled
    /// Still queued or running.
    case inProgress
}

struct BrowserBuildRunReport: Codable, Equatable {
    let runID: Int
    let outcome: BrowserBuildRunOutcome
    let createdAt: Date
    let runAttempt: Int
    let htmlURL: String?
    /// The first job that failed, when there was one.
    let failedJobName: String?
    let failedJobID: Int?
    /// A short, human-readable reason: the failing step's name, or GitHub's own message.
    let detail: String?
    /// For an in-progress run, when its oldest job still waiting for a runner was queued.
    let waitingForRunnerSince: Date?
}

// MARK: - Classification

enum BrowserBuildClassifier {
    /// The job in build_trio.yml that cancels a scheduled run with nothing to build.
    static let nothingToBuildJobName = "Cancel run when there is nothing to build"

    /// Lower-cased fragments of GitHub messages that mean no runner could be had or kept.
    static let runnerUnavailablePhrases = [
        "not acquired by runner",
        "no runner matching",
        "could not find any available runner",
        "waiting for a runner",
        "lost communication with the server",
        "runner has received a shutdown signal",
        "hosted runner encountered an error"
    ]

    /// Lower-cased fragments that look like a runner problem but are something the user has to fix.
    static let accountProblemPhrases = [
        "spending limit",
        "account payments have failed",
        "billing",
        "account is locked"
    ]

    static func classify(
        run: GitHubActions.WorkflowRun,
        jobs: [GitHubActions.Job],
        annotationMessages: [String] = [],
        runsCancelledByMonitor: Set<Int> = []
    ) -> BrowserBuildRunReport {
        func report(
            _ outcome: BrowserBuildRunOutcome,
            failedJob: GitHubActions.Job? = nil,
            detail: String? = nil,
            waitingSince: Date? = nil
        ) -> BrowserBuildRunReport {
            BrowserBuildRunReport(
                runID: run.id,
                outcome: outcome,
                createdAt: run.createdAt,
                runAttempt: run.runAttempt ?? 1,
                htmlURL: run.htmlURL,
                failedJobName: failedJob?.name,
                failedJobID: failedJob?.id,
                detail: detail,
                waitingForRunnerSince: waitingSince
            )
        }

        guard run.status == "completed" else {
            let waiting = jobs.filter { job in
                (job.status == "queued" || job.status == "waiting" || job.status == "pending") && job.neverReachedARunner
            }
            let since = waiting.map { $0.createdAt ?? run.createdAt }.min()
            return report(.inProgress, waitingSince: since)
        }

        let text = annotationMessages.joined(separator: "\n").lowercased()

        switch run.conclusion {
        case "success":
            return report(.built)

        case "cancelled":
            if runsCancelledByMonitor.contains(run.id) {
                return report(.runnerUnavailable, detail: "Cancelled after waiting too long for a macOS runner")
            }
            if jobs.contains(where: { $0.name == nothingToBuildJobName }) {
                return report(.nothingToBuild)
            }
            return report(.cancelled)

        case "neutral",
             "skipped":
            return report(.cancelled)

        default:
            // failure, timed_out, startup_failure, action_required, stale, or something new.
            let failedJobs = jobs.filter { ["failure", "timed_out", "cancelled", "startup_failure"].contains($0.conclusion ?? "") }
            let firstFailed = failedJobs.first(where: { $0.conclusion == "failure" }) ?? failedJobs.first

            if let phrase = accountProblemPhrases.first(where: { text.contains($0) }) {
                return report(.failed, failedJob: firstFailed, detail: firstLine(of: annotationMessages, containing: phrase))
            }
            if let phrase = runnerUnavailablePhrases.first(where: { text.contains($0) }) {
                return report(
                    .runnerUnavailable,
                    failedJob: firstFailed,
                    detail: firstLine(of: annotationMessages, containing: phrase)
                )
            }
            if !failedJobs.isEmpty, failedJobs.allSatisfy(\.neverReachedARunner) {
                return report(
                    .runnerUnavailable,
                    failedJob: firstFailed,
                    detail: "GitHub did not start the job on a runner"
                )
            }

            let failedStep = firstFailed?.steps?.first(where: { $0.conclusion == "failure" })?.name
            return report(
                .failed,
                failedJob: firstFailed,
                detail: failedStep ?? annotationMessages.first ?? run.conclusion
            )
        }
    }

    private static func firstLine(of messages: [String], containing phrase: String) -> String? {
        messages.first { $0.lowercased().contains(phrase) }
    }
}

// MARK: - Problems

/// Something about the browser build that may need the user.
struct BrowserBuildProblem: Codable, Equatable {
    enum Kind: String, Codable {
        /// Builds have been failing for reasons other than runner shortage.
        case buildFailing
        /// The build workflow is disabled and the monitor could not (or may not) turn it back on.
        case workflowDisabled
        /// The monitor could not read the repository: the token expired or was revoked, or the repository moved.
        case cannotReachRepository
        /// No successful build for a long time, whatever the reason.
        case noRecentBuild
    }

    let kind: Kind
    /// When the problem started (for builds, when the first failing run in a row was created).
    let since: Date
    let detail: String?
    let runURL: String?
}

// MARK: - Planning

/// Something the monitor will do to the repository.
struct BrowserBuildPendingAction: Codable, Equatable {
    enum Kind: Codable, Equatable {
        /// Start build_trio.yml through workflow_dispatch.
        case dispatch
        /// Re-run the failed jobs of a run that could not get a macOS runner.
        case rerunFailedJobs(runID: Int)
    }

    let kind: Kind
    let notBefore: Date
    let reason: String
}

struct BrowserBuildSnapshot: Equatable {
    let workflowState: String
    /// Runs on the monitored branch, newest first.
    let reports: [BrowserBuildRunReport]
}

struct BrowserBuildPlan: Equatable {
    /// Turn the workflow back on (it is disabled and the monitor may write).
    var enableWorkflow = false
    /// Cancel this run, which has been waiting for a macOS runner too long.
    var cancelRunID: Int?
    /// The pending action after this check: kept, replaced, or cleared (nil).
    var pendingAction: BrowserBuildPendingAction?
    /// The pending action is due: carry it out now.
    var actionDueNow = false
    /// Problems seen in this snapshot. The monitor tracks when each was first seen.
    var problems: [BrowserBuildProblem] = []
}

enum BrowserBuildPlanner {
    struct Policy: Equatable {
        /// Start a build when the last good one is this old.
        var rebuildAfter: TimeInterval = 7 * 24 * 60 * 60
        /// Tell the user when builds have failed (for reasons other than runners) for this long.
        var failureStreakAlertAfter: TimeInterval = 5 * 24 * 60 * 60
        /// Cancel a run that has waited this long for a macOS runner, then re-run it off-hours.
        var maximumRunnerWait: TimeInterval = 6 * 60 * 60
        /// Re-runs of one run before starting a fresh run instead.
        var maximumRunAttempts = 5
        /// After a real failure, wait this long (doubling per failure in a row) before trying again.
        var failureRetryBase: TimeInterval = 24 * 60 * 60
        var failureRetryCap: TimeInterval = 7 * 24 * 60 * 60
        /// Raise `noRecentBuild` when the last good build is this old.
        var noRecentBuildAlertAfter: TimeInterval = 14 * 24 * 60 * 60
        /// The same, when the monitor has no token and can only watch the monthly schedule.
        var noRecentBuildAlertAfterWithoutToken: TimeInterval = 35 * 24 * 60 * 60

        static let standard = Policy()
    }

    static func lastBuild(in reports: [BrowserBuildRunReport]) -> BrowserBuildRunReport? {
        reports.first { $0.outcome == .built }
    }

    /// The real failures since the last good build, if the newest finished run is one of them.
    ///
    /// Runner shortages, cancellations and "nothing to build" runs neither extend nor break a streak.
    static func failureStreak(in reports: [BrowserBuildRunReport]) -> (since: Date, latest: BrowserBuildRunReport, count: Int)? {
        var failures: [BrowserBuildRunReport] = []
        scan: for report in reports {
            switch report.outcome {
            case .built:
                break scan
            case .failed:
                failures.append(report)
            case .cancelled,
                 .inProgress,
                 .nothingToBuild,
                 .runnerUnavailable:
                continue
            }
        }
        guard let newest = failures.first, let oldest = failures.last else { return nil }
        return (oldest.createdAt, newest, failures.count)
    }

    static func plan<G: RandomNumberGenerator>(
        snapshot: BrowserBuildSnapshot,
        pendingAction existing: BrowserBuildPendingAction?,
        canWrite: Bool,
        now: Date,
        policy: Policy = .standard,
        generator: inout G
    ) -> BrowserBuildPlan {
        var plan = BrowserBuildPlan()
        let reports = snapshot.reports

        // 1. A disabled workflow comes first: nothing else runs until it is on.
        let workflowActive = snapshot.workflowState == "active"
        if !workflowActive {
            if canWrite, snapshot.workflowState != "deleted" {
                plan.enableWorkflow = true
            } else {
                plan.problems.append(BrowserBuildProblem(
                    kind: .workflowDisabled,
                    since: now,
                    detail: "The build workflow is \(snapshot.workflowState.replacingOccurrences(of: "_", with: " "))",
                    runURL: nil
                ))
            }
        }

        // 2. Problems that come from the run history.
        let lastBuild = Self.lastBuild(in: reports)
        let streak = failureStreak(in: reports)
        if let streak, now.timeIntervalSince(streak.since) >= policy.failureStreakAlertAfter {
            plan.problems.append(BrowserBuildProblem(
                kind: .buildFailing,
                since: streak.since,
                detail: [streak.latest.failedJobName, streak.latest.detail].compactMap { $0 }.joined(separator: ": "),
                runURL: streak.latest.htmlURL
            ))
        }
        let noRecentBuildAfter = canWrite ? policy.noRecentBuildAlertAfter : policy.noRecentBuildAlertAfterWithoutToken
        if let lastBuild, now.timeIntervalSince(lastBuild.createdAt) >= noRecentBuildAfter {
            plan.problems.append(BrowserBuildProblem(
                kind: .noRecentBuild,
                since: lastBuild.createdAt.addingTimeInterval(noRecentBuildAfter),
                detail: nil,
                runURL: lastBuild.htmlURL
            ))
        }

        // Without write access the monitor only watches.
        guard canWrite else {
            plan.pendingAction = nil
            return plan
        }

        // 3. A run in progress: leave it alone, unless it has waited too long for a runner.
        if let running = reports.first(where: { $0.outcome == .inProgress }) {
            if let since = running.waitingForRunnerSince, now.timeIntervalSince(since) >= policy.maximumRunnerWait {
                plan.cancelRunID = running.runID
            }
            plan.pendingAction = nil
            return plan
        }

        // 4. Decide what, if anything, should run.
        let newestFinished = reports.first { [.built, .failed, .runnerUnavailable].contains($0.outcome) }
        // `earliest` is the first moment the action is allowed, regardless of `now`.
        var wanted: (kind: BrowserBuildPendingAction.Kind, earliest: Date, reason: String)?

        if let newestFinished, newestFinished.outcome == .runnerUnavailable {
            if newestFinished.runAttempt < policy.maximumRunAttempts {
                wanted = (
                    kind: BrowserBuildPendingAction.Kind.rerunFailedJobs(runID: newestFinished.runID),
                    earliest: newestFinished.createdAt,
                    reason: "Re-run after GitHub had no macOS runner"
                )
            } else {
                wanted = (
                    kind: BrowserBuildPendingAction.Kind.dispatch,
                    earliest: newestFinished.createdAt,
                    reason: "Start a fresh build after \(newestFinished.runAttempt) tries without a macOS runner"
                )
            }
        } else if lastBuild.map({ now.timeIntervalSince($0.createdAt) >= policy.rebuildAfter }) ?? true {
            var earliest = lastBuild.map { $0.createdAt.addingTimeInterval(policy.rebuildAfter) } ?? .distantPast
            if let streak {
                // Back off after real failures so a broken build is not retried (and emailed about) daily.
                let exponent = Double(min(streak.count - 1, 8))
                let delay = min(policy.failureRetryBase * pow(2, exponent), policy.failureRetryCap)
                earliest = max(earliest, streak.latest.createdAt.addingTimeInterval(delay))
            }
            let reason = lastBuild == nil ? "No successful build found" : "Last successful build is over 7 days old"
            wanted = (kind: BrowserBuildPendingAction.Kind.dispatch, earliest: earliest, reason: reason)
        }

        guard let wanted else {
            plan.pendingAction = nil
            return plan
        }

        let keepExisting: Bool = {
            guard let existing, existing.kind == wanted.kind, existing.notBefore >= wanted.earliest else { return false }
            // A planned time that has passed is only used outside business hours; if the app was
            // asleep through the window, pick a new time in the next one.
            return existing.notBefore > now || !BrowserBuildSchedule.isBusinessHours(now)
        }()

        if keepExisting, let existing {
            plan.pendingAction = existing
        } else {
            plan.pendingAction = BrowserBuildPendingAction(
                kind: wanted.kind,
                notBefore: BrowserBuildSchedule.jitteredStart(after: max(now, wanted.earliest), using: &generator),
                reason: wanted.reason
            )
        }

        if let pending = plan.pendingAction, pending.notBefore <= now, workflowActive || plan.enableWorkflow {
            plan.actionDueNow = true
        }
        return plan
    }
}
