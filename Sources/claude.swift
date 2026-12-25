/// Claude item: the share of the weekly Claude limit left, with the day and hour it resets,
/// above ("45% SUN10PM"); the context tokens of the Claude Code session written to last below
/// ("CTX 184K"). The weekly figure comes from the usage endpoint Claude Code itself reads, with
/// the token Claude Code keeps in the keychain, once a minute (the endpoint refuses frequent
/// polling); the context figure from the newest session transcript, every second.
import AppKit

private let CLAUDE_CONTEXT_REFRESH_SECONDS = 1.0
private let CLAUDE_USAGE_REFRESH_SECONDS = 60.0
private let CLAUDE_USAGE_URL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
private let CLAUDE_KEYCHAIN_SERVICE = "Claude Code-credentials"
private let CLAUDE_PROJECTS_PATH = NSHomeDirectory() + "/.claude/projects"
/// Bytes read from the end of a transcript; the last assistant turn lies well within them.
private let CLAUDE_TRANSCRIPT_TAIL_BYTES: UInt64 = 512 * 1024
/// The weekly limit left at or below this share is drawn in red.
private let CLAUDE_WEEK_CRITICAL_PERCENT_LEFT = 10.0
private let CLAUDE_AUTOSAVE_NAME = "capybarClaude"
private let CLAUDE_WIDEST_TEXTS = ["100% WED12AM", "CTX 999K"]

/// The weekly limit as the usage endpoint reports it.
struct WeeklyUsage: Equatable, Sendable {
    /// Percent of the weekly limit used, 0...100.
    var usedPercent: Double
    /// When the weekly window starts anew; nil when the endpoint gives no time.
    var resetsAt: Date?
}

/// Reads the weekly limit from the usage endpoint's answer (`seven_day.utilization`, `seven_day.resets_at`).
/// @param data The response body. @returns The weekly usage; nil when the body holds no `seven_day.utilization`.
func parseWeeklyUsage(_ data: Data) -> WeeklyUsage? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let week = root["seven_day"] as? [String: Any],
          let used = (week["utilization"] as? NSNumber)?.doubleValue else { return nil }
    return WeeklyUsage(usedPercent: used, resetsAt: (week["resets_at"] as? String).flatMap(parseIsoDate))
}

/// Parses an ISO 8601 time with or without fractional seconds.
/// @param text The time, e.g. "2026-12-27T21:00:00+00:00". @returns The date; nil when it does not parse.
private func parseIsoDate(_ text: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    if let date = formatter.date(from: text) { return date }
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: text)
}

/// Formats the reset time as weekday and hour, "SUN10PM".
/// @param date The reset time. @param timeZone Zone the hour is told in. @returns The short text.
func formatResetTime(_ date: Date, timeZone: TimeZone = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "EEEha"
    return formatter.string(from: date).uppercased()
}

/// The upper line: the weekly limit left and when it resets.
/// @param usage The last reading; nil before the first one. @returns "45% SUN10PM", dashes for what is unknown.
func formatWeeklyLine(_ usage: WeeklyUsage?, timeZone: TimeZone = .current) -> String {
    guard let usage else { return "--% ---" }
    let left = Int((100 - usage.usedPercent).rounded())
    return "\(max(left, 0))% \(usage.resetsAt.map { formatResetTime($0, timeZone: timeZone) } ?? "---")"
}

/// The context of the last assistant turn in a transcript's tail: its input, cache creation,
/// cache read and output tokens summed, which is what the next turn sends.
/// @param text The end of a `.jsonl` transcript, one entry per line; a partial first line is skipped.
/// @returns The token count; nil when the tail holds no assistant turn with usage.
func contextTokens(fromTranscriptTail text: String) -> Int? {
    for line in text.split(separator: "\n").reversed() where line.contains("\"usage\"") {
        guard let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              entry["type"] as? String == "assistant",
              let usage = (entry["message"] as? [String: Any])?["usage"] as? [String: Any] else { continue }
        let total = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"]
            .reduce(0) { $0 + ((usage[$1] as? NSNumber)?.intValue ?? 0) }
        if total > 0 { return total }
    }
    return nil
}

/// The lower line: context tokens as "CTX 184K", "CTX 1.2M", "CTX 950"; "CTX --" when unknown.
/// @param tokens The count or nil. @returns The text.
func formatContextLine(_ tokens: Int?) -> String {
    guard let tokens else { return "CTX --" }
    if tokens >= 999_500 { return String(format: "CTX %.1fM", Double(tokens) / 1_000_000) }
    if tokens >= 1000 { return "CTX \(Int((Double(tokens) / 1000).rounded()))K" }
    return "CTX \(tokens)"
}

