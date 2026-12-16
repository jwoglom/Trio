import Foundation

/// The parts of GitHub's REST API objects that the browser build monitor reads.
///
/// Everything is optional where GitHub documents or has been seen to send `null`, so a field that
/// changes shape on GitHub's side degrades the monitor's judgement instead of failing the decode.
enum GitHubActions {
    /// `GET /repos/{owner}/{repo}/actions/workflows/{workflow_id}`
    struct Workflow: Decodable, Equatable {
        let id: Int
        let name: String?
        let path: String?
        /// One of `active`, `deleted`, `disabled_fork`, `disabled_inactivity`, `disabled_manually`.
        let state: String
    }

    /// `GET /repos/{owner}/{repo}/actions/workflows/{workflow_id}/runs`
    struct WorkflowRunList: Decodable {
        let workflowRuns: [WorkflowRun]

        enum CodingKeys: String, CodingKey {
            case workflowRuns = "workflow_runs"
        }
    }

    struct WorkflowRun: Decodable, Equatable {
        let id: Int
        let status: String?
        let conclusion: String?
        let event: String?
        let headBranch: String?
        let runAttempt: Int?
        let createdAt: Date
        let updatedAt: Date?
        let htmlURL: String?

        enum CodingKeys: String, CodingKey {
            case id
            case status
            case conclusion
            case event
            case headBranch = "head_branch"
            case runAttempt = "run_attempt"
            case createdAt = "created_at"
            case updatedAt = "updated_at"
            case htmlURL = "html_url"
        }
    }

    /// `GET /repos/{owner}/{repo}/actions/runs/{run_id}/jobs`
    struct JobList: Decodable {
        let jobs: [Job]
    }

    struct Job: Decodable, Equatable {
        let id: Int
        let name: String
        let status: String?
        let conclusion: String?
        let runnerID: Int?
        let runnerName: String?
        let labels: [String]?
        let steps: [Step]?
        let createdAt: Date?
        let startedAt: Date?
        let htmlURL: String?
        let checkRunURL: String?

        enum CodingKeys: String, CodingKey {
            case id
            case name
            case status
            case conclusion
            case runnerID = "runner_id"
            case runnerName = "runner_name"
            case labels
            case steps
            case createdAt = "created_at"
            case startedAt = "started_at"
            case htmlURL = "html_url"
            case checkRunURL = "check_run_url"
        }

        /// True when GitHub never handed this job to a runner: no runner recorded and no step that ran.
        var neverReachedARunner: Bool {
            let noRunner = (runnerID ?? 0) == 0 && (runnerName ?? "").isEmpty
            let noStepRan = (steps ?? []).allSatisfy { step in
                step.conclusion == nil || step.conclusion == "skipped"
            }
            return noRunner && noStepRan
        }
    }

    struct Step: Decodable, Equatable {
        let name: String
        let status: String?
        let conclusion: String?
        let number: Int?
    }

    /// `GET /repos/{owner}/{repo}/check-runs/{check_run_id}/annotations`
    ///
    /// GitHub reports "no runner" problems here (for example "The job was not acquired by Runner of type
    /// hosted even after multiple attempts"), not in the job log, which does not exist for such a job.
    struct Annotation: Decodable, Equatable {
        let message: String?
        let title: String?
        let annotationLevel: String?

        enum CodingKeys: String, CodingKey {
            case message
            case title
            case annotationLevel = "annotation_level"
        }
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
