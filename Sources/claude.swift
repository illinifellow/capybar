/// Claude item: the share of the weekly Claude limit left above ("45%"), coloured from red at
/// 0% to green at 100%; the context tokens of the Claude Code session written to last below
/// ("184K"). A click lists the account, the weekly limits in detail (resets, scoped shares, where
/// the week went) and every agent at work: each Claude Code session and subagent written to in
/// the last hour (title, folder, last action, how long it runs, context) and the other agent
/// programs running. The limits come from the usage endpoint Claude Code itself reads, with the token Claude Code
/// keeps in the keychain, once a minute (the endpoint refuses frequent polling); the session
/// from the newest transcript, every second.
import AppKit

private let CLAUDE_CONTEXT_REFRESH_SECONDS = 1.0
private let CLAUDE_USAGE_REFRESH_SECONDS = 60.0
/// The least time between two usage requests when the menu opens.
private let CLAUDE_USAGE_MIN_SECONDS = 10.0
/// The usage answer Claude Code's status line keeps; younger than CLAUDE_USAGE_REFRESH_SECONDS it is read instead of asking again.
private let CLAUDE_STATUS_LINE_CACHE_PATH = NSHomeDirectory() + "/.claude/cache/usage.json"
/// UserDefaults key of the last usage answer, shown at once after a restart and while the endpoint refuses.
private let CLAUDE_LAST_USAGE_KEY = "claudeLastUsage"
private let CLAUDE_USAGE_URL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
private let CLAUDE_KEYCHAIN_SERVICE = "Claude Code-credentials"
private let CLAUDE_PROJECTS_PATH = NSHomeDirectory() + "/.claude/projects"
/// Bytes read from the end of a transcript; the last assistant turn lies well within them.
private let CLAUDE_TRANSCRIPT_TAIL_BYTES: UInt64 = 512 * 1024
/// Hue of a full allowance (green); an empty one is hue 0 (red), the shares between in between.
private let CLAUDE_FULL_HUE: CGFloat = 120.0 / 360
private let CLAUDE_COLOR_SATURATION: CGFloat = 0.8
private let CLAUDE_COLOR_BRIGHTNESS: CGFloat = 0.9
private let CLAUDE_WIDEST_TEXTS = ["100%", "99.9%", "999K", "9.9M"]
private let UNKNOWN = "—"

/// One named share of a limit, as the endpoint lists it.
struct NamedShare: Equatable, Sendable {
    var name: String
    var percent: Double
}

/// The limits as the usage endpoint reports them.
struct ClaudeLimits: Equatable, Sendable {
    /// Percent of the weekly limit used, 0...100.
    var weekUsed: Double
    var weekResetsAt: Date?
    var weekStartedAt: Date?
    /// Weekly limits of their own for one model (`limits` of kind `weekly_scoped`).
    var scoped: [NamedShare] = []
    /// Where the week went, each as a share of the whole weekly limit (`seven_day_breakdown`).
    var breakdown: [NamedShare] = []
}

