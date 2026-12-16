import Foundation

/// The calls the browser build monitor makes to GitHub. A protocol so tests can stand in for GitHub.
protocol BrowserBuildGitHubAPI: Sendable {
    func workflow() async throws -> GitHubActions.Workflow
    func recentRuns(limit: Int) async throws -> [GitHubActions.WorkflowRun]
    func jobs(runID: Int) async throws -> [GitHubActions.Job]
    func annotations(checkRunURL: String) async throws -> [GitHubActions.Annotation]
    func errorExcerpt(jobID: Int) async throws -> String?

    func enableWorkflow() async throws
    func dispatchWorkflow() async throws
    func rerunFailedJobs(runID: Int) async throws
    func cancelRun(runID: Int) async throws

    /// When the token stops working, from GitHub's `GitHub-Authentication-Token-Expiration` header.
    var tokenExpiresAt: Date? { get async }
}

enum GitHubActionsError: Error, Equatable, LocalizedError {
    /// 401: the token expired or was revoked.
    case unauthorized
    /// 403 that is not a rate limit: the token lacks a permission.
    case forbidden(String?)
    /// 404: the repository or workflow is gone, or (for a private repository) the token cannot see it.
    case notFound
    case rateLimited(resetAt: Date?)
    case unexpectedStatus(Int)
    case notConfigured

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "GitHub did not accept the build monitor's token. It may have expired or been revoked."
        case let .forbidden(message): return "GitHub refused the request: \(message ?? "missing permission")"
        case .notFound: return "GitHub could not find the repository or its build workflow."
        case .rateLimited: return "GitHub's rate limit was reached. The monitor will try again later."
        case let .unexpectedStatus(code): return "GitHub answered with HTTP \(code)."
        case .notConfigured: return "This build has no browser build monitor settings."
        }
    }
}

/// A small URLSession client for the Actions endpoints the monitor needs.
///
/// The token is only ever sent to `api.github.com`. GitHub answers a log request with a redirect to a
/// short-lived storage URL; the redirect handler drops the Authorization header for any other host.
/// The token is never written to the log.
final class GitHubActionsClient: NSObject, BrowserBuildGitHubAPI, URLSessionTaskDelegate, @unchecked Sendable {
    static let apiHost = "api.github.com"

    private let repository: String
    private let workflowFile: String
    private let ref: String
    private let token: String?
    private let session: URLSession
    private let decoder = GitHubActions.makeDecoder()

    private let lock = NSLock()
    private var _tokenExpiresAt: Date?

    init(configuration: BrowserBuildConfiguration, sessionConfiguration: URLSessionConfiguration = .ephemeral) {
        repository = configuration.repository
        workflowFile = configuration.workflowFile
        ref = configuration.ref
        token = configuration.token
        sessionConfiguration.timeoutIntervalForRequest = 30
        sessionConfiguration.httpAdditionalHeaders = [
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "Trio-BrowserBuildMonitor"
        ]
        session = URLSession(configuration: sessionConfiguration)
        super.init()
    }

    var tokenExpiresAt: Date? {
        get async { lock.withLock { _tokenExpiresAt } }
    }

    // MARK: Reads

    func workflow() async throws -> GitHubActions.Workflow {
        try await get("/repos/\(repository)/actions/workflows/\(workflowFile)")
    }

    func recentRuns(limit: Int) async throws -> [GitHubActions.WorkflowRun] {
        let branch = ref.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ref
        let list: GitHubActions.WorkflowRunList = try await get(
            "/repos/\(repository)/actions/workflows/\(workflowFile)/runs?branch=\(branch)&per_page=\(min(max(limit, 1), 100))"
        )
        return list.workflowRuns.sorted { $0.createdAt > $1.createdAt }
    }

    func jobs(runID: Int) async throws -> [GitHubActions.Job] {
        let list: GitHubActions.JobList = try await get("/repos/\(repository)/actions/runs/\(runID)/jobs?filter=latest&per_page=100")
        return list.jobs
    }

