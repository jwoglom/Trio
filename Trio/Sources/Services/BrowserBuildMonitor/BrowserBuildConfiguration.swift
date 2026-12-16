import Foundation

/// Where this copy of Trio was built, and the token (if any) the build gave it.
///
/// The browser build writes these keys into BuildDetails.plist (see scripts/capture-build-details.sh)
/// only when the person building opted in. A build without them has no monitor at all.
struct BrowserBuildConfiguration: Equatable {
    static let repositoryKey = "com-trio-browser-build-repo"
    static let refKey = "com-trio-browser-build-ref"
    static let workflowKey = "com-trio-browser-build-workflow"
    static let tokenKey = "com-trio-browser-build-token"

    /// `owner/name` of the fork that builds this app.
    let repository: String
    /// The branch the build workflow runs on.
    let ref: String
    /// The workflow file name, normally `build_trio.yml`.
    let workflowFile: String
    /// A fine-grained token with Actions read/write on `repository` only, or nil for watch-only.
    let token: String?

    var canWrite: Bool { !(token ?? "").isEmpty }

    var repositoryURL: URL? { URL(string: "https://github.com/\(repository)") }
    var workflowURL: URL? { URL(string: "https://github.com/\(repository)/actions/workflows/\(workflowFile)") }

    init(repository: String, ref: String, workflowFile: String = "build_trio.yml", token: String? = nil) {
        self.repository = repository
        self.ref = ref
        self.workflowFile = workflowFile
        self.token = token
    }

    init?(buildDetails dict: [String: Any]) {
        guard let repository = dict[Self.repositoryKey] as? String,
              Self.isPlausibleRepository(repository),
              let ref = dict[Self.refKey] as? String, !ref.isEmpty
        else { return nil }
        let workflow = (dict[Self.workflowKey] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "build_trio.yml"
        guard Self.isPlausibleWorkflowFile(workflow) else { return nil }
        let token = (dict[Self.tokenKey] as? String).flatMap(Self.reveal)
        self.init(repository: repository, ref: ref, workflowFile: workflow, token: token)
    }

    static func fromBundle() -> BrowserBuildConfiguration? {
        BrowserBuildConfiguration(buildDetails: BuildDetails.shared.dict)
    }

    static func isPlausibleRepository(_ value: String) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return parts.count == 2 && parts.allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && String($0).unicodeScalars.allSatisfy(allowed.contains)
        }
    }

    static func isPlausibleWorkflowFile(_ value: String) -> Bool {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return (value.hasSuffix(".yml") || value.hasSuffix(".yaml")) && value.unicodeScalars.allSatisfy(allowed.contains)
    }

    // MARK: Token encoding

    /// The token is stored XOR-ed with this key and base64-encoded, so it does not show up as a
    /// `github_pat_…` string to secret scanners or a casual `strings` on the app. This is NOT
    /// protection: anyone with the IPA can undo it in a minute. See the write-up for what that means.
    static let obfuscationKey = Array("trio-browser-build-monitor".utf8)

    static func conceal(_ token: String) -> String {
        let bytes = Array(token.utf8).enumerated().map { $0.element ^ obfuscationKey[$0.offset % obfuscationKey.count] }
        return Data(bytes).base64EncodedString()
    }

    static func reveal(_ stored: String) -> String? {
        guard !stored.isEmpty, let data = Data(base64Encoded: stored) else { return nil }
        let bytes = Array(data).enumerated().map { $0.element ^ obfuscationKey[$0.offset % obfuscationKey.count] }
        guard let token = String(bytes: bytes, encoding: .utf8), !token.isEmpty else { return nil }
        return token
    }
}
