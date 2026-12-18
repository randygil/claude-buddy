import Cocoa

// MARK: - The logged-in Claude account

/// Who is logged in to Claude Code, read from ~/.claude.json (re-read only when that file changes).
/// Logging out and in with another account changes it, and the Touch Bar follows.
struct ClaudeAccount: Equatable {
    var uuid: String, name: String, plan: String

    static var configURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let dir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] {
            let u = URL(fileURLWithPath: dir).appendingPathComponent(".claude.json")
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return home.appendingPathComponent(".claude.json")
    }

    private static var cache: (stamp: Date?, account: ClaudeAccount?) = (nil, nil)
    private static let lock = NSLock()

    /// nil when logged out (or Claude Code has never logged in).
    static func current() -> ClaudeAccount? {
        lock.lock(); defer { lock.unlock() }
        let url = configURL
        let stamp = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if let c = cache.stamp, c == stamp { return cache.account }
        var a: ClaudeAccount?
        if let data = try? Data(contentsOf: url),
           let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let acct = o["oauthAccount"] as? [String: Any], let uuid = acct["accountUuid"] as? String, !uuid.isEmpty {
            let email = acct["emailAddress"] as? String ?? ""
            var name = (acct["displayName"] as? String) ?? (acct["fullName"] as? String) ?? ""
            if name.isEmpty { name = email.split(separator: "@").first.map(String.init) ?? "Claude" }
            let type = (acct["organizationType"] as? String ?? "").lowercased()
            let plan = type.contains("max") ? "Max" : type.contains("pro") ? "Pro"
                : type.contains("team") ? "Team" : type.contains("enterprise") ? "Enterprise" : ""
            a = ClaudeAccount(uuid: uuid, name: name, plan: plan)
        }
        cache = (stamp, a)
        return a
    }

    /// Whether a status line snapshot was saved while this account was logged in. Snapshots from before
    /// this version (no tag) are trusted only while nobody is logged in to check against.
    static func owns(_ snapshot: URL, current: ClaudeAccount? = ClaudeAccount.current()) -> Bool {
        guard let current else { return true }
        let tag = snapshot.deletingPathExtension().appendingPathExtension("account")
        guard let saved = try? String(contentsOf: tag, encoding: .utf8) else { return false }
        return saved.trimmingCharacters(in: .whitespacesAndNewlines) == current.uuid
    }
}

// MARK: - Plan usage, shared by every session

/// Plan usage (5-hour and weekly) is account-wide, so whichever Terminal session's status line saw
/// it last knows it for all sessions, the Claude app's included (the app doesn't run status lines).
struct AccountUsage {
    var fiveHour: Double?, fiveReset: Double?
    var week: Double?, weekReset: Double?
    var at: Date   // when a status line (or the Claude app) last saved it
    var fromDesktop = false

    static let statusDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/claudebar/status")

    /// The newest of: a Terminal status line snapshot, or the Claude app's own usage sample.
    static func latest(now: Date = Date(), dir: URL = statusDir) -> AccountUsage? {
        let line = fromStatusLines(now: now, dir: dir)
        guard let app = DesktopApp.planUsage() else { return line }
        guard let line else { return app }
        return app.at > line.at.addingTimeInterval(60) ? app : line
    }

    static func fromStatusLines(now: Date = Date(), dir: URL = statusDir) -> AccountUsage? {
        let account = ClaudeAccount.current()
        for (url, saved) in statusFiles(dir) {
            guard ClaudeAccount.owns(url, current: account), let o = json(url), let rl = o["rate_limits"] as? [String: Any] else { continue }
            func window(_ key: String) -> (Double, Double)? {
                guard let w = rl[key] as? [String: Any], let used = (w["used_percentage"] as? NSNumber)?.doubleValue,
                      let reset = (w["resets_at"] as? NSNumber)?.doubleValue, reset > now.timeIntervalSince1970 else { return nil }
                return (used, reset)
            }
            var u = AccountUsage(at: saved)
            if let (used, reset) = window("five_hour") { u.fiveHour = used; u.fiveReset = reset }
            if let (used, reset) = window("seven_day") { u.week = used; u.weekReset = reset }
            if u.fiveHour != nil || u.week != nil { return u }
        }
        return nil
    }

