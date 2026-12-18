import Cocoa
import QuartzCore

// MARK: - Private Touch Bar API (the same calls Pock / MTMR use to own the Touch Bar globally)

enum PrivateTouchBar {
    private static let dfr = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)

    static func setControlStripPresence(_ id: NSTouchBarItem.Identifier, _ on: Bool) {
        guard let sym = dlsym(dfr, "DFRElementSetControlStripPresenceForIdentifier") else { return }
        typealias F = @convention(c) (CFString, Bool) -> Void
        unsafeBitCast(sym, to: F.self)(id.rawValue as CFString, on)
    }

    static func showCloseBox(_ on: Bool) {
        guard let sym = dlsym(dfr, "DFRSystemModalShowsCloseBoxWhenFrontMost") else { return }
        typealias F = @convention(c) (Bool) -> Void
        unsafeBitCast(sym, to: F.self)(on)
    }

    static func addSystemTrayItem(_ item: NSTouchBarItem) {
        let sel = NSSelectorFromString("addSystemTrayItem:")
        guard let m = class_getClassMethod(NSTouchBarItem.self, sel) else { return }
        typealias F = @convention(c) (AnyClass, Selector, NSTouchBarItem) -> Void
        unsafeBitCast(method_getImplementation(m), to: F.self)(NSTouchBarItem.self, sel, item)
    }

    static func present(_ bar: NSTouchBar, trayId: NSTouchBarItem.Identifier) {
        let sel = NSSelectorFromString("presentSystemModalTouchBar:systemTrayItemIdentifier:")
        guard let m = class_getClassMethod(NSTouchBar.self, sel) else { return }
        typealias F = @convention(c) (AnyClass, Selector, NSTouchBar, NSString) -> Void
        unsafeBitCast(method_getImplementation(m), to: F.self)(NSTouchBar.self, sel, bar, trayId.rawValue as NSString)
    }

    static func minimize(_ bar: NSTouchBar) {
        let sel = NSSelectorFromString("minimizeSystemModalTouchBar:")
        guard let m = class_getClassMethod(NSTouchBar.self, sel) else { return }
        typealias F = @convention(c) (AnyClass, Selector, NSTouchBar) -> Void
        unsafeBitCast(method_getImplementation(m), to: F.self)(NSTouchBar.self, sel, bar)
    }
}

// MARK: - Status model (reads the files the Claude Code hook writes)

final class StatusModel {
    struct Session { var id: String; var state: String; var since: Double; var workStart: Double; var updated: Double; var tool: String }

    static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/claudebar/sessions")
    static let doneHold: Double = 60         // wave the flag this long, then go back to idle
    static let staleWorking: Double = 20 * 60

    private(set) var mood: Mood = .idle
    private(set) var animStart = CACurrentMediaTime()
    private(set) var sessions: [Session] = []
    private var lastPoll = 0.0
    private var preview: (mood: Mood, until: Double)?
    /// What a menu preview shows on top of the mood (activity, celebration, night...).
    struct PreviewExtras { var activity: Activity? = nil; var celebration: Celebration = .normal
        var night = false; var heavy = false; var workSecs: Double = 30 }
    private var previewExtras = PreviewExtras()
    var onMoodChange: ((Mood) -> Void)?

    func tick() {
        let now = CACurrentMediaTime()
        guard now - lastPoll >= 0.4 else { return }
        lastPoll = now
        sessions = Self.readSessions()
        var m = computeMood()
        if let p = preview {
            if now < p.until { m = p.mood } else { preview = nil }
        }
        setMood(m)
    }

    func startPreview(_ m: Mood, extras: PreviewExtras = PreviewExtras()) {
        previewExtras = extras
        preview = (m, CACurrentMediaTime() + (m == .done ? 20 : (extras.workSecs > 600 ? 26 : 12)))
        mood = m == .idle ? .working : .idle   // force a change so the animation restarts
        lastPoll = 0
        tick()
    }

    private func setMood(_ m: Mood) {
        guard m != mood else { return }
        mood = m
        animStart = CACurrentMediaTime()
        onMoodChange?(m)
    }

