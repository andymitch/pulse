import Foundation
import Security

let githubURL = URL(string: "https://api.github.com/graphql")!
let linearURL = URL(string: "https://api.linear.app/graphql")!

private let reposQuery = "query($org: String!) { organization(login: $org) { repositories(first: 100, orderBy: {field: PUSHED_AT, direction: DESC}) { nodes { name pushedAt isArchived } } } }"
private let prsQuery = "query($owner: String!, $name: String!, $after: String) { repository(owner: $owner, name: $name) { pullRequests(states: MERGED, first: 100, after: $after, orderBy: {field: UPDATED_AT, direction: DESC}) { pageInfo { hasNextPage endCursor } nodes { number title url headRefName createdAt mergedAt updatedAt additions author { __typename login ... on User { name email } } } } } }"
private let closedIssuesQuery = "query($owner: String!, $name: String!, $after: String) { repository(owner: $owner, name: $name) { issues(states: CLOSED, first: 100, after: $after, orderBy: {field: UPDATED_AT, direction: DESC}) { pageInfo { hasNextPage endCursor } nodes { number title url createdAt closedAt updatedAt stateReason author { login } assignees(first: 1) { nodes { login } } } } } }"
private let issuesQuery = "query($after: String, $since: DateTimeOrDuration) { issues(first: 100, after: $after, includeArchived: true, orderBy: updatedAt, filter: {updatedAt: {gt: $since}}) { pageInfo { hasNextPage endCursor } nodes { id identifier title url createdAt completedAt creator { name } assignee { name } } } }"

struct SyncError: Error, CustomStringConvertible {
    let description: String
}

private struct Response<T: Decodable>: Decodable {
    struct Message: Decodable { let message: String }
    let data: T?
    let errors: [Message]?
}

private struct PageInfo: Decodable {
    let hasNextPage: Bool
    let endCursor: String?
}

private struct Page<T: Decodable>: Decodable {
    let pageInfo: PageInfo
    let nodes: [T]
}

struct Nodes<T: Decodable>: Decodable {
    let nodes: [T]
}

struct Named: Decodable {
    let name: String
}

private struct ReposData: Decodable {
    struct Org: Decodable { let repositories: Nodes<Repo> }
    struct Repo: Decodable { let name: String; let pushedAt: String?; let isArchived: Bool }
    let organization: Org
}

private struct PRsData: Decodable {
    struct Repo: Decodable { let pullRequests: Page<PR> }
    struct PR: Decodable {
        struct Author: Decodable { let __typename: String; let login: String; let name, email: String? }
        let number: Int
        let title, url, headRefName: String
        let createdAt: String
        let mergedAt: String
        let updatedAt: String
        let additions: Int
        let author: Author?
    }
    let repository: Repo
}

private struct ClosedIssuesData: Decodable {
    struct Login: Decodable { let login: String }
    struct Issue: Decodable {
        let number: Int
        let title, url, createdAt, updatedAt: String
        let closedAt, stateReason: String?
        let author: Login?
        let assignees: Nodes<Login>
    }
    struct Repo: Decodable { let issues: Page<Issue> }
    let repository: Repo
}

private struct IssuesData: Decodable {
    struct Issue: Decodable {
        let id, identifier, title, url, createdAt: String
        let completedAt: String?
        let creator, assignee: Named?
    }
    let issues: Page<Issue>
}

private let api: URLSession = {
    let config = URLSessionConfiguration.default
    config.timeoutIntervalForRequest = 20
    config.timeoutIntervalForResource = 60
    return URLSession(configuration: config)
}()

private func send(_ req: URLRequest) async throws -> (Data, URLResponse) {
    do {
        return try await api.data(for: req)
    } catch let error as URLError where error.code == .networkConnectionLost || error.code == .timedOut {
        // After sleep the pooled connection is dead, and flush() keeps using it. Only a new session opens a new one.
        let config = api.configuration
        config.waitsForConnectivity = true
        let fresh = URLSession(configuration: config)
        defer { fresh.finishTasksAndInvalidate() }
        return try await fresh.data(for: req)
    }
}