/// Reads the limits from the usage endpoint's answer.
/// @param data The response body.
/// @returns The limits; nil when the body holds no `seven_day.utilization`, so the last reading stays.
func parseClaudeLimits(_ data: Data) -> ClaudeLimits? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let week = root["seven_day"] as? [String: Any],
          let used = number(week["utilization_precise"]) ?? number(week["utilization"]) else { return nil }
    let breakdownRoot = root["seven_day_breakdown"] as? [String: Any]
    var limits = ClaudeLimits(weekUsed: used, weekResetsAt: date(week["resets_at"]), weekStartedAt: date(breakdownRoot?["window_started_at"]))
    for limit in root["limits"] as? [[String: Any]] ?? [] where limit["kind"] as? String == "weekly_scoped" {
        let name = ((limit["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
        if let name, let percent = number(limit["percent_precise"]) ?? number(limit["percent"]) { limits.scoped.append(NamedShare(name: name, percent: percent)) }
    }
    for row in breakdownRoot?["rows"] as? [[String: Any]] ?? [] {
        if let name = row["display_name"] as? String, let percent = number(row["percent_of_limit"]) { limits.breakdown.append(NamedShare(name: name, percent: percent)) }
    }
    return limits
}

private func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

private func date(_ value: Any?) -> Date? {
    guard let text = value as? String else { return nil }
    let formatter = ISO8601DateFormatter()
    if let parsed = formatter.date(from: text) { return parsed }
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: text)
}

/// The share of the weekly limit left, unrounded (one decimal as the usage endpoint gives it), never below 0.
/// @param usedPercent Percent used; nil before the first reading. @returns "44.8%", "45%" for a whole value, "--%" when unknown.
func formatWeeklyLeft(_ usedPercent: Double?) -> String {
    guard let usedPercent else { return "--%" }
    return formatPercent(max(100 - usedPercent, 0))
}

/// The hue for the share left: 0 (red) at 0%, CLAUDE_FULL_HUE (green) at 100%, linear between.
/// @param usedPercent Percent used. @returns The hue, 0...1 of the colour circle.
func weeklyLeftHue(_ usedPercent: Double) -> CGFloat {
    CLAUDE_FULL_HUE * CGFloat(min(max(100 - usedPercent, 0), 100) / 100)
}

/// The last assistant turn of a session, as its transcript records it.
struct SessionTurn: Equatable, Sendable {
    var inputTokens = 0
    var cacheWriteTokens = 0
    var cacheReadTokens = 0
    var outputTokens = 0
    var model: String?
    /// The session's working folder.
    var folder: String?
    var branch: String?
    var answeredAt: Date?
    var sessionId: String?

    /// What the next turn sends: everything this turn read and wrote.
    var contextTokens: Int { inputTokens + cacheWriteTokens + cacheReadTokens + outputTokens }
}

/// The last assistant turn with token usage in a transcript's tail.
/// @param text The end of a `.jsonl` transcript, one entry per line; a partial first line is skipped.
/// @returns The turn; nil when the tail holds no assistant turn with usage (a synthetic turn of zero tokens does not count).
func lastSessionTurn(fromTranscriptTail text: String) -> SessionTurn? {
    for line in text.split(separator: "\n").reversed() where line.contains("\"usage\"") {
        guard let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              entry["type"] as? String == "assistant", let message = entry["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any] else { continue }
        let tokens = { (key: String) in Int(number(usage[key]) ?? 0) }
        let turn = SessionTurn(inputTokens: tokens("input_tokens"), cacheWriteTokens: tokens("cache_creation_input_tokens"),
                               cacheReadTokens: tokens("cache_read_input_tokens"), outputTokens: tokens("output_tokens"),
                               model: message["model"] as? String, folder: entry["cwd"] as? String, branch: entry["gitBranch"] as? String,
                               answeredAt: date(entry["timestamp"]), sessionId: entry["sessionId"] as? String)
        if turn.contextTokens > 0 { return turn }
    }
    return nil
}

/// The lower line: context tokens as "184K", "1.2M", "950"; "--" when unknown.
/// @param tokens The count or nil. @returns The text.
func formatContextLine(_ tokens: Int?) -> String {
    guard let tokens else { return "--" }
    if tokens >= 999_500 { return String(format: "%.1fM", Double(tokens) / 1_000_000) }
    if tokens >= 1000 { return "\(Int((Double(tokens) / 1000).rounded()))K" }
    return "\(tokens)"
}

/// The limit rows of the menu.
/// @param limits The last reading; nil before the first. @param timeZone Zone times are told in.
/// @returns Week used and left, its reset and start, the scoped weekly limits, where the week went.
func claudeLimitRows(_ limits: ClaudeLimits?, timeZone: TimeZone = .current) -> [InfoRow] {
    guard let limits else { return [InfoRow(label: "Week", value: UNKNOWN)] }
    var rows = [InfoRow(label: "Week used", value: formatPercent(limits.weekUsed)),
                InfoRow(label: "Week left", value: formatPercent(max(100 - limits.weekUsed, 0))),
                InfoRow(label: "Resets", value: limits.weekResetsAt.map { formatMenuTime($0, timeZone: timeZone) } ?? UNKNOWN)]
    if let started = limits.weekStartedAt { rows.append(InfoRow(label: "Week began", value: formatMenuTime(started, timeZone: timeZone))) }
    rows += limits.scoped.map { InfoRow(label: "\($0.name) week", value: formatPercent($0.percent)) }
    rows += limits.breakdown.map { InfoRow(label: "   \($0.name)", value: formatPercent($0.percent)) }
    return rows
}

/// A usage percent with its decimal: one decimal, none for a whole value.
/// @param percent The percent; float noise below a tenth (100 - 55.3) is dropped. @returns "44.8%", "45%".
func formatPercent(_ percent: Double) -> String {
    let tenths = (percent * 10).rounded()
    return tenths.truncatingRemainder(dividingBy: 10) == 0 ? "\(Int(tenths / 10))%" : String(format: "%.1f%%", tenths / 10)
}

/// A time for a menu row: "Sun 27 Dec, 22:00".
private func formatMenuTime(_ date: Date, timeZone: TimeZone) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_GB")
    formatter.timeZone = timeZone
    formatter.dateFormat = "EEE d MMM, HH:mm"
    return formatter.string(from: date)
}

/// One Claude Code session or subagent, as its transcript tells it.
struct AgentReport: Equatable, Sendable {
    /// The session's title, or the subagent's description; nil when the transcript holds none.
    var title: String?
    var isSubagent = false
    var folder: String?
    /// The last thing it did: a tool and what for, or the first line of what it said.
    var lastAction: String?
    var startedAt: Date?
    var lastActiveAt: Date
    var turn: SessionTurn?
}

/// Longest text of a title or an action in a menu row.
private let AGENT_TEXT_LIMIT = 60
/// Input fields that say best what a tool call is doing, in order of preference.
private let TOOL_PURPOSE_KEYS = ["description", "command", "file_path", "path", "pattern", "query", "url", "prompt", "skill"]

/// Reads a session or subagent from its transcript.
/// @param head The start of the transcript (where it began, and a subagent's task).
/// @param tail Its end (title, last action, last turn, the folder it works in now, which the head gives only when the tail lacks it). @param modified When the file was last written.
/// @param isSubagent Whether the transcript is a subagent's.
/// @returns The report; never nil, fields the text lacks stay nil.
func describeAgent(head: String, tail: String, modified: Date, isSubagent: Bool) -> AgentReport {
    var report = AgentReport(isSubagent: isSubagent, lastActiveAt: modified, turn: lastSessionTurn(fromTranscriptTail: tail))
    var headFolder: String?
    for line in head.split(separator: "\n") {
        guard let entry = jsonObject(line) else { continue }
        if report.startedAt == nil { report.startedAt = date(entry["timestamp"]) }
        if headFolder == nil { headFolder = entry["cwd"] as? String }
        if isSubagent, report.title == nil, entry["type"] as? String == "user" { report.title = messageText(entry["message"]).map(shorten) }
        if report.startedAt != nil, headFolder != nil, !isSubagent || report.title != nil { break }
    }
    for line in tail.split(separator: "\n").reversed() {
        guard let entry = jsonObject(line) else { continue }
        let type = entry["type"] as? String
        if !isSubagent, report.title == nil, type == "custom-title" || type == "agent-name" || type == "summary" {
            report.title = (entry["customTitle"] ?? entry["agentName"] ?? entry["summary"]) as? String
        }
        if report.lastAction == nil, type == "assistant" { report.lastAction = lastAction(of: entry["message"]) }
        if report.folder == nil { report.folder = entry["cwd"] as? String }
        if report.lastAction != nil, report.folder != nil, isSubagent || report.title != nil { break }
    }
    if report.folder == nil { report.folder = headFolder }
    return report
}

private func jsonObject(_ line: Substring) -> [String: Any]? {
    try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
}

/// The text of a message whose content is a string or a list of text blocks.
private func messageText(_ message: Any?) -> String? {
    let content = (message as? [String: Any])?["content"]
    if let text = content as? String { return text }
    return (content as? [[String: Any]])?.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.first
}

/// The last block of an assistant message as one line: "Bash: rebuild the app" or what it said.
private func lastAction(of message: Any?) -> String? {
    guard let block = ((message as? [String: Any])?["content"] as? [[String: Any]])?.last else { return nil }
    if block["type"] as? String == "tool_use", let name = block["name"] as? String {
        let input = block["input"] as? [String: Any] ?? [:]
        let purpose = TOOL_PURPOSE_KEYS.lazy.compactMap { input[$0] as? String }.first
        return shorten(purpose.map { "\(name): \($0)" } ?? name)
    }
    return (block["text"] as? String).map(shorten)
}

/// The first line of a text, cut to AGENT_TEXT_LIMIT characters with an ellipsis.
private func shorten(_ text: String) -> String {
    let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
    return line.count > AGENT_TEXT_LIMIT ? String(line.prefix(AGENT_TEXT_LIMIT - 1)) + "…" : line
}

/// A span of time as "45 s", "12 min", "3 h 5 min", "2 d 4 h".
/// @param seconds The span; negative counts as 0. @returns The text.
func formatSpan(_ seconds: TimeInterval) -> String {
    let total = Int(max(seconds, 0))
    let days = total / 86_400, hours = total % 86_400 / 3600, minutes = total % 3600 / 60
    if days > 0 { return "\(days) d \(hours) h" }
    if hours > 0 { return "\(hours) h \(minutes) min" }
    if minutes > 0 { return "\(minutes) min" }
    return "\(total) s"
}

/// An agent still writing within this many seconds counts as working; otherwise it waits.
private let AGENT_WORKING_SECONDS: TimeInterval = 30

/// The menu rows of one Claude Code session or subagent.
/// @param report The agent. @param now The present. @param timeZone Zone times are told in.
/// @returns A row naming it and its state, then its folder, last action, running time and context.
func agentRows(_ report: AgentReport, now: Date, timeZone: TimeZone = .current) -> [InfoRow] {
    let idle = now.timeIntervalSince(report.lastActiveAt)
    let state = idle <= AGENT_WORKING_SECONDS ? "working" : "waiting \(formatSpan(idle))"
    let name = (report.isSubagent ? "↳ " : "") + (report.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled")
    var rows = [InfoRow(label: name, value: state)]
    if let folder = report.folder { rows.append(InfoRow(label: "   Folder", value: homeRelative(folder), copyable: true)) }
    if let action = report.lastAction { rows.append(InfoRow(label: "   Last", value: action)) }
    if let started = report.startedAt {
        rows.append(InfoRow(label: "   Running", value: "\(formatSpan(now.timeIntervalSince(started))), since \(formatMenuTime(started, timeZone: timeZone))"))
    }
    if let turn = report.turn { rows.append(InfoRow(label: "   Context", value: "\(formatContextLine(turn.contextTokens)) · \(turn.model ?? UNKNOWN)")) }
    return rows
}

/// A path with the home folder written as "~". @param path The path. @returns The shorter path.
func homeRelative(_ path: String) -> String {
    let home = NSHomeDirectory()
    return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}

/// The account rows of the menu, from `oauthAccount` in `~/.claude.json`.
/// @param account That object; nil when the file or the key is missing. @param timeZone Zone dates are told in.
/// @returns Name, email, plan and tier, organisation and role, subscription date.
func claudeAccountRows(_ account: [String: Any]?, timeZone: TimeZone = .current) -> [InfoRow] {
    guard let account else { return [InfoRow(label: "Account", value: UNKNOWN)] }
    let text = { (key: String) in (account[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    var rows: [InfoRow] = []
    if let name = text("displayName") ?? text("fullName") { rows.append(InfoRow(label: "Name", value: name)) }
    if let email = text("emailAddress") { rows.append(InfoRow(label: "Email", value: email, copyable: true)) }
    if let plan = text("planDisplayName") { rows.append(InfoRow(label: "Plan", value: plan)) }
    if let tier = text("organizationRateLimitTier") ?? text("userRateLimitTier") { rows.append(InfoRow(label: "Tier", value: readableTier(tier))) }
    if let organization = text("organizationName") { rows.append(InfoRow(label: "Organisation", value: organization)) }
    if let role = text("organizationRole") { rows.append(InfoRow(label: "Role", value: role)) }
    if let since = date(account["subscriptionCreatedAt"]) { rows.append(InfoRow(label: "Subscribed", value: formatMenuTime(since, timeZone: timeZone))) }
    return rows.isEmpty ? [InfoRow(label: "Account", value: UNKNOWN)] : rows
}

/// A rate limit tier as people say it: "default_claude_max_20x" reads "Max 20x".
/// @param tier The profile's tier key. @returns The readable tier; the key itself when it has no known prefix.
func readableTier(_ tier: String) -> String {
    let words = tier.replacingOccurrences(of: "default_", with: "").replacingOccurrences(of: "claude_", with: "").split(separator: "_")
    guard let first = words.first else { return tier }
    return ([first.prefix(1).uppercased() + first.dropFirst()] + words.dropFirst().map(String.init)).joined(separator: " ")
}

/// Agent programs other than Claude Code, by process name.
private let OTHER_AGENT_NAMES: Set<String> = ["codex", "grok", "agy", "opencode", "cursor-agent", "copilot", "gemini", "qwen", "aider"]

/// Reads the running agent programs from `ps -Aceo pid=,etime=,comm=` output.
/// @param output The `ps` output. @returns Name and elapsed time (`ps` format) by process id, OTHER_AGENT_NAMES only.
func parseOtherAgents(_ output: String) -> [(processId: pid_t, name: String, elapsed: String)] {
    output.split(separator: "\n").compactMap { line in
        let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard fields.count == 3, let processId = pid_t(fields[0]), OTHER_AGENT_NAMES.contains(String(fields[2])) else { return nil }
        return (processId, String(fields[2]), String(fields[1]))
    }
}

/// Transcripts written within this window count as agents at work.
private let AGENT_RECENT_SECONDS: TimeInterval = 3600
/// Bytes read from the start of a transcript for where it began.
private let TRANSCRIPT_HEAD_BYTES = 64 * 1024

/// The session transcripts in every project folder, and each session's subagent transcripts,
/// with when each was last written.
/// @returns Path, modification time and whether it is a subagent's; unsorted.
private func allTranscripts() -> [(path: String, modified: Date, isSubagent: Bool)] {
    let manager = FileManager.default
    let modified = { (path: String) in (try? manager.attributesOfItem(atPath: path))?[.modificationDate] as? Date }
    var found: [(path: String, modified: Date, isSubagent: Bool)] = []
    for project in (try? manager.contentsOfDirectory(atPath: CLAUDE_PROJECTS_PATH)) ?? [] {
        let folder = CLAUDE_PROJECTS_PATH + "/" + project
        for name in (try? manager.contentsOfDirectory(atPath: folder)) ?? [] {
            let path = folder + "/" + name
            if name.hasSuffix(".jsonl") {
                if let date = modified(path) { found.append((path, date, false)) }
            } else {
                let subagents = path + "/subagents"
                for file in (try? manager.contentsOfDirectory(atPath: subagents)) ?? [] where file.hasSuffix(".jsonl") {
                    if let date = modified(subagents + "/" + file) { found.append((subagents + "/" + file, date, true)) }
                }
            }
        }
    }
    return found
}

/// The newest session transcript (subagents left out). @returns Its path and modification time; nil when there is none.
private func newestTranscript() -> (path: String, modified: Date)? {
    allTranscripts().filter { !$0.isSubagent }.max { $0.modified < $1.modified }.map { ($0.path, $0.modified) }
}

/// Reads part of a file. @param path The file. @param fromEnd The tail when true, the head otherwise.
/// @param bytes How much. @returns The text, a partial first line of a tail dropped; nil when unreadable.
private func readPart(of path: String, fromEnd: Bool, bytes: UInt64) -> String? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    guard let size = try? handle.seekToEnd() else { return nil }
    let start = fromEnd && size > bytes ? size - bytes : 0
    guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.read(upToCount: Int(min(bytes, size))) else { return nil }
    let text = String(decoding: data, as: UTF8.self)
    return start > 0 ? String(text.drop { $0 != "\n" }) : text
}

/// Every Claude Code session and subagent written to within AGENT_RECENT_SECONDS, newest first,
/// each subagent after its session.
/// @param now The present. @returns The reports.
private func readAgents(now: Date) -> [AgentReport] {
    let recent = allTranscripts().filter { now.timeIntervalSince($0.modified) <= AGENT_RECENT_SECONDS }
    let reports = recent.map { file in
        (file, describeAgent(head: readPart(of: file.path, fromEnd: false, bytes: UInt64(TRANSCRIPT_HEAD_BYTES)) ?? "",
                             tail: readPart(of: file.path, fromEnd: true, bytes: CLAUDE_TRANSCRIPT_TAIL_BYTES) ?? "",
                             modified: file.modified, isSubagent: file.isSubagent))
    }
    let sessionKey = { (path: String) in path.hasSuffix(".jsonl") && !path.contains("/subagents/") ? String(path.dropLast(6)) : String(path.components(separatedBy: "/subagents/")[0]) }
    let sessions = reports.filter { !$0.0.isSubagent }.sorted { $0.0.modified > $1.0.modified }
    var ordered: [AgentReport] = []
    for session in sessions {
        ordered.append(session.1)
        ordered += reports.filter { $0.0.isSubagent && sessionKey($0.0.path) == sessionKey(session.0.path) }.sorted { $0.0.modified > $1.0.modified }.map(\.1)
    }
    let placed = Set(sessions.map { sessionKey($0.0.path) })
    ordered += reports.filter { $0.0.isSubagent && !placed.contains(sessionKey($0.0.path)) }.map(\.1)
    return ordered
}

/// The running agent programs other than Claude Code, with their working folders.
/// @returns One row per process: name and elapsed time, folder when `lsof` tells it.
private func readOtherAgentRows() -> [InfoRow] {
    let agents = parseOtherAgents(runCommand("/bin/ps", ["-Aceo", "pid=,etime=,comm="]).output)
    return agents.map { agent in
        let cwd = runCommand("/usr/sbin/lsof", ["-a", "-p", "\(agent.processId)", "-d", "cwd", "-Fn"]).output
            .split(separator: "\n").first { $0.hasPrefix("n") }.map { homeRelative(String($0.dropFirst())) }
        return InfoRow(label: agent.name, value: [cwd, "for \(agent.elapsed)"].compactMap { $0 }.joined(separator: " · "))
    }
}

/// The status line's usage answer when it was written within CLAUDE_USAGE_REFRESH_SECONDS.
/// @returns The body; nil when it is missing or older.
private func freshStatusLineUsage() -> Data? {
    guard let modified = (try? FileManager.default.attributesOfItem(atPath: CLAUDE_STATUS_LINE_CACHE_PATH))?[.modificationDate] as? Date,
          Date().timeIntervalSince(modified) < CLAUDE_USAGE_REFRESH_SECONDS else { return nil }
    return FileManager.default.contents(atPath: CLAUDE_STATUS_LINE_CACHE_PATH)
}

/// Reads `oauthAccount` from `~/.claude.json`. @returns The object; nil when the file or the key is missing.
private func readClaudeAccount() -> [String: Any]? {
    guard let data = FileManager.default.contents(atPath: NSHomeDirectory() + "/.claude.json"),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return root["oauthAccount"] as? [String: Any]
}

/// Reads Claude Code's OAuth access token from the keychain through `security`, the program
/// Claude Code's own status line uses, so no new keychain permission is asked.
/// @returns The token; nil when the item is missing or unreadable.
private func readClaudeToken() -> String? {
    let result = runCommand("/usr/bin/security", ["find-generic-password", "-s", CLAUDE_KEYCHAIN_SERVICE, "-w"])
    guard result.succeeded, let root = try? JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any],
          let token = (root["claudeAiOauth"] as? [String: Any])?["accessToken"] as? String else { return nil }
    return token
}

/// Everything the drop-down shows, read off the main thread.
private struct ClaudeMenuState: @unchecked Sendable {
    var account: [InfoRow]
    var agents: [InfoRow]
    var others: [InfoRow]
}

/// The item's state and its drop-down: the last limits and context count, each refreshed on
/// its own clock, and while the menu is open the account, limits and agents every second.
/// It lives as long as capybar, so its closures hold it strongly.
@MainActor private final class ClaudeItem: NSObject, NSMenuDelegate {
    private var item: BarSegment?
    private var limits: ClaudeLimits?
    private var context: Int?
    private var lastTranscript: (path: String, modified: Date)?
    private let readQueue = DispatchQueue(label: "\(BUNDLE_IDENTIFIER).claude")
    private var accountSection: MenuSection?
    private var limitSection: MenuSection?
    private var agentSection: MenuSection?
    private var otherSection: MenuSection?
    private let timer = OpenMenuTimer()
    private var limitsAskedAt = Date.distantPast

    func start(on item: BarSegment) {
        self.item = item
        // The last answer of an earlier run, else the status line's copy however old: an old figure beats a dash.
        limits = (UserDefaults.standard.data(forKey: CLAUDE_LAST_USAGE_KEY) ?? FileManager.default.contents(atPath: CLAUDE_STATUS_LINE_CACHE_PATH)).flatMap(parseClaudeLimits)
        scheduleRepeatingTimer(every: CLAUDE_CONTEXT_REFRESH_SECONDS) { self.refreshContext() }.fire()
        scheduleRepeatingTimer(every: CLAUDE_USAGE_REFRESH_SECONDS) { self.refreshLimits() }.fire()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        accountSection = MenuSection(in: menu, title: "Account", folds: false)
        menu.addItem(.separator())
        limitSection = MenuSection(in: menu, title: "Limits", folds: false)
        menu.addItem(.separator())
        agentSection = MenuSection(in: menu, title: "Claude Code agents, last hour", folds: false)
        menu.addItem(.separator())
        otherSection = MenuSection(in: menu, title: "Other agents", folds: false)
        appendQuit(to: menu)
        limitSection?.update(claudeLimitRows(limits))
        refreshMenu()
    }

    /// Opening asks for fresh limits too, unless they were asked for moments ago.
    func menuWillOpen(_ menu: NSMenu) {
        if Date().timeIntervalSince(limitsAskedAt) >= CLAUDE_USAGE_MIN_SECONDS { refreshLimits() }
        timer.start { self.refreshMenu() }
    }

    func menuDidClose(_ menu: NSMenu) { timer.stop() }

    /// Reads the account, agents and other agent programs off the main thread and shows them.
    private func refreshMenu() {
        readQueue.async {
            let now = Date()
            let state = ClaudeMenuState(account: claudeAccountRows(readClaudeAccount()),
                                        agents: readAgents(now: now).flatMap { agentRows($0, now: now) },
                                        others: readOtherAgentRows())
            performOnMain {
                self.accountSection?.update(state.account)
                self.limitSection?.update(claudeLimitRows(self.limits))
                self.agentSection?.update(state.agents.isEmpty ? [InfoRow(label: "None", value: "")] : state.agents)
                self.otherSection?.update(state.others.isEmpty ? [InfoRow(label: "None", value: "")] : state.others)
            }
        }
    }

    /// Re-reads the newest transcript off the main thread when it changed since the last read.
    private func refreshContext() {
        let previous = lastTranscript
        readQueue.async {
            guard let newest = newestTranscript() else { return }
            guard previous?.path != newest.path || previous?.modified != newest.modified else { return }
            let tokens = readPart(of: newest.path, fromEnd: true, bytes: CLAUDE_TRANSCRIPT_TAIL_BYTES).flatMap(lastSessionTurn(fromTranscriptTail:))?.contextTokens
            performOnMain {
                self.lastTranscript = newest
                if let tokens { self.context = tokens } else if previous?.path != newest.path { self.context = nil }
                self.draw()
            }
        }
    }

    /// Takes the limits from the status line's fresh cache, else asks the usage endpoint; a
    /// refused answer (429 when asked too often) keeps the last reading.
    private func refreshLimits() {
        limitsAskedAt = Date()
        readQueue.async {
            if let cached = freshStatusLineUsage(), let limits = parseClaudeLimits(cached) {
                return performOnMain { self.accept(limits, body: cached) }
            }
            guard let token = readClaudeToken() else {
                logFailureOnce(key: "claude token", "Claude Code token not found in the keychain item \(CLAUDE_KEYCHAIN_SERVICE)")
                return
            }
            var request = URLRequest(url: CLAUDE_USAGE_URL, timeoutInterval: 20)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
            URLSession.shared.dataTask(with: request) { data, response, error in
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                guard status == 200, let data, let limits = parseClaudeLimits(data) else {
                    logFailureOnce(key: "claude usage \(status)", "Claude usage request failed: status \(status) \(error?.localizedDescription ?? "")")
                    return
                }
                performOnMain { self.accept(limits, body: data) }
            }.resume()
        }
        draw()
    }

    /// Shows a new reading and keeps its answer for the next start.
    private func accept(_ limits: ClaudeLimits, body: Data) {
        self.limits = limits
        UserDefaults.standard.set(body, forKey: CLAUDE_LAST_USAGE_KEY)
        limitSection?.update(claudeLimitRows(limits))
        draw()
    }

    private func draw() {
        guard let item else { return }
        let color = limits.map { NSColor(hue: weeklyLeftHue($0.weekUsed), saturation: CLAUDE_COLOR_SATURATION, brightness: CLAUDE_COLOR_BRIGHTNESS, alpha: 1) }
        showTwoLines(on: item, top: formatWeeklyLeft(limits?.weekUsed), topColor: color, bottom: formatContextLine(context), widest: CLAUDE_WIDEST_TEXTS)
    }
}

@MainActor private let claudeItem = ClaudeItem()

/// Adds the Claude segment to the bar and starts its readings; a click opens the account,
/// limits and agents.
@MainActor func startClaude() {
    let menu = NSMenu()
    menu.delegate = claudeItem
    claudeItem.start(on: addBarSegment(.claude, menu: menu))
}