    /// The context window another session's status line reported for this exact model. Only
    /// trusted for a plain model id (no "[1m]" marker), and never when the context is already past it.
    static func contextLimit(model: String, tokens: Int, dir: URL = statusDir) -> Int? {
        guard !model.isEmpty else { return nil }
        let base = SessionDetails.baseModel(model)
        for (url, _) in statusFiles(dir) {
            guard let o = json(url), let id = (o["model"] as? [String: Any])?["id"] as? String,
                  !id.contains("[1m]"), SessionDetails.baseModel(id) == base,
                  let size = (o["context_window"] as? [String: Any])?["context_window_size"] as? Int,
                  size > 0, tokens <= size else { continue }
            return size
        }
        return nil
    }

    /// Status line snapshots, newest first.
    private static func statusFiles(_ dir: URL) -> [(URL, Date)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { u in (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate.map { (u, $0) } }
            .sorted { $0.1 > $1.1 }
    }

    private static func json(_ url: URL) -> [String: Any]? {
        (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}

// MARK: - Today's totals across every session

/// Tokens, prompts and sessions since midnight, read from all Claude Code transcripts
/// (Terminal and the Claude app alike). Reads only the bytes added since the last pass.
final class TodayStats {
    struct Totals: Equatable { var tokens = 0; var output = 0; var prompts = 0; var sessions = 0 }

    private(set) var totals = Totals()
    private var lastRun = -1e9
    private var busy = false
    private let queue = DispatchQueue(label: "touchbarclaude.todaystats", qos: .utility)

    // Only touched on `queue`.
    private var dayStart = Date.distantPast
    private var startISO = ""
    private var files: [String: (offset: UInt64, tail: Data)] = [:]
    private var replies: [String: (tokens: Int, output: Int)] = [:]   // per API reply, deduped by message id
    private var prompts = Set<String>()
    private var sessionIds = Set<String>()
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    func refresh(ifOlderThan age: Double) {
        let now = CACurrentMediaTime()
        guard !busy, now - lastRun >= age else { return }
        busy = true
        lastRun = now
        queue.async { [weak self] in
            guard let self else { return }
            let t = self.scan()
            DispatchQueue.main.async { self.totals = t; self.busy = false }
        }
    }

    private func scan() -> Totals {
        let start = Calendar.current.startOfDay(for: Date())
        if start != dayStart {   // a new day: start over
            dayStart = start
            startISO = iso.string(from: start)   // transcripts use the same UTC format, so strings compare in time order
            files = [:]; replies = [:]; prompts = []; sessionIds = []
        }
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        for root in Self.transcriptRoots() {
            guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in walk where url.pathExtension == "jsonl" {
                guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true,
                      let m = v.contentModificationDate, m >= start else { continue }
                read(url)
            }
        }
        var t = Totals()
        for r in replies.values { t.tokens += r.tokens; t.output += r.output }
        t.prompts = prompts.count
        t.sessions = sessionIds.count
        return t
    }

    /// Where transcripts live: ~/.claude/projects, plus the same folder of every other Claude Code
    /// profile in your home folder (~/.claudework and the like, used through CLAUDE_CONFIG_DIR).
    static func transcriptRoots() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var roots = [home.appendingPathComponent(".claude/projects")]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? [] {
            guard name.hasPrefix(".claude"), name != ".claude",
                  name.dropFirst(7).allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { continue }
            let dir = home.appendingPathComponent(name + "/projects")
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue { roots.append(dir) }
        }
        return roots
    }

    private func read(_ url: URL) {
        guard let fh = FileHandle(forReadingAtPath: url.path) else { return }
        defer { try? fh.close() }
        var f = files[url.path] ?? (0, Data())
        let size = (try? fh.seekToEnd()) ?? 0
        if size < f.offset { f = (0, Data()) }   // rewritten
        guard size > f.offset else { return }
        try? fh.seek(toOffset: f.offset)
        let new = fh.readDataToEndOfFile()
        f.offset += UInt64(new.count)
        var lines = (f.tail + new).split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        f.tail = Data(lines.removeLast())
        files[url.path] = f
        for line in lines where !line.isEmpty { apply(Data(line)) }
    }

    private func apply(_ line: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let ts = o["timestamp"] as? String, ts >= startISO,
              let type = o["type"] as? String, let msg = o["message"] as? [String: Any] else { return }
        let sidechain = (o["isSidechain"] as? Bool) == true
        if type == "assistant" {
            guard let id = msg["id"] as? String, msg["model"] as? String != "<synthetic>",
                  let u = msg["usage"] as? [String: Any] else { return }
            let n = { (k: String) in (u[k] as? Int) ?? 0 }
            let out = n("output_tokens")
            let all = n("input_tokens") + n("cache_read_input_tokens") + n("cache_creation_input_tokens") + out
            let prev = replies[id]
            replies[id] = (max(prev?.tokens ?? 0, all), max(prev?.output ?? 0, out))   // a reply can span several lines
            if !sidechain, let sid = o["sessionId"] as? String { sessionIds.insert(sid) }
        } else if type == "user", !sidechain, (o["isMeta"] as? Bool) != true, (o["isCompactSummary"] as? Bool) != true,
                  let uuid = o["uuid"] as? String, Self.isPrompt(msg["content"]) {
            prompts.insert(uuid)
        }
    }

    /// Something you typed, not a tool result, command output or interruption notice.
    private static func isPrompt(_ content: Any?) -> Bool {
        func typed(_ s: String) -> Bool {
            !(s.hasPrefix("<local-command") || s.hasPrefix("Caveat:") || s.hasPrefix("[Request interrupted")
              || s.hasPrefix("<task-notification") || s.hasPrefix("<system-reminder"))
        }
        if let s = content as? String { return typed(s) }
        guard let parts = content as? [[String: Any]], !parts.contains(where: { $0["type"] as? String == "tool_result" }) else { return false }
        return parts.contains { $0["type"] as? String == "text" && typed($0["text"] as? String ?? "") }
    }
}

// MARK: - The stats page

final class StatsView: NSView {
    let model: StatusModel
    let today: TodayStats
    init(model: StatusModel, today: TodayStats) {
        self.model = model
        self.today = today
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        Renderer.draw(c, bounds: NSRect(x: 0, y: 0, width: 46, height: bounds.height), scene: model.scene(), compact: true)
        let (d, l) = model.detailInfo()
        StatsRenderer.draw(c, bounds: bounds, account: ClaudeAccount.current(), usage: model.accountUsage(),
                           details: d, limits: l, today: today.totals)
    }
}

/// A row of label-over-value "chips" with thin dividers, drawn left to right until the room runs out.
struct ChipRow {
    let c: CGContext
    let bounds: CGRect
    var x: CGFloat
    private var first = true
    static let labelFont = NSFont.systemFont(ofSize: 9, weight: .semibold)
    static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)

    init(_ c: CGContext, bounds: CGRect, x: CGFloat) { self.c = c; self.bounds = bounds; self.x = x }

    mutating func chip(_ label: String, _ value: String, gauge pct: Double? = nil, gaugeWidth: CGFloat = 32,
                       joined: Bool = false, dim: Bool = false) {
        let w = DetailsRenderer.width
        let room = bounds.maxX - 4 - x - (first ? 0 : joined ? 14 : 17)
        // Leave a chip out rather than cut its label off (long values may still truncate).
        guard room > (pct == nil ? max(24, min(w(value, Self.valueFont), 60)) : gaugeWidth + 6 + w(value, Self.valueFont)),
              room >= w(label, Self.labelFont) else { return }
        if joined && !first {
            x += 14
        } else if !first {
            c.setFillColor(CGColor(gray: 1, alpha: 0.15))
            c.fill(CGRect(x: x + 8, y: bounds.minY + 5, width: 1, height: bounds.height - 10))
            x += 17
        }
        first = false
        let vx = x + (pct == nil ? 0 : gaugeWidth + 6)
        DetailsRenderer.text(label, Self.labelFont, NSColor(white: 1, alpha: 0.45), at: NSPoint(x: x, y: bounds.minY + 1), maxWidth: room)
        if let pct { DetailsRenderer.gauge(c, x: x, y: bounds.minY + 18, pct: pct, width: gaugeWidth) }
        DetailsRenderer.text(value, Self.valueFont, NSColor(white: 1, alpha: dim ? 0.55 : 1),
                             at: NSPoint(x: vx, y: bounds.minY + 13), maxWidth: room - (vx - x))
        x += min(room, ceil(max(w(label, Self.labelFont), vx - x + w(value, Self.valueFont))))
    }
}

enum StatsRenderer {
    static func draw(_ c: CGContext, bounds: CGRect, account a: ClaudeAccount?, usage u: AccountUsage?,
                     details d: SessionDetails?, limits l: Limits?, today t: TodayStats.Totals) {
        var row = ChipRow(c, bounds: bounds, x: bounds.minX + 54)
        let w = DetailsRenderer.width

        // Who is logged in: follows you when you log out and in with another account.
        if let a {
            row.chip(a.plan.isEmpty ? "ACCOUNT" : "ACCOUNT · \(a.plan.uppercased())", a.name)
        } else {
            row.chip("ACCOUNT", "logged out", dim: true)
        }

        // Plan usage: account-wide, so shown even for Claude app sessions.
        if let u {
            func limit(_ name: String, _ used: Double, _ reset: Double?, joined: Bool) {
                let label = reset.map { "\(name) ↻\(DetailsRenderer.resetIn($0))" } ?? name, value = "\(Int(used.rounded()))%"
                let bar = max(40, ceil(w(label, ChipRow.labelFont) - w(value, ChipRow.valueFont)) - 6)
                row.chip(label, value, gauge: used / 100, gaugeWidth: bar, joined: joined)
            }
            if let used = u.fiveHour { limit("5 HOURS", used, u.fiveReset, joined: false) }
            if let used = u.week { limit("WEEK", used, u.weekReset, joined: u.fiveHour != nil) }
            let age = Date().timeIntervalSince(u.at)
            if age > Limits.freshFor { row.chip("AS OF", ago(age), joined: true, dim: true) }
        } else {
            row.chip("PLAN USAGE", "open Usage in the Claude app", dim: true)
        }

        // The session the bar is about: how full its context is.
        if let d, d.contextTokens > 0 {
            if let limit = l?.contextLimit {
                row.chip("CONTEXT", "\(compactTokens(d.contextTokens))/\(compactTokens(limit))",
                         gauge: Double(d.contextTokens) / Double(limit))
            } else {
                row.chip("CONTEXT", compactTokens(d.contextTokens))
            }
        }

        // Today, every session.
        row.chip("TOKENS TODAY", compactTokens(t.tokens))
        row.chip("PROMPTS", "\(t.prompts)", joined: true)
        row.chip("SESSIONS", "\(t.sessions)", joined: true)
    }

    private static func ago(_ s: Double) -> String {
        let m = Int(s / 60)
        if m < 60 { return "\(m)m ago" }
        if m < 24 * 60 { return "\(m / 60)h ago" }
        return "\(m / 1440)d ago"
    }
}