    private static func readSessions() -> [Session] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: dir.path) else { return [] }
        let now = Date().timeIntervalSince1970
        var out: [Session] = []
        for f in files where !f.hasPrefix(".") {
            let url = dir.appendingPathComponent(f)
            guard let s = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let parts = s.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 4).map(String.init)
            guard parts.count >= 4, let since = Double(parts[1]), let ws = Double(parts[2]), let up = Double(parts[3]) else { continue }
            if now - up > 12 * 3600 { try? fm.removeItem(at: url); continue }   // abandoned session
            out.append(Session(id: f, state: parts[0], since: since, workStart: ws, updated: up, tool: parts.count > 4 ? parts[4] : ""))
        }
        return out
    }

    var working: [Session] {
        let now = Date().timeIntervalSince1970
        return sessions.filter { $0.state == "working" && now - $0.updated < Self.staleWorking }
    }
    var waiting: [Session] { sessions.filter { $0.state == "waiting" } }
    var done: [Session] {
        let now = Date().timeIntervalSince1970
        return sessions.filter { $0.state == "done" && now - $0.since < Self.doneHold }
    }

    private func computeMood() -> Mood {
        if !waiting.isEmpty { return .waiting }
        if !working.isEmpty { return .working }
        if !done.isEmpty { return .done }
        return .idle
    }

    // MARK: Details (shown when you tap the mascot)

    private let reader = TranscriptReader()
    private var detailCache: (at: Double, sid: String?, details: SessionDetails?, limits: Limits?)?

    /// The session the bar is currently about: the one driving the mood, else the most recent.
    var focusSession: Session? {
        let group: [Session]
        switch mood {
        case .waiting: group = waiting
        case .working: group = working
        case .done: group = done
        case .idle: group = sessions
        }
        return (group.isEmpty ? sessions : group).max { $0.updated < $1.updated }
    }

    func detailInfo() -> (SessionDetails?, Limits?) {
        let now = CACurrentMediaTime()
        let sid = focusSession?.id
        if let c = detailCache, now - c.at < 1, c.sid == sid { return (c.details, c.limits) }
        var d: SessionDetails?
        if let sid {
            let meta = Self.dir.deletingLastPathComponent().appendingPathComponent("meta/\(sid)")
            if let lines = (try? String(contentsOf: meta, encoding: .utf8))?.components(separatedBy: "\n"), lines.count > 1 {
                var info = reader.details(transcript: lines[0]) ?? SessionDetails()
                // Lines 5-6 come from the hook; a session last seen by an older hook only has its folder.
                info.project = lines.count > 5 ? lines[4] : (lines[1] as NSString).lastPathComponent
                info.branch = lines.count > 5 ? lines[5] : ""
                d = info
            }
        }
        var l: Limits?
        if let sid, let d { l = Limits.read(sessionId: sid, details: d) }
        detailCache = (now, sid, d, l)
        return (d, l)
    }

    // MARK: Jump to the session (tap)

    /// Brings the app running the focus session to the front (Terminal, iTerm, VS Code, Claude...).
    func activateFocusApp() {
        if let sid = focusSession?.id { activate(sessionId: sid); return }
        focusApp()?.activate(options: [.activateIgnoringOtherApps, .activateAllWindows])
    }

    /// Jumps to one session: its own chat in the Claude app, else the app hosting it (Terminal, VS Code...).
    func activate(sessionId sid: String) {
        if let chat = DesktopApp.chat(forCli: sid) { DesktopApp.open(chat); return }
        (Self.hostApp(meta(sid)) ?? focusApp())?.activate(options: [.activateIgnoringOtherApps, .activateAllWindows])
    }

    /// Context used by one session, in percent of its window.
    func contextPct(sessionId sid: String) -> Double? {
        let lines = meta(sid)
        guard let path = lines.first, !path.isEmpty, let d = reader.details(transcript: path), d.contextTokens > 0 else { return nil }
        let limit = Limits.read(sessionId: sid, details: d)?.contextLimit
            ?? DesktopApp.defaultContextLimit(model: d.model, tokens: d.contextTokens)
        return 100 * Double(d.contextTokens) / Double(limit)
    }

    /// The hook's notes on a session: transcript, cwd, app, ancestor pids, project, branch, project commands.
    func meta(_ sid: String) -> [String] {
        let url = Self.dir.deletingLastPathComponent().appendingPathComponent("meta/\(sid)")
        return (try? String(contentsOf: url, encoding: .utf8))?.components(separatedBy: "\n") ?? []
    }

    /// The GUI app hosting a session: walk up from its first ancestor still alive, else its bundle id.
    private static func hostApp(_ lines: [String]) -> NSRunningApplication? {
        let pids = (lines.count > 3 ? lines[3] : "").split(separator: " ").compactMap { pid_t($0) }
        if let live = pids.first(where: { kill($0, 0) == 0 }), let app = guiApp(above: live) { return app }
        if lines.count > 2, !lines[2].isEmpty {
            return NSRunningApplication.runningApplications(withBundleIdentifier: lines[2]).first
        }
        return nil
    }

    func focusApp() -> NSRunningApplication? {
        if let sid = focusSession?.id, let app = Self.hostApp(meta(sid)) { return app }
        // No session info: fall back to the Claude desktop app if it's open.
        return NSRunningApplication.runningApplications(withBundleIdentifier: CommandCatalog.desktopBundleId).first
    }

    /// Where a slash command should go: the app you're in, if it runs a Claude session (its most
    /// recent one), else the app of the session the bar is about.
    func commandTarget() -> (app: NSRunningApplication?, meta: [String]) {
        if let front = NSWorkspace.shared.frontmostApplication {
            for s in sessions.sorted(by: { $0.updated > $1.updated }) {
                let lines = meta(s.id)
                if Self.hostApp(lines)?.processIdentifier == front.processIdentifier { return (front, lines) }
            }
        }
        return (focusApp(), focusSession.map { meta($0.id) } ?? [])
    }

    private var usageCache: (at: Double, usage: AccountUsage?)?
    /// Plan usage from the newest status line snapshot of any session (account-wide).
    func accountUsage() -> AccountUsage? {
        let now = CACurrentMediaTime()
        if let c = usageCache, now - c.at < 2 { return c.usage }
        let u = AccountUsage.latest()
        usageCache = (now, u)
        return u
    }

    private static func guiApp(above pid: pid_t) -> NSRunningApplication? {
        var p = pid
        for _ in 0..<20 where p > 1 {
            if let app = NSRunningApplication(processIdentifier: p), app.activationPolicy == .regular { return app }
            p = parentPid(p)
        }
        return nil
    }

    private static func parentPid(_ pid: pid_t) -> pid_t {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
        return info.kp_eproc.e_ppid
    }

    // MARK: Text for the bar

    func scene() -> Scene {
        let t = CACurrentMediaTime() - animStart
        let now = Date().timeIntervalSince1970
        let isPreview = preview != nil
        let x = previewExtras
        var heavy = isPreview ? x.heavy : false
        if !isPreview, let pct = focusContextPct() { heavy = pct >= 80 }
        switch mood {
        case .idle:
            let night = isPreview ? x.night : Self.isNight()
            var sc = Scene(mood: .idle, t: t, title: night ? "Sleeping" : "Ready",
                           subtitle: night ? "Waiting for your prompt · zzz" : "Waiting for your prompt")
            sc.night = night; sc.heavy = heavy
            return sc
        case .waiting:
            let n = waiting.count
            let questions = waiting.filter { $0.tool == "question" }.count
            let sub = n > 1 ? (questions == n ? "\(n) sessions have a question for you"
                                 : questions == 0 ? "\(n) sessions are asking for permission" : "\(n) sessions are waiting for you")
                : questions == 1 ? "Claude has a question for you" : "Claude is asking for permission"
            var sc = Scene(mood: .waiting, t: t, title: "Needs you", subtitle: sub)
            sc.heavy = heavy
            return sc
        case .working:
            let dots = String(repeating: ".", count: Int(t * 2.5) % 4)
            let w = working.sorted { $0.updated > $1.updated }
            var sub: String
            var activity = Activity.build, workSecs = 0.0
            if let s = w.first, !isPreview {
                activity = Activity.from(tool: s.tool)
                workSecs = now - s.workStart
                sub = "\(Self.label(for: s.tool)) · \(Self.duration(workSecs))"
                if w.count > 1 { sub += " · \(w.count) sessions" }
            } else {
                activity = x.activity ?? .build
                workSecs = x.workSecs + t
                sub = "\(Self.label(for: Self.sampleTool(activity))) · \(Self.duration(t))"
            }
            if heavy { sub = "Context nearly full · " + sub }
            // A new spinner verb every few seconds, starting somewhere different each prompt.
            let seed = Int(working.first?.workStart ?? 0) % SpinnerVerbs.all.count
            let verb = SpinnerVerbs.all[(seed + Int(t / 3.2) * 11) % SpinnerVerbs.all.count]  // 11 is coprime with the count, so every verb comes up
            var sc = Scene(mood: .working, t: t, title: verb + dots, subtitle: sub)
            sc.activity = activity; sc.workSecs = workSecs; sc.heavy = heavy
            return sc
        case .done:
            var sub = "All finished"
            var cel = isPreview ? x.celebration : .normal
            if let s = done.max(by: { $0.since < $1.since }), !isPreview, s.workStart > 0, s.since > s.workStart {
                sub = "Finished in \(Self.duration(s.since - s.workStart))"
                cel = celebration(sessionId: s.id, since: s.workStart)
            }
            switch cel {
            case .push: sub = "Pushed · " + sub
            case .commit: sub = "Committed · " + sub
            case .tests: sub = "Tests passed · " + sub
            case .normal: break
            }
            var sc = Scene(mood: .done, t: t, title: "Done!", subtitle: sub)
            sc.celebration = cel
            return sc
        }
    }

    static func sampleTool(_ a: Activity) -> String {
        switch a {
        case .build: return "mcp__x"; case .read: return "Read"; case .write: return "Edit"
        case .command: return "Bash"; case .web: return "WebFetch"; case .search: return "Grep"
        case .agent: return "Agent"; case .think: return ""
        }
    }

    /// 11 pm to 6 am (switch off with `defaults write com.touchbarclaude.app nightMode -bool NO`).
    static func isNight() -> Bool {
        guard UserDefaults.standard.object(forKey: "nightMode") as? Bool ?? true else { return false }
        let h = Calendar.current.component(.hour, from: Date())
        return h >= 23 || h < 6
    }

    /// Context of the session the bar is about, in percent.
    func focusContextPct() -> Double? {
        let (d, l) = detailInfo()
        guard let d, d.contextTokens > 0, let lim = l?.contextLimit, lim > 0 else { return nil }
        return 100 * Double(d.contextTokens) / Double(lim)
    }

    /// The session asking for permission (the newest one, if several).
    var waitingSessionId: String? { waiting.filter { $0.tool != "question" }.max { $0.updated < $1.updated }?.id }

    /// Yes / No only make sense for a permission prompt, not while Claude is asking you a question.
    var showsAnswerButtons: Bool { mood == .waiting && waitingSessionId != nil }

    /// A few characters for small spaces (the island's right side): time at work, "!" or "✓".
    func shortStatus() -> (String, NSColor) {
        switch mood {
        case .idle: return ("", .clear)
        case .waiting: return ("!", NSColor(srgbRed: 1, green: 0.62, blue: 0.2, alpha: 1))
        case .done: return ("✓", NSColor(srgbRed: 0.45, green: 0.85, blue: 0.5, alpha: 1))
        case .working:
            let secs: Double
            if preview == nil, let s = working.max(by: { $0.updated < $1.updated }) {
                secs = Date().timeIntervalSince1970 - s.workStart
            } else {
                secs = CACurrentMediaTime() - animStart
            }
            let s = Int(max(0, secs))
            return (s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m" : "\(s / 3600)h", NSColor(white: 1, alpha: 0.8))
        }
    }

    /// The app that hosts a session (the Claude app for its chats).
    func hostApp(sessionId sid: String) -> NSRunningApplication? {
        if DesktopApp.chat(forCli: sid) != nil {
            return NSRunningApplication.runningApplications(withBundleIdentifier: CommandCatalog.desktopBundleId).first
        }
        return Self.hostApp(meta(sid)) ?? focusApp()
    }

    private var celebrationCache: [String: (at: Double, kind: Celebration)] = [:]
    /// What a finished turn achieved, from the events the hook logged (git push, commit, passing tests).
    func celebration(sessionId sid: String, since: Double) -> Celebration {
        let now = CACurrentMediaTime()
        if let c = celebrationCache[sid], now - c.at < 2 { return c.kind }
        let url = Self.dir.deletingLastPathComponent().appendingPathComponent("events/\(sid)")
        var best = Celebration.normal
        let rank: [Celebration: Int] = [.normal: 0, .tests: 1, .commit: 2, .push: 3]
        for line in ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n") {
            let parts = line.split(separator: " ")
            guard parts.count >= 2, let ts = Double(parts[1]), ts >= since - 1 else { continue }
            let k: Celebration = parts[0] == "push" ? .push : parts[0] == "commit" ? .commit : parts[0] == "tests" ? .tests : .normal
            if rank[k]! > rank[best]! { best = k }
        }
        celebrationCache[sid] = (now, best)
        return best
    }

    static func label(for tool: String) -> String {
        switch tool {
        case "": return "Thinking"
        case "Bash", "BashOutput", "KillShell": return "Running a command"
        case "Edit", "MultiEdit", "Write", "NotebookEdit": return "Editing files"
        case "Read": return "Reading files"
        case "Grep", "Glob", "LS": return "Searching the code"
        case "WebFetch", "WebSearch": return "Browsing the web"
        case "Task", "Agent": return "Running a subagent"
        case "TodoWrite": return "Planning"
        default: return tool.hasPrefix("mcp__") ? "Using a tool" : tool
        }
    }

    static func duration(_ s: Double) -> String {
        let s = Int(max(0, s))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }
}