    func annotations(checkRunURL: String) async throws -> [GitHubActions.Annotation] {
        guard let url = URL(string: checkRunURL), url.host == Self.apiHost else { return [] }
        return try await get(url.path + "/annotations")
    }

    /// The `##[error]` lines and the tail of a job's log, at most 4 KB.
    func errorExcerpt(jobID: Int) async throws -> String? {
        let data = try await send("GET", "/repos/\(repository)/actions/jobs/\(jobID)/logs")
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return Self.excerpt(fromLog: text)
    }

    static func excerpt(fromLog log: String, limit: Int = 4096) -> String {
        let lines = log.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let errors = lines.filter { $0.contains("##[error]") }
        let tail = lines.suffix(30)
        var parts: [String] = []
        if !errors.isEmpty { parts.append(errors.joined(separator: "\n")) }
        parts.append(tail.joined(separator: "\n"))
        let combined = parts.joined(separator: "\n…\n")
        return combined.count > limit ? String(combined.suffix(limit)) : combined
    }

    // MARK: Writes

    func enableWorkflow() async throws {
        _ = try await send("PUT", "/repos/\(repository)/actions/workflows/\(workflowFile)/enable")
    }

    func dispatchWorkflow() async throws {
        let body = try JSONSerialization.data(withJSONObject: ["ref": ref])
        _ = try await send("POST", "/repos/\(repository)/actions/workflows/\(workflowFile)/dispatches", body: body)
    }

    func rerunFailedJobs(runID: Int) async throws {
        _ = try await send("POST", "/repos/\(repository)/actions/runs/\(runID)/rerun-failed-jobs")
    }

    func cancelRun(runID: Int) async throws {
        do {
            _ = try await send("POST", "/repos/\(repository)/actions/runs/\(runID)/cancel")
        } catch GitHubActionsError.unexpectedStatus(409) {
            // Already finished: nothing to cancel.
        }
    }

    // MARK: Plumbing

    private func get<T: Decodable>(_ path: String) async throws -> T {
        let data = try await send("GET", path)
        return try decoder.decode(T.self, from: data)
    }

    private func send(_ method: String, _ path: String, body: Data? = nil) async throws -> Data {
        guard let url = URL(string: "https://\(Self.apiHost)\(path)") else { throw GitHubActionsError.notFound }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await session.data(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else { throw GitHubActionsError.unexpectedStatus(0) }

        if let header = http.value(forHTTPHeaderField: "GitHub-Authentication-Token-Expiration"),
           let date = Self.parseTokenExpiration(header)
        {
            lock.withLock { _tokenExpiresAt = date }
        }

        switch http.statusCode {
        case 200 ..< 300:
            return data
        case 401:
            throw GitHubActionsError.unauthorized
        case 403,
             429:
            if http.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0" || http.statusCode == 429 {
                let reset = http.value(forHTTPHeaderField: "x-ratelimit-reset").flatMap(TimeInterval.init)
                throw GitHubActionsError.rateLimited(resetAt: reset.map(Date.init(timeIntervalSince1970:)))
            }
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
            throw GitHubActionsError.forbidden(message)
        case 404:
            throw GitHubActionsError.notFound
        default:
            throw GitHubActionsError.unexpectedStatus(http.statusCode)
        }
    }

    /// GitHub documents the header but not its format. Seen as "2027-03-16 18:12:34 UTC" and with
    /// a numeric offset, so both are tried.
    static func parseTokenExpiration(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm:ss zzz", "yyyy-MM-dd HH:mm:ss Z", "yyyy-MM-dd HH:mm:ss"] {
            formatter.dateFormat = format
            formatter.timeZone = TimeZone(identifier: "UTC")
            if let date = formatter.date(from: value.trimmingCharacters(in: .whitespaces)) { return date }
        }
        return ISO8601DateFormatter().date(from: value)
    }

    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        var redirected = request
        if redirected.url?.host != Self.apiHost {
            redirected.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return redirected
    }
}