func gql<T: Decodable>(_ url: URL, auth: String, _ query: String, _ variables: [String: Any] = [:]) async throws -> T {
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue(auth, forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
    let (data, resp) = try await send(req)
    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
    guard let decoded = try? JSONDecoder().decode(Response<T>.self, from: data) else {
        throw SyncError(description: "\(url.host ?? "") HTTP \(status): \(String(decoding: data.prefix(300), as: UTF8.self))")
    }
    if let errors = decoded.errors, !errors.isEmpty {
        throw SyncError(description: "\(url.host ?? ""): " + errors.map(\.message).joined(separator: "; "))
    }
    guard let result = decoded.data else { throw SyncError(description: "\(url.host ?? ""): empty response") }
    return result
}

let iso = ISO8601DateFormatter()

private func window(_ db: DB, _ key: String) -> (since: String, start: String) {
    (db.meta(key) ?? iso.string(from: Date().addingTimeInterval(-365 * 86400)), iso.string(from: Date()))
}

func ghAccounts() -> [String] {
    struct Status: Decodable { struct Account: Decodable { let login: String; let active: Bool }; let hosts: [String: [Account]] }
    guard let out = try? shell("gh auth status --json hosts 2>/dev/null"),
          let status = try? JSONDecoder().decode(Status.self, from: Data(out.utf8)) else { return [] }
    return (status.hosts["github.com"] ?? []).sorted { $0.active && !$1.active }.map(\.login)
}

func ghOrgs(account: String) -> [String] {
    let out = (try? shell("GH_TOKEN=$(gh auth token -u \(quoted(account))) gh api user/orgs --jq '.[].login'")) ?? ""
    return out.split(separator: "\n").map(String.init)
}

func ghToken(_ account: String) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-lc", account.isEmpty ? "gh auth token" : "gh auth token -u \(quoted(account))"]
    let out = Pipe(), err = Pipe()
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = out
    p.standardError = err
    try p.run()
    killAfter(p, 30)
    p.waitUntilExit()
    let token = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard p.terminationStatus == 0, !token.isEmpty else {
        throw SyncError(description: "gh auth token failed: " + String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }
    return token
}

private let keychainQuery: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "pulse",
    kSecAttrAccount as String: "linear",
]

private func keyFile(_ dir: URL) -> URL { dir.appendingPathComponent("linear-key") }

func writePrivate(_ data: Data, to url: URL) throws {
    try? FileManager.default.removeItem(at: url)
    guard FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
        throw SyncError(description: "Couldn't save \(url.lastPathComponent)")
    }
}

func linearKey(in dir: URL = project.dir, connections: Connections = settings.connections) -> String? {
    guard !CommandLine.arguments.contains("--self-test"), connections.linear != nil else { return nil }
    return (try? Data(contentsOf: keyFile(dir))).flatMap { String(data: $0, encoding: .utf8) }
}

func legacyLinearKey() -> Data? {
    var query = keychainQuery
    query[kSecReturnData as String] = true
    var out: AnyObject?
    guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
    SecItemDelete(keychainQuery as CFDictionary)
    return data
}

func removeLinearKey() {
    try? FileManager.default.removeItem(at: keyFile(project.dir))
    SecItemDelete(keychainQuery as CFDictionary)
}

func saveLinearKey(_ key: String) async throws {
    struct Viewer: Decodable { struct V: Decodable { let id: String }; let viewer: V }
    let _: Viewer = try await gql(linearURL, auth: key, "{ viewer { id } }")
    try FileManager.default.createDirectory(at: project.dir, withIntermediateDirectories: true)
    try writePrivate(Data(key.utf8), to: keyFile(project.dir))
}

