import SwiftUI

/// Shows what the browser build monitor last saw: whether the GitHub build that makes this copy of
/// Trio is working, the newest error, and what the monitor did or will do about it.
///
/// Opened from Settings > Features, and from the "Browser Build needs attention" notification.
struct BrowserBuildStatusView: View {
    let displayClose: Bool
    private let monitor = BrowserBuildMonitor.shared

    @State private var state = BrowserBuildMonitorState()
    @State private var isChecking = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    init(displayClose: Bool = false) {
        self.displayClose = displayClose
    }

    var body: some View {
        List {
            if let configuration = monitor.configuration {
                statusSection(configuration)
                if let problem = state.primaryProblem {
                    problemSection(problem)
                }
                activitySection(configuration)
                maintenanceSection(configuration)
                if !state.events.isEmpty {
                    historySection
                }
            } else {
                Section {
                    Text(
                        "This copy of Trio was not built with the browser build monitor turned on, so there is nothing to check."
                    )
                    .foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("Browser Build")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if displayClose {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .task { state = await monitor.currentState }
        .refreshable { await checkNow() }
    }

    // MARK: Sections

    private func statusSection(_ configuration: BrowserBuildConfiguration) -> some View {
        Section(header: Text("Status")) {
            HStack {
                Image(systemName: state.primaryProblem == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundColor(state.primaryProblem == nil ? .green : .orange)
                Text(state.primaryProblem == nil ? "No problems found" : "Needs attention")
                    .bold()
            }
            LabeledContent("Repository", value: configuration.repository)
            LabeledContent("Branch", value: configuration.ref)
            LabeledContent("Workflow", value: workflowStateText)
            LabeledContent("Last successful build", value: format(state.lastBuiltAt))
            LabeledContent("Last check", value: lastCheckText)
            LabeledContent("Next check", value: format(state.nextCheckAt))
            if let expires = state.tokenExpiresAt {
                LabeledContent("Token expires", value: format(expires))
            }
            Button(isChecking ? "Checking…" : "Check now") {
                Task { await checkNow() }
            }
            .disabled(isChecking)
        }
    }

    private func problemSection(_ problem: BrowserBuildProblem) -> some View {
        Section(header: Text("What needs attention")) {
            Text(problemTitle(problem)).bold()
            Text(problemAdvice(problem)).font(.footnote)
            if let detail = problem.detail, !detail.isEmpty {
                Text(detail).font(.footnote).foregroundColor(.secondary)
            }
            if let excerpt = state.errorExcerpt, problem.kind == .buildFailing {
                ScrollView(.horizontal) {
                    Text(excerpt)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 240)
            }
            if let link = problem.runURL.flatMap(URL.init(string:)) {
                Button("Open the build on GitHub") { openURL(link) }
            }
        }
    }

    private func activitySection(_ configuration: BrowserBuildConfiguration) -> some View {
        Section(header: Text("Builds")) {
            ForEach(state.reports.prefix(5), id: \.runID) { report in
                HStack {
                    Text(outcomeText(report.outcome))
                    Spacer()
                    Text(format(report.createdAt)).foregroundColor(.secondary).font(.footnote)
                }
            }
            if let pending = state.pendingAction {
                LabeledContent("Planned", value: "\(pending.reason), \(format(pending.notBefore))")
            }
            if let last = state.lastActionDescription, let at = state.lastActionAt {
                LabeledContent("Last action", value: "\(last), \(format(at))")
            }
            if let url = configuration.workflowURL {
                Button("Open the workflow on GitHub") { openURL(url) }
            }
        }
    }

    private func maintenanceSection(_ configuration: BrowserBuildConfiguration) -> some View {
        Section(
            header: Text("Automatic builds"),
            footer: Text(
                configuration.canWrite ?
                    "When on, Trio turns the build workflow back on if GitHub disabled it, starts a build when the last one is over 7 days old, and re-runs builds GitHub had no Mac for. It does this outside US business hours. To do this, the build put your GH_PAT token in the app. That token can also change code and settings in your GitHub repositories, and anyone with a copy of this app can extract it."
                    :
                    "This build has no GitHub token in it, so Trio only watches the build and tells you when it needs attention."
            )
        ) {
            if configuration.canWrite {
                Toggle("Keep my build running", isOn: Binding(
                    get: { state.automaticMaintenanceEnabled },
                    set: { enabled in
                        state.automaticMaintenanceEnabled = enabled
                        Task {
                            await monitor.setAutomaticMaintenance(enabled)
                            state = await monitor.currentState
                        }
                    }
                ))
            }
        }
    }

    private var historySection: some View {
        Section(header: Text("Recent activity")) {
            ForEach(Array(state.events.prefix(10).enumerated()), id: \.offset) { _, event in
                VStack(alignment: .leading) {
                    Text(event.message).font(.footnote)
                    Text(format(event.date)).font(.caption2).foregroundColor(.secondary)
                }
            }
        }
    }

    // MARK: Helpers

    private func checkNow() async {
        isChecking = true
        await monitor.evaluate(reason: .user, force: true)
        state = await monitor.currentState
        isChecking = false
    }

    private var workflowStateText: String {
        switch state.workflowState {
        case "active": return String(localized: "On")
        case "disabled_fork": return String(localized: "Off (fork not yet enabled)")
        case "disabled_inactivity": return String(localized: "Off (disabled by GitHub for inactivity)")
        case "disabled_manually": return String(localized: "Off (disabled by hand)")
        case "deleted": return String(localized: "Deleted")
        case nil: return String(localized: "Not checked yet")
        case let .some(other): return other
        }
    }

    private var lastCheckText: String {
        guard let at = state.lastCheckAt else { return String(localized: "Never") }
        if state.lastCheckSucceeded == false {
            return "\(format(at)) (\(state.lastCheckError ?? String(localized: "failed")))"
        }
        return format(at)
    }

    private func outcomeText(_ outcome: BrowserBuildRunOutcome) -> String {
        switch outcome {
        case .built: return String(localized: "Built")
        case .nothingToBuild: return String(localized: "Nothing new to build")
        case .runnerUnavailable: return String(localized: "No Mac available at GitHub")
        case .failed: return String(localized: "Failed")
        case .cancelled: return String(localized: "Cancelled")
        case .inProgress: return String(localized: "Running")
        }
    }

    private func problemTitle(_ problem: BrowserBuildProblem) -> String {
        switch problem.kind {
        case .buildFailing:
            return String(localized: "Builds have been failing since \(format(problem.since))")
        case .workflowDisabled:
            return String(localized: "The build workflow is turned off")
        case .cannotReachRepository:
            return String(localized: "Trio cannot read your build on GitHub")
        case .noRecentBuild:
            return String(localized: "No successful build since \(format(state.lastBuiltAt))")
        }
    }

    private func problemAdvice(_ problem: BrowserBuildProblem) -> String {
        switch problem.kind {
        case .buildFailing:
            return String(
                localized: "Open the build on GitHub to see which step failed. Expired certificates, a changed Apple agreement, or a missing secret are common causes."
            )
        case .workflowDisabled:
            return String(localized: "Open your repository's Actions tab on GitHub and enable workflows, then enable the build workflow.")
        case .cannotReachRepository:
            return String(
                localized: "The token in this build may have expired or been revoked, or the repository was renamed or made private. Updating the GH_PAT secret and running a new build fixes this."
            )
        case .noRecentBuild:
            return String(
                localized: "TestFlight builds expire after 90 days. Start a build from your repository's Actions tab so this copy of Trio does not expire."
            )
        }
    }

    private func format(_ date: Date?) -> String {
        guard let date else { return String(localized: "Never") }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}