/// The most recently written session transcript: a `.jsonl` directly inside a project folder
/// (subagent transcripts in deeper folders are left out).
/// @returns Its path and modification time; nil when there is none.
private func newestTranscript() -> (path: String, modified: Date)? {
    let manager = FileManager.default
    var newest: (path: String, modified: Date)?
    for project in (try? manager.contentsOfDirectory(atPath: CLAUDE_PROJECTS_PATH)) ?? [] {
        let folder = CLAUDE_PROJECTS_PATH + "/" + project
        for file in (try? manager.contentsOfDirectory(atPath: folder)) ?? [] where file.hasSuffix(".jsonl") {
            let path = folder + "/" + file
            guard let modified = (try? manager.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { continue }
            if newest.map({ modified > $0.modified }) ?? true { newest = (path, modified) }
        }
    }
    return newest
}

/// Reads the last CLAUDE_TRANSCRIPT_TAIL_BYTES of a file.
/// @param path The file. @returns Its tail as text; nil when it cannot be read.
private func readTail(of path: String) -> String? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    guard let size = try? handle.seekToEnd() else { return nil }
    let start = size > CLAUDE_TRANSCRIPT_TAIL_BYTES ? size - CLAUDE_TRANSCRIPT_TAIL_BYTES : 0
    guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return nil }
    let text = String(decoding: data, as: UTF8.self)
    return start > 0 ? String(text.drop { $0 != "\n" }) : text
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

/// The item's state: the last weekly reading and context count, each refreshed on its own clock.
/// It lives as long as capybar, so its closures hold it strongly.
@MainActor private final class ClaudeItem {
    private let item: NSStatusItem
    private var weekly: WeeklyUsage?
    private var context: Int?
    private var lastTranscript: (path: String, modified: Date)?
    private let readQueue = DispatchQueue(label: "\(BUNDLE_IDENTIFIER).claude")

    init(_ item: NSStatusItem) { self.item = item }

    func start() {
        scheduleRepeatingTimer(every: CLAUDE_CONTEXT_REFRESH_SECONDS) { [weak self] in self?.refreshContext() }.fire()
        scheduleRepeatingTimer(every: CLAUDE_USAGE_REFRESH_SECONDS) { [weak self] in self?.refreshWeekly() }.fire()
    }

    /// Re-reads the newest transcript off the main thread when it changed since the last read.
    private func refreshContext() {
        let previous = lastTranscript
        readQueue.async {
            guard let newest = newestTranscript() else { return }
            guard previous?.path != newest.path || previous?.modified != newest.modified else { return }
            let tokens = readTail(of: newest.path).flatMap(contextTokens(fromTranscriptTail:))
            performOnMain {
                self.lastTranscript = newest
                if let tokens { self.context = tokens } else if previous?.path != newest.path { self.context = nil }
                self.draw()
            }
        }
    }

    /// Asks the usage endpoint for the weekly limit; a failed answer keeps the last reading.
    private func refreshWeekly() {
        readQueue.async {
            guard let token = readClaudeToken() else {
                logFailureOnce(key: "claude token", "Claude Code token not found in the keychain item \(CLAUDE_KEYCHAIN_SERVICE)")
                return
            }
            var request = URLRequest(url: CLAUDE_USAGE_URL, timeoutInterval: 20)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
            URLSession.shared.dataTask(with: request) { data, response, error in
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                guard status == 200, let data, let usage = parseWeeklyUsage(data) else {
                    logFailureOnce(key: "claude usage \(status)", "Claude usage request failed: status \(status) \(error?.localizedDescription ?? "")")
                    return
                }
                performOnMain {
                    self.weekly = usage
                    self.draw()
                }
            }.resume()
        }
        draw()
    }

    private func draw() {
        let critical = weekly.map { 100 - $0.usedPercent <= CLAUDE_WEEK_CRITICAL_PERCENT_LEFT } ?? false
        showTwoLines(on: item, top: formatWeeklyLine(weekly), topCritical: critical, bottom: formatContextLine(context), widest: CLAUDE_WIDEST_TEXTS)
    }
}

@MainActor private var claudeItem: ClaudeItem?

/// Adds the Claude item to the menu bar and starts both readings; its menu holds only Quit.
@MainActor func startClaude() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.autosaveName = CLAUDE_AUTOSAVE_NAME
    item.menu = makeQuitMenu()
    let claude = ClaudeItem(item)
    claudeItem = claude
    claude.start()
}