// MARK: - Spinner verbs (the playful words Claude Code shows while it works)

enum SpinnerVerbs {
    // Only words of similar width (about 65-86 pt at the title font), so the subtitle column
    // stays tight: no gap left by one very long word, no tiny ones that look lost.
    static let all = [
        "Forging", "Herding", "Stewing", "Brewing", "Ideating", "Crafting", "Honking",
        "Hustling", "Whirring", "Thinking", "Clauding", "Doodling", "Noodling", "Hatching",
        "Finagling", "Churning", "Shucking", "Puttering", "Tinkering", "Moseying", "Conjuring",
        "Mustering", "Wrangling", "Pondering", "Crunching", "Cogitating", "Marinating", "Simmering",
    ]
}

// MARK: - Views

final class MascotView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }   // clickable in the island
    let model: StatusModel
    let compact: Bool
    var onTap: (() -> Void)?
    /// Tap with its position; return true when handled (then onTap is skipped).
    var onTapAt: ((CGPoint) -> Bool)?
    var onLongPress: (() -> Void)?
    private var swallowTap = false
    /// Full bar only: show model / context / usage instead of the status text.
    var detailsUntil: Double = 0
    var showingDetails: Bool { !compact && CACurrentMediaTime() < detailsUntil }
    func toggleDetails() { detailsUntil = showingDetails ? 0 : CACurrentMediaTime() + 15 }

    init(model: StatusModel, compact: Bool) {
        self.model = model
        self.compact = compact
        super.init(frame: NSRect(x: 0, y: 0, width: compact ? 46 : MascotView.fullWidth, height: 30))
        wantsLayer = true
        let tap = NSClickGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.allowedTouchTypes = .direct
        addGestureRecognizer(tap)
        let hold = NSPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.allowedTouchTypes = .direct
        hold.minimumPressDuration = 0.45
        addGestureRecognizer(hold)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Room for the page + the page switcher (124 + 8). The 15"/16" Touch Bar has 660 pt for apps; the 13" one
    /// (2008 px, not 2170) about 81 pt less, and the switcher buttons would be dropped if the page didn't shrink.
    /// Override with `defaults write com.touchbarclaude.app pageWidth -float <pt>`.
    static let fullWidth: CGFloat = {
        if let w = UserDefaults.standard.object(forKey: "pageWidth") as? Double, w >= 300 { return CGFloat(w) }
        return smallTouchBar ? 443 : 528
    }()

    /// 13-inch MacBook Pros with a Touch Bar (2016-2022).
    static var smallTouchBar: Bool {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        let model = String(cString: buf)
        return ["MacBookPro13,2", "MacBookPro13,1", "MacBookPro14,2", "MacBookPro15,2", "MacBookPro15,4",
                "MacBookPro16,2", "MacBookPro16,3", "MacBookPro17,1", "Mac14,7"].contains(model)
    }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: compact ? 46 : Self.fullWidth, height: 30) }

    @objc private func tapped(_ g: NSClickGestureRecognizer) {
        if swallowTap { swallowTap = false; return }   // the finger-up that ended a long press
        if onTapAt?(g.location(in: self)) == true { return }
        onTap?()
    }

    @objc private func held(_ g: NSPressGestureRecognizer) {
        guard g.state == .began else { return }
        swallowTap = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.swallowTap = false }
        onLongPress?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        if model.mood == .waiting {
            // Pulse the background orange so it's seen from the corner of the eye.
            let t = model.scene().t
            let k = 0.5 + 0.5 * sin(t * 2 * .pi / 1.2)
            let a = t < 10 ? 0.12 + 0.2 * k : 0.06 + 0.08 * k
            c.setFillColor(CGColor(srgbRed: 1, green: 0.55, blue: 0.15, alpha: CGFloat(a)))
            c.fill(bounds)
        }
        if showingDetails {
            Renderer.draw(c, bounds: NSRect(x: 0, y: 0, width: 46, height: bounds.height), scene: model.scene(), compact: true)
            let (d, l) = model.detailInfo()
            DetailsRenderer.draw(c, bounds: bounds, details: d, limits: l)
        } else if compact {
            Renderer.draw(c, bounds: bounds, scene: model.scene(), compact: true)
        } else {
            // While Claude asks for permission, Yes / No take the right side; otherwise the status has it all.
            var left = bounds
            if model.showsAnswerButtons { left.size.width -= QuickGauges.width + 8 }
            Renderer.draw(c, bounds: left, scene: model.scene(), compact: false)
            if model.showsAnswerButtons { QuickGauges.drawAnswerButtons(c, bounds: bounds) }
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSTouchBarDelegate, NSMenuDelegate {
    let model = StatusModel()
    let trayId = NSTouchBarItem.Identifier("com.touchbarclaude.tray")
    let mainId = NSTouchBarItem.Identifier("com.touchbarclaude.main")
    let navId = NSTouchBarItem.Identifier("com.touchbarclaude.nav")
    var bar: NSTouchBar!
    var trayView: MascotView!
    var fullView: MascotView!
    var statusItem: NSStatusItem!

    // Pages: the mascot (status), the open sessions, "/" (slash commands) and stats, switched from the right of the bar.
    enum Page: Int { case status, sessions, commands, stats }
    private(set) var page: Page = .status
    let pageHost = NSView()
    let commandsPage = CommandsPage(frame: .zero)
    let sessionsPage = SessionsPage(frame: .zero)
    let today = TodayStats()
    var statsView: StatsView!
    var nav: NSSegmentedControl!
    static let navWidth: CGFloat = 124

    /// Press Return after typing a command (off: it's typed and you press Return yourself).
    var runCommands: Bool {
        get { UserDefaults.standard.object(forKey: "runCommands") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "runCommands") }
    }
    var timer: Timer?
    let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    /// Bring the bar back on every status change, Ready included. Closing it with ✕ (or Hide)
    /// still works: it stays closed until Claude's status next changes.
    var keepShowing: Bool {
        get { UserDefaults.standard.object(forKey: "keepShowing") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "keepShowing") }
    }
    let keepItem = NSMenuItem(title: "Keep on Touch Bar", action: nil, keyEquivalent: "")
    /// While any screenshot UI is on screen (⌘⇧3 thumbnail, ⌘⇧4 crosshair, ⌘⇧5 toolbar, ⌘⇧6),
    /// the bar steps aside so the Touch Bar shows the screenshot controls (Cancel, Options...).
    private var steppedAside = false
    private var lastScreenshotCheck = 0.0
    private static let screenshotApps: Set<String> = ["com.apple.screencaptureui", "com.apple.screencapture", "com.apple.Screenshot"]

    /// Checks window owners only (no window titles or contents, so no Screen Recording permission).
    private static func screenshotOnScreen() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        return list.contains { w in
            let name = (w[kCGWindowOwnerName as String] as? String ?? "").lowercased()
            if name.contains("screencapture") || name == "screenshot" { return true }
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t else { return false }
            return screenshotApps.contains(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "")
        }
    }

    private func checkScreenshot() {
        let now = CACurrentMediaTime()
        guard now - lastScreenshotCheck > 0.4 else { return }
        lastScreenshotCheck = now
        let on = Self.screenshotOnScreen()
        if on, !steppedAside {
            steppedAside = true
            PrivateTouchBar.minimize(bar)
        } else if !on, steppedAside {
            steppedAside = false
            if keepShowing { showBar() }
        }
    }

    var autoShow: Bool {
        get { UserDefaults.standard.object(forKey: "autoShow") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoShow") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        let titleFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
        Renderer.workingTitleWidth = SpinnerVerbs.all
            .map { NSAttributedString(string: $0 + "...", attributes: [.font: titleFont]).size().width }
            .max() ?? 82
        fullView = MascotView(model: model, compact: false)
        fullView.widthAnchor.constraint(equalToConstant: MascotView.fullWidth).isActive = true
        trayView = MascotView(model: model, compact: true)
        trayView.widthAnchor.constraint(equalToConstant: 46).isActive = true
        // Tap: jump to the app running Claude. Long-press: model / context / usage details.
        trayView.onTap = { [weak self] in self?.showBar() }
        trayView.onLongPress = { [weak self] in
            self?.showBar()
            self?.setPage(.status)
            self?.fullView.detailsUntil = CACurrentMediaTime() + 15
        }
        fullView.onTap = { [weak self] in self?.model.activateFocusApp() }
        fullView.onTapAt = { [weak self] pt in self?.tappedStatus(at: pt) ?? false }
        fullView.onLongPress = { [weak self] in self?.fullView.toggleDetails() }
        setupPages()

        if useScreenTop {
            // No Touch Bar (or you'd rather see it on screen): the same pages live in the island instead.
            island = Island(model: model, pageHost: pageHost, nav: nav, pageWidth: MascotView.fullWidth, navWidth: Self.navWidth)
        } else {
            bar = NSTouchBar()
            bar.delegate = self
            bar.defaultItemIdentifiers = [mainId, navId]

            let tray = NSCustomTouchBarItem(identifier: trayId)
            tray.view = trayView
            PrivateTouchBar.addSystemTrayItem(tray)
            PrivateTouchBar.setControlStripPresence(trayId, true)
            PrivateTouchBar.showCloseBox(false)   // no ✕: hide the bar from the menu bar icon instead
        }

        setupMenuBar()

        model.onMoodChange = { [weak self] m in
            guard let self, !self.steppedAside else { return }
            if self.keepShowing || (self.autoShow && m != .idle) { self.showBar() }
            if m == .waiting { self.setPage(.status) }   // Claude needs you: show that, whatever page is up
            self.island?.moodChanged(m)
            if m == .waiting, self.soundWaiting { NSSound(named: "Glass")?.play() }
            if m == .done, self.soundDone { NSSound(named: "Hero")?.play() }
        }
        model.tick()
        if onlyWithClaude && !ClaudePresence.isRunning() {
            sleep()   // started at login with no Claude around: stay out of sight until one starts
        } else {
            startAnimating()
            showBar()
        }
        watchForClaude()
        updater.onChange = { [weak self] in self?.refreshUpdateUI() }
        updater.start()
    }

    // MARK: Only while Claude is running

    /// Show the bar, the Control Strip mascot and the menu bar icon only while the Claude app or
    /// Claude Code in a terminal is running. Otherwise everything is hidden and the animation stops.
    var onlyWithClaude: Bool {
        get { UserDefaults.standard.object(forKey: "onlyWithClaude") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "onlyWithClaude") }
    }
    private(set) var asleep = false
    private var goneSince: Double?
    private var presenceTimer: Timer?

    private func watchForClaude() {
        // The Claude app opening or quitting is announced; Claude Code in a terminal is checked every 2 s.
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if app?.bundleIdentifier == CommandCatalog.desktopBundleId { self?.checkForClaude() }
            }
        }
        presenceTimer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.checkForClaude() }
        RunLoop.main.add(presenceTimer!, forMode: .common)
    }

    private func checkForClaude() {
        if !onlyWithClaude || ClaudePresence.isRunning() {
            goneSince = nil
            if asleep { wake() }
        } else if !asleep {
            // Wait a moment first, so quitting and restarting Claude doesn't make the bar flicker.
            let now = CACurrentMediaTime()
            if let since = goneSince, now - since >= 3 { sleep() } else if goneSince == nil { goneSince = now }
        }
    }

    private func sleep() {
        asleep = true
        goneSince = nil
        if let island {
            island.hide()
        } else {
            PrivateTouchBar.minimize(bar)
            PrivateTouchBar.setControlStripPresence(trayId, false)
        }
        statusItem.isVisible = false
        timer?.invalidate()
        timer = nil
        setPage(.status)
    }

    private func wake() {
        asleep = false
        if island == nil { PrivateTouchBar.setControlStripPresence(trayId, true) }
        statusItem.isVisible = true
        model.tick()
        startAnimating()
        showBar()
    }

    private func startAnimating() {
        guard timer == nil else { return }
        timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.frame() }
        RunLoop.main.add(timer!, forMode: .common)
    }

    @objc private func toggleOnlyWithClaude(_ sender: NSMenuItem) {
        onlyWithClaude.toggle()
        sender.state = onlyWithClaude ? .on : .off
        checkForClaude()
    }

    private func frame() {
        model.tick()
        if let island { island.tick() } else { checkScreenshot() }
        switch page {
        case .status: fullView.needsDisplay = true
        case .stats:
            today.refresh(ifOlderThan: 15)
            statsView.needsDisplay = true
        case .sessions: sessionsPage.setRows(model.sessionRows())
        case .commands: break
        }
        updateSessionsBadge()
        trayView.needsDisplay = true
    }

    /// The Sessions button carries how many sessions are open, in amber while one needs you.
    private var badgeKey = ""
    private func updateSessionsBadge() {
        let count = model.sessions.count, needsYou = !model.waiting.isEmpty
        let key = "\(count) \(needsYou)"
        guard key != badgeKey else { return }
        badgeKey = key
        if let icon = Self.sessionsIcon(count: count, needsYou: needsYou) { nav.setImage(icon, forSegment: 1) }
    }

    private static func sessionsIcon(count: Int, needsYou: Bool) -> NSImage? {
        guard let list = NSImage(systemSymbolName: "list.bullet", accessibilityDescription: "Sessions") else { return nil }
        guard count > 0 else { return list }
        let label = NSAttributedString(string: count > 9 ? "9+" : "\(count)",
                                       attributes: [.font: NSFont.systemFont(ofSize: 9, weight: .bold), .foregroundColor: NSColor.black])
        let ls = label.size()
        let badge = NSSize(width: max(12, ceil(ls.width) + 5), height: 12)
        let size = NSSize(width: list.size.width + badge.width / 2 + 2, height: max(list.size.height, 18))
        return NSImage(size: size, flipped: false) { r in
            // The symbol is a template: draw it, then paint it white, as the bar would.
            let sym = NSRect(x: 0, y: (r.height - list.size.height) / 2, width: list.size.width, height: list.size.height)
            list.draw(in: sym)
            NSColor.white.set()
            sym.fill(using: .sourceAtop)
            let b = NSRect(x: r.maxX - badge.width, y: r.maxY - badge.height, width: badge.width, height: badge.height)
            (needsYou ? NSColor(srgbRed: 1, green: 0.62, blue: 0.2, alpha: 1) : NSColor(white: 0.92, alpha: 1)).setFill()
            NSBezierPath(roundedRect: b, xRadius: 6, yRadius: 6).fill()
            label.draw(at: NSPoint(x: b.midX - ls.width / 2, y: b.midY - ls.height / 2))
            return true
        }
    }

    // MARK: Pages

    private func setupPages() {
        statsView = StatsView(model: model, today: today)
        commandsPage.onPick = { [weak self] cmd in self?.send(cmd) }
        sessionsPage.onPick = { [weak self] row in self?.model.jump(toSession: row.id) }
        sessionsPage.onOpen = { folder in NewSession.open(in: folder) }
        pageHost.translatesAutoresizingMaskIntoConstraints = false
        pageHost.widthAnchor.constraint(equalToConstant: MascotView.fullWidth).isActive = true
        pageHost.heightAnchor.constraint(equalToConstant: 30).isActive = true
        for v in [fullView!, sessionsPage, commandsPage, statsView!] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            pageHost.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: pageHost.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: pageHost.trailingAnchor),
                v.topAnchor.constraint(equalTo: pageHost.topAnchor),
                v.bottomAnchor.constraint(equalTo: pageHost.bottomAnchor),
            ])
        }

        // Four pages: the mascot (status), the open sessions, "/" (slash commands) and stats.
        nav = FirstClickSegmentedControl(labels: ["", "", "/", ""], trackingMode: .selectOne, target: self, action: #selector(navChanged(_:)))
        nav.setImage(Self.menuIcon(), forSegment: 0)
        if let list = NSImage(systemSymbolName: "list.bullet", accessibilityDescription: "Sessions") {
            nav.setImage(list, forSegment: 1)
        } else {
            nav.setLabel("≡", forSegment: 1)
        }
        if let chart = NSImage(systemSymbolName: "chart.bar.fill", accessibilityDescription: "Stats") {
            nav.setImage(chart, forSegment: 3)
        } else {
            nav.setLabel("Stats", forSegment: 3)
        }
        nav.setLabel("/", forSegment: 2)
        nav.font = .systemFont(ofSize: 17, weight: .semibold)
        for i in 0..<4 { nav.setWidth((Self.navWidth - 8) / 4, forSegment: i) }
        nav.widthAnchor.constraint(equalToConstant: Self.navWidth).isActive = true
        // Open on another page: `defaults write com.touchbarclaude.app startPage -int 1` (1 = sessions).
        setPage(Page(rawValue: UserDefaults.standard.integer(forKey: "startPage")) ?? .status)
    }

    func setPage(_ p: Page) {
        page = p
        if p != .sessions { sessionsPage.stopPicking() }
        fullView.isHidden = p != .status
        commandsPage.isHidden = p != .commands
        sessionsPage.isHidden = p != .sessions
        statsView.isHidden = p != .stats
        nav.selectedSegment = p.rawValue
        switch p {
        case .commands: loadCommands()
        case .sessions: sessionsPage.setRows(model.sessionRows())
        case .stats: today.refresh(ifOlderThan: 5)
        case .status: break
        }
    }

    @objc private func navChanged(_ sender: NSSegmentedControl) {
        setPage(Page(rawValue: sender.selectedSegment) ?? .status)
    }

    /// The commands for the session you'd be typing into (its app decides which built-ins apply).
    private func loadCommands() {
        let target = model.commandTarget()
        let desktop = target.app?.bundleIdentifier == CommandCatalog.desktopBundleId
            || (target.meta.count > 2 && target.meta[2] == CommandCatalog.desktopBundleId)
            // No terminal in the VS Code / Cursor extension panel or the Claude app: leave out terminal-only commands.
            || (target.meta.count > 7 && ["claude-vscode", "claude-desktop"].contains(target.meta[7]))
        let project = target.meta.count > 6 ? target.meta[6].split(separator: " ").map(String.init) : []
        commandsPage.setCommands(CommandCatalog.load(desktop: desktop, projectCommands: project))
    }

    /// Types "/name" into the app running Claude (bringing it forward first), and Return if that's on.
    private func send(_ cmd: SlashCommand) {
        guard KeyTyper.allowed else {
            KeyTyper.requestAccess()
            commandsPage.toast("Allow Claude Buddy in Settings → Privacy & Security → Accessibility, then tap again", seconds: 5)
            return
        }
        guard let app = model.commandTarget().app else {
            commandsPage.toast("No Claude session found. Start Claude first")
            return
        }
        let text = "/" + cmd.name, run = runCommands
        let name = app.localizedName ?? "Claude"
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            app.activate(options: [.activateIgnoringOtherApps, .activateAllWindows])
        }
        // Only type once that app is really in front, so keystrokes never land somewhere else.
        func attempt(_ n: Int) {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
                DispatchQueue.main.asyncAfter(deadline: .now() + (n == 0 ? 0 : 0.15)) { [weak self] in
                    KeyTyper.type(text, pressReturn: run) {
                        self?.commandsPage.toast(run ? "Ran \(text) in \(name)" : "Typed \(text) in \(name). Press Return to run it")
                    }
                }
            } else if n < 20 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { attempt(n + 1) }
            } else {
                commandsPage.toast("Couldn't bring \(name) to the front. Click it, then tap again")
            }
        }
        attempt(0)
    }

    @objc func showBar() {
        guard !asleep else { return }
        if let island { island.show() } else { PrivateTouchBar.present(bar, trayId: trayId) }
    }
    @objc func hideBar() {
        if let island { island.hide() } else { PrivateTouchBar.minimize(bar) }
    }

    // MARK: Touch Bar or top of screen

    var island: Island?
    /// Show Claude Buddy at the top of the screen (the island) instead of on the Touch Bar.
    /// Always on for Macs without a Touch Bar.
    var useScreenTop: Bool {
        get { !Hardware.hasTouchBar || (UserDefaults.standard.object(forKey: "useScreenTop") as? Bool ?? false) }
        set { UserDefaults.standard.set(newValue, forKey: "useScreenTop") }
    }

    @objc private func toggleScreenTop(_ sender: NSMenuItem) {
        useScreenTop.toggle()
        relaunch()
    }

    /// Switching between the Touch Bar and the island takes a fresh start.
    private func relaunch() {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    @objc private func toggleKeep(_ sender: NSMenuItem) {
        keepShowing.toggle()
        sender.state = keepShowing ? .on : .off
        if keepShowing { showBar() }
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        let item = NSCustomTouchBarItem(identifier: id)
        switch id {
        case mainId: item.view = pageHost
        case navId: item.view = nav
        default: return nil
        }
        return item
    }

    // MARK: Menu bar

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.isVisible = true   // macOS remembers it hidden from the last time Claude wasn't running
        statusItem.button?.image = Self.menuIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        // Shown only while an update is waiting.
        updateItem.action = #selector(updateNow)
        updateItem.target = self
        updateItem.isHidden = true
        menu.addItem(updateItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: useScreenTop ? "Show Claude Buddy" : "Show on Touch Bar", action: #selector(showBar), keyEquivalent: "").target = self
        menu.addItem(withTitle: useScreenTop ? "Hide Claude Buddy" : "Hide from Touch Bar", action: #selector(hideBar), keyEquivalent: "").target = self
        if Hardware.hasTouchBar {
            let top = menu.addItem(withTitle: "Show at top of screen instead", action: #selector(toggleScreenTop(_:)), keyEquivalent: "")
            top.target = self
            top.state = useScreenTop ? .on : .off
        }
        if useScreenTop { keepItem.title = "Keep showing" }
        keepItem.action = #selector(toggleKeep(_:))
        keepItem.target = self
        keepItem.state = keepShowing ? .on : .off
        menu.addItem(keepItem)
        let auto = menu.addItem(withTitle: "Pop up when status changes", action: #selector(toggleAuto(_:)), keyEquivalent: "")
        auto.target = self
        auto.state = autoShow ? .on : .off
        let run = menu.addItem(withTitle: "Run slash commands right away", action: #selector(toggleRun(_:)), keyEquivalent: "")
        run.target = self
        run.state = runCommands ? .on : .off
        let only = menu.addItem(withTitle: "Only while Claude is running", action: #selector(toggleOnlyWithClaude(_:)), keyEquivalent: "")
        only.target = self
        only.state = onlyWithClaude ? .on : .off
        let sw = menu.addItem(withTitle: "Sound when Claude needs you", action: #selector(toggleSoundWaiting(_:)), keyEquivalent: "")
        sw.target = self; sw.state = soundWaiting ? .on : .off
        let sd = menu.addItem(withTitle: "Sound when Claude finishes", action: #selector(toggleSoundDone(_:)), keyEquivalent: "")
        sd.target = self; sd.state = soundDone ? .on : .off
        menu.addItem(.separator())
        let previewMenu = NSMenu()
        for (i, (title, _)) in Self.previews.enumerated() {
            if title.isEmpty { previewMenu.addItem(.separator()); continue }
            let it = previewMenu.addItem(withTitle: title, action: #selector(preview(_:)), keyEquivalent: "")
            it.target = self
            it.tag = i
        }
        let p = menu.addItem(withTitle: "Preview animation", action: nil, keyEquivalent: "")
        menu.setSubmenu(previewMenu, for: p)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        autoUpdateItem.action = #selector(toggleAutoUpdate(_:))
        autoUpdateItem.target = self
        autoUpdateItem.state = updater.automatic ? .on : .off
        menu.addItem(autoUpdateItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Claude Buddy", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        let s = model.scene()
        statusLine.title = "\(s.title.trimmingCharacters(in: CharacterSet(charactersIn: "."))) — \(s.subtitle)"
        refreshUpdateUI()
    }

    // MARK: Updates

    let updater = Updater()
    let updateItem = NSMenuItem(title: "Update Claude Buddy…", action: nil, keyEquivalent: "")
    let autoUpdateItem = NSMenuItem(title: "Check for updates automatically", action: nil, keyEquivalent: "")

    private func refreshUpdateUI() {
        if updater.busy {
            updateItem.title = "Updating Claude Buddy… (it restarts when ready)"
            updateItem.isEnabled = false
        } else if case .available(let n) = updater.state {
            updateItem.title = "Update Claude Buddy… (\(n) new change\(n == 1 ? "" : "s"))"
            updateItem.isEnabled = true
        }
        updateItem.isHidden = !(updater.available || updater.busy)
        // A dot on the menu bar icon while an update is waiting.
        statusItem.button?.image = updater.available ? Self.menuIconWithDot() : Self.menuIcon()
    }

    /// Asks first, then pulls the new version, rebuilds and restarts (install.sh does the restart).
    @objc private func updateNow() {
        let a = NSAlert()
        a.messageText = "Update Claude Buddy?"
        a.informativeText = "It gets the latest version from GitHub (git pull), rebuilds it and restarts. That takes about a minute."
        a.addButton(withTitle: "Update")
        a.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        updater.update { [weak self] why in
            self?.refreshUpdateUI()
            let e = NSAlert()
            e.messageText = "Claude Buddy couldn't update"
            e.informativeText = why + "\n\nThe full log is in ~/.claude/claudebar/update.log."
            NSApp.activate(ignoringOtherApps: true)
            e.runModal()
        }
        refreshUpdateUI()
    }

    @objc private func checkForUpdates() {
        updater.check { [weak self] state in
            guard let self else { return }
            switch state {
            case .available: self.updateNow()
            case .upToDate:
                let a = NSAlert()
                a.messageText = "Claude Buddy is up to date"
                a.informativeText = self.updater.version.isEmpty ? "" : "You have the latest version (\(self.updater.version))."
                NSApp.activate(ignoringOtherApps: true)
                a.runModal()
            case .failed(let why):
                let a = NSAlert()
                a.messageText = "Couldn't check for updates"
                a.informativeText = why
                NSApp.activate(ignoringOtherApps: true)
                a.runModal()
            case .unknown: break
            }
        }
    }

    @objc private func toggleAutoUpdate(_ sender: NSMenuItem) {
        updater.automatic.toggle()
        sender.state = updater.automatic ? .on : .off
    }

    private static func menuIconWithDot() -> NSImage {
        let base = menuIcon()
        let img = NSImage(size: base.size, flipped: true) { r in
            base.draw(in: r)
            NSColor(srgbRed: 1, green: 0.62, blue: 0.2, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: r.maxX - 8, y: 0, width: 8, height: 8)).fill()
            return true
        }
        return img
    }

    var soundWaiting: Bool {
        get { UserDefaults.standard.object(forKey: "soundWaiting") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "soundWaiting") }
    }
    var soundDone: Bool {
        get { UserDefaults.standard.object(forKey: "soundDone") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "soundDone") }
    }
    @objc private func toggleSoundWaiting(_ sender: NSMenuItem) { soundWaiting.toggle(); sender.state = soundWaiting ? .on : .off }
    @objc private func toggleSoundDone(_ sender: NSMenuItem) { soundDone.toggle(); sender.state = soundDone ? .on : .off }

    /// Right side of the status page while Claude asks for permission: Yes / No.
    /// Anywhere else (and at any other time) a tap jumps to the session.
    private func tappedStatus(at pt: CGPoint) -> Bool {
        let right = fullView.bounds.maxX
        guard model.showsAnswerButtons, pt.x > right - QuickGauges.width - 8 else { return false }
        answerPermission(approve: pt.x < right - QuickGauges.width / 2)
        return true
    }

    /// Answers the permission prompt of the waiting session: Return approves, Esc rejects.
    private func answerPermission(approve: Bool) {
        guard KeyTyper.allowed else { KeyTyper.requestAccess(); return }
        guard let sid = model.waitingSessionId else { return }
        model.activate(sessionId: sid)
        let target = model.hostApp(sessionId: sid)
        func attempt(_ n: Int) {
            let front = NSWorkspace.shared.frontmostApplication
            if let target, front?.processIdentifier == target.processIdentifier {
                // Give the app a moment to show the chat (and its permission card) before the key.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { KeyTyper.press(approve ? 36 : 53) }
            } else if n < 30 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { attempt(n + 1) }
            }
        }
        attempt(0)
    }

    @objc private func toggleAuto(_ sender: NSMenuItem) {
        autoShow.toggle()
        sender.state = autoShow ? .on : .off
    }

    @objc private func toggleRun(_ sender: NSMenuItem) {
        runCommands.toggle()
        sender.state = runCommands ? .on : .off
    }

    private static let previews: [(String, (Mood, StatusModel.PreviewExtras))] = {
        typealias X = StatusModel.PreviewExtras
        return [
            ("Idle", (.idle, X())),
            ("Sleeping (night)", (.idle, X(night: true))),
            ("Needs you", (.waiting, X())),
            ("", (.idle, X())),
            ("Working: building", (.working, X(activity: .build))),
            ("Working: reading", (.working, X(activity: .read))),
            ("Working: writing", (.working, X(activity: .write))),
            ("Working: command", (.working, X(activity: .command))),
            ("Working: web", (.working, X(activity: .web))),
            ("Working: searching", (.working, X(activity: .search))),
            ("Working: subagents", (.working, X(activity: .agent))),
            ("Working: thinking", (.working, X(activity: .think))),
            ("Coffee break (10+ min)", (.working, X(activity: .command, workSecs: 650))),
            ("Tired and sweating (30+ min, context full)", (.working, X(activity: .build, heavy: true, workSecs: 1900))),
            ("", (.idle, X())),
            ("Done", (.done, X())),
            ("Done: commit", (.done, X(celebration: .commit))),
            ("Done: push", (.done, X(celebration: .push))),
            ("Done: tests", (.done, X(celebration: .tests))),
        ]
    }()

    @objc private func preview(_ sender: NSMenuItem) {
        guard Self.previews.indices.contains(sender.tag) else { return }
        let (m, extras) = Self.previews[sender.tag].1
        showBar()
        setPage(.status)
        model.startPreview(m, extras: extras)
        island?.peek(m == .done ? 20 : 12)   // open the island for as long as the preview plays
    }

    private static func menuIcon() -> NSImage {
        let img = NSImage(size: NSSize(width: 26, height: 18), flipped: true) { r in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            Renderer.draw(c, bounds: r.insetBy(dx: 0, dy: 0), scene: Scene(mood: .idle, t: 0, title: "", subtitle: ""), compact: true)
            return true
        }
        return img
    }
}

// `TouchbarClaude --version` style CLI flags are not needed; just run the app.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