func syncGitHub(_ db: DB, token: String, github: Connections.GitHub) async throws {
    let auth = "bearer \(token)"
    let (since, start) = window(db, "github_since")
    guard !github.scope.isEmpty else { return }
    var repos = github.repos.compactMap { slug -> (owner: String, name: String)? in
        let parts = slug.split(separator: "/").map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }
    if github.repos.isEmpty {
        let found: ReposData = try await gql(githubURL, auth: auth, reposQuery, ["org": github.org])
        repos = found.organization.repositories.nodes.filter { !$0.isArchived && ($0.pushedAt ?? "") >= since }.map { (github.org, $0.name) }
    }
    for repo in repos {
        var after: String?
        while true {
            let page: PRsData = try await gql(githubURL, auth: auth, prsQuery, ["owner": repo.owner, "name": repo.name, "after": after ?? NSNull()])
            let prs = page.repository.pullRequests
            let fresh = prs.nodes.prefix { $0.updatedAt >= since }
            try db.transaction {
                for pr in fresh where pr.author?.__typename != "Bot" {
                    let login = pr.author?.login ?? "ghost"
                    try db.query("INSERT OR REPLACE INTO items (id, connection, kind, identifier, title, url, container, branch, author, state, created_at, closed_at, size) VALUES (?, 'github', 'pr', ?, ?, ?, ?, ?, ?, 'merged', ?, ?, ?)",
                                 ["github:\(repo.name)#\(pr.number)", "\(repo.name)#\(pr.number)", pr.title, pr.url, repo.name, pr.headRefName, login, pr.createdAt, pr.mergedAt, pr.additions])
                    try db.identify("github", handle: login, name: pr.author?.name.flatMap { $0.isEmpty ? nil : $0 } ?? login, email: pr.author?.email)
                }
            }
            guard fresh.count == prs.nodes.count, prs.pageInfo.hasNextPage else { break }
            after = prs.pageInfo.endCursor
        }
        after = nil
        while github.issues != .off {
            let page: ClosedIssuesData = try await gql(githubURL, auth: auth, closedIssuesQuery, ["owner": repo.owner, "name": repo.name, "after": after ?? NSNull()])
            let issues = page.repository.issues
            let fresh = issues.nodes.prefix { $0.updatedAt >= since }
            try db.transaction {
                for i in fresh {
                    try db.query("INSERT OR REPLACE INTO items (id, connection, kind, identifier, title, url, container, author, assignee, state, created_at, closed_at) VALUES (?, 'github', 'ticket', ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                                 ["github:issue:\(repo.name)#\(i.number)", "\(repo.name)#\(i.number)", i.title, i.url, repo.name, i.author?.login, i.assignees.nodes.first?.login ?? (github.issues == .all ? github.account : nil),
                                  i.stateReason?.lowercased(), i.createdAt, i.stateReason == "COMPLETED" ? i.closedAt : nil])
                }
            }
            guard fresh.count == issues.nodes.count, issues.pageInfo.hasNextPage else { break }
            after = issues.pageInfo.endCursor
        }
    }
    try db.setMeta("github_since", start)
}

private struct UsersData: Decodable {
    struct User: Decodable { let name, email: String }
    struct Org: Decodable { let urlKey: String }
    let viewer: User
    struct Project: Decodable { let name: String }
    let users: Nodes<User>
    let organization: Org
    let projects: Nodes<Project>
}

func syncLinear(_ db: DB, key: String) async throws {
    let people: UsersData = try await gql(linearURL, auth: key, "{ viewer { name email } organization { urlKey } users(first: 250, includeDisabled: true) { nodes { name email } } projects(first: 250) { nodes { name } } }")
    try db.transaction {
        for u in people.users.nodes where !u.email.hasSuffix(".linear.app") {
            try db.identify("linear", handle: u.name, name: u.name, email: u.email)
        }
        try db.setMeta("me", displayName(people.viewer.name))
        try db.setMeta("linear_workspace", people.organization.urlKey)
        try db.set(people.projects.nodes.map(\.name), "linear_projects")
        try fixSubjects(db)
    }
    let (since, start) = window(db, "linear_since")
    var after: String?
    while true {
        let page: IssuesData = try await gql(linearURL, auth: key, issuesQuery, ["after": after ?? NSNull(), "since": since])
        try db.transaction {
            for i in page.issues.nodes {
                try db.query("INSERT OR REPLACE INTO items (id, connection, kind, identifier, title, url, author, assignee, created_at, closed_at) VALUES (?, 'linear', 'ticket', ?, ?, ?, ?, ?, ?, ?)",
                             [i.id, i.identifier, i.title, i.url, i.creator?.name, i.assignee?.name, i.createdAt, i.completedAt])
            }
        }
        guard page.issues.pageInfo.hasNextPage else { break }
        after = page.issues.pageInfo.endCursor
    }
    try db.setMeta("linear_since", start)
}
