import Cocoa

// MARK: - One open Claude Code session, as the Sessions page shows it

struct SessionRow: Equatable {
    enum State: Int { case waiting, working, done, idle }
    var id: String
    var state: State
    var project: String
    var branch: String
    /// The Claude Code profile ("" for the default ~/.claude, else the config folder's name, e.g. "claudework").
    var profile: String
    /// "3m", "!" or "✓": kept coarse so the row only redraws when it has something new to say.
    var status: String

    /// A short tag for the profile: "claudework" becomes "work".
    var profileTag: String {
        guard !profile.isEmpty else { return "" }
        let low = profile.lowercased()
        return low.hasPrefix("claude") && low.count > 6 ? String(profile.dropFirst(6)) : profile
    }
}

extension StatusModel {
    /// Every session, the ones that need you first, then the ones at work, then the rest (newest first).
    func sessionRows() -> [SessionRow] {
        let now = Date().timeIntervalSince1970
        let ordered = sessions.sorted { a, b in
            let ra = Self.rowState(a, now: now).rawValue, rb = Self.rowState(b, now: now).rawValue
            return ra != rb ? ra < rb : a.updated > b.updated
        }
        return ordered.map { s in
            let lines = meta(s.id)
            let state = Self.rowState(s, now: now)
            var project = lines.count > 5 ? lines[4] : ""
            if project.isEmpty, lines.count > 1 { project = (lines[1] as NSString).lastPathComponent }
            if project.isEmpty { project = "Claude" }
            let status: String
            switch state {
            case .waiting: status = "!"
            case .done: status = "✓"
            case .idle: status = ""
            case .working:
                let secs = Int(max(0, now - s.workStart))
                status = secs < 60 ? "<1m" : secs < 3600 ? "\(secs / 60)m" : "\(secs / 3600)h"
            }
            return SessionRow(id: s.id, state: state, project: project,
                              branch: lines.count > 5 ? lines[5] : "",
                              profile: lines.count > 8 ? lines[8] : "", status: status)
        }
    }

    private static func rowState(_ s: Session, now: Double) -> SessionRow.State {
        switch s.state {
        case "waiting": return .waiting
        case "working": return now - s.updated < staleWorking ? .working : .idle
        case "done": return .done
        default: return .idle
        }
    }

    /// The tty of a session's terminal ("ttys012"), if the hook could tell.
    func tty(sessionId sid: String) -> String? {
        let lines = meta(sid)
        guard lines.count > 9, lines[9].hasPrefix("ttys"), lines[9].allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return lines[9]
    }

    /// Jumps to one session: its app comes forward, then (in Ghostty, Terminal and iTerm) its own tab.
    func jump(toSession sid: String) {
        activate(sessionId: sid)
        guard DesktopApp.chat(forCli: sid) == nil, let tty = tty(sessionId: sid),
              let bundle = hostApp(sessionId: sid)?.bundleIdentifier else { return }
        TerminalTab.focus(tty: tty, bundleId: bundle)
    }
}

// MARK: - Going to the exact terminal tab (asks the terminal app, by tty)

enum TerminalTab {
    /// The script that brings the tab on `tty` forward, for the terminals that can be asked.
    static func script(tty: String, bundleId: String) -> String? {
        let dev = "/dev/" + tty
        switch bundleId {
        case "com.mitchellh.ghostty":
            return """
            tell application id "com.mitchellh.ghostty"
                set found to (every terminal whose tty is "\(dev)")
                if (count of found) > 0 then focus (item 1 of found)
            end tell
            """
        case "com.apple.Terminal":
            return """
            tell application id "com.apple.Terminal"
                repeat with w in windows
                    repeat with t in tabs of w
                        if tty of t is "\(dev)" then
                            set selected tab of w to t
                            set index of w to 1
                        end if
                    end repeat
                end repeat
            end tell
            """
        case "com.googlecode.iterm2":
            return """
            tell application id "com.googlecode.iterm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if tty of s is "\(dev)" then
                                select w
                                select t
                                select s
                            end if
                        end repeat
                    end repeat
                end repeat
            end tell
            """
        default: return nil
        }
    }

    /// Runs off the main thread: the first time, macOS asks whether Claude Buddy may control the terminal.
    static func focus(tty: String, bundleId: String) {
        guard let source = script(tty: tty, bundleId: bundleId) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&err)
        }
    }
}

// MARK: - Starting a new session in a new Ghostty window

enum NewSession {
    /// What the new window types into its shell. A shell function works too:
    /// `defaults write com.touchbarclaude.app newSessionCommand claudework`.
    static var command: String { UserDefaults.standard.string(forKey: "newSessionCommand") ?? "claude" }

    private static func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Runs off the main thread: the first time, macOS asks whether Claude Buddy may control Ghostty.
    static func open(in folder: String) {
        let source = """
        tell application id "com.mitchellh.ghostty"
            activate
            set cfg to new surface configuration
            set initial working directory of cfg to \(quoted(folder))
            set initial input of cfg to \(quoted(command)) & linefeed
            new window with configuration cfg
        end tell
        """
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&err)
        }
    }
}

// MARK: - The folders a new session can start in

enum ProjectFolders {
    /// Every folder Claude Code has been used in, under any profile, most recently used first.
    static func list() -> [String] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var latest: [String: Date] = [:]
        for root in TodayStats.transcriptRoots() {
            let profile = root.deletingLastPathComponent()
            let config = profile.lastPathComponent == ".claude"
                ? home.appendingPathComponent(".claude.json") : profile.appendingPathComponent(".claude.json")
            guard let data = try? Data(contentsOf: config),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let projects = json["projects"] as? [String: Any] else { continue }
            for path in projects.keys {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
                // Claude Code names a project's transcript folder after its path, with a dash for every other character.
                let folder = String(path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
                let used = (try? root.appendingPathComponent(folder)
                    .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                latest[path] = max(latest[path] ?? .distantPast, used)
            }
        }
        return latest.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }

    /// Short names for the bar: the folder's own name, with its parent's when two share it.
    static func labels(_ paths: [String]) -> [String] {
        let home = NSHomeDirectory()
        let names = paths.map { $0 == home ? "~" : ($0 as NSString).lastPathComponent }
        return zip(paths, names).map { path, name in
            guard path != home, names.filter({ $0 == name }).count > 1 else { return name }
            return ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent + "/" + name
        }
    }
}

final class FirstClickButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }   // clickable in the island
}

// MARK: - The Sessions page: "+" (new session), then a scrollable row with one button per open session.
// "+" swaps that row for the folders a new session can start in; ✕ swaps it back.

final class SessionsPage: NSView, NSScrubberDataSource, NSScrubberFlowLayoutDelegate {
    private let scrubber = NSScrubber()
    private let empty = NSTextField(labelWithString: "No Claude sessions open")
    private let newButton = FirstClickButton()
    private(set) var rows: [SessionRow] = []
    private var folders: [(path: String, label: String)] = []
    private(set) var picking = false
    var onPick: ((SessionRow) -> Void)?
    var onOpen: ((String) -> Void)?
    private static let itemId = NSUserInterfaceItemIdentifier("session")
    private static let folderId = NSUserInterfaceItemIdentifier("folder")

    override init(frame: NSRect) {
        super.init(frame: frame)
        newButton.translatesAutoresizingMaskIntoConstraints = false
        setButtonIcon()
        newButton.bezelStyle = .rounded
        newButton.target = self
        newButton.action = #selector(newTapped)
        addSubview(newButton)

        scrubber.translatesAutoresizingMaskIntoConstraints = false
        scrubber.dataSource = self
        scrubber.delegate = self
        scrubber.mode = .free
        scrubber.isContinuous = false              // sliding a finger scrolls; it never picks a session
        scrubber.selectionBackgroundStyle = .roundedBackground
        scrubber.showsAdditionalContentIndicators = true
        let layout = NSScrubberFlowLayout()
        layout.itemSpacing = 6
        scrubber.scrubberLayout = layout
        scrubber.register(SessionItemView.self, forItemIdentifier: Self.itemId)
        scrubber.register(FolderItemView.self, forItemIdentifier: Self.folderId)
        addSubview(scrubber)

        empty.translatesAutoresizingMaskIntoConstraints = false
        empty.font = .systemFont(ofSize: 13, weight: .medium)
        empty.textColor = NSColor(white: 1, alpha: 0.55)
        addSubview(empty)

        NSLayoutConstraint.activate([
            newButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            newButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            newButton.widthAnchor.constraint(equalToConstant: 40),
            scrubber.leadingAnchor.constraint(equalTo: newButton.trailingAnchor, constant: 6),
            scrubber.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrubber.topAnchor.constraint(equalTo: topAnchor),
            scrubber.bottomAnchor.constraint(equalTo: bottomAnchor),
            empty.leadingAnchor.constraint(equalTo: scrubber.leadingAnchor, constant: 10),
            empty.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    private func setButtonIcon() {
        let name = picking ? "xmark" : "plus"
        if let img = NSImage(systemSymbolName: name, accessibilityDescription: picking ? "Cancel" : "New session") {
            newButton.image = img
        } else {
            newButton.title = picking ? "✕" : "+"
        }
    }

    @objc private func newTapped() {
        if picking { stopPicking(); return }
        let paths = ProjectFolders.list()
        folders = Array(zip(paths, ProjectFolders.labels(paths))).map { (path: $0.0, label: $0.1) }
        picking = true
        setButtonIcon()
        empty.stringValue = "No project folders yet"
        empty.isHidden = !folders.isEmpty
        scrubber.reloadData()
    }

    func stopPicking() {
        guard picking else { return }
        picking = false
        folders = []
        setButtonIcon()
        empty.stringValue = "No Claude sessions open"
        empty.isHidden = !rows.isEmpty
        scrubber.reloadData()
    }

    func setRows(_ list: [SessionRow]) {
        guard !picking else { rows = list; return }   // shown again when picking ends
        guard list != rows else { return }
        // Same sessions in the same order: redraw them in place, so a finger scrolling isn't interrupted.
        let sameShape = list.map(\.id) == rows.map(\.id)
            && zip(list, rows).allSatisfy { SessionItemView.width(of: $0) == SessionItemView.width(of: $1) }
        rows = list
        empty.isHidden = !list.isEmpty
        if sameShape {
            for i in list.indices { (scrubber.itemViewForItem(at: i) as? SessionItemView)?.row = list[i] }
        } else {
            scrubber.reloadData()
        }
    }

    func numberOfItems(for scrubber: NSScrubber) -> Int { picking ? folders.count : rows.count }

    func scrubber(_ scrubber: NSScrubber, viewForItemAt index: Int) -> NSScrubberItemView {
        if picking {
            let v = scrubber.makeItem(withIdentifier: Self.folderId, owner: nil) as? FolderItemView ?? FolderItemView()
            v.label = folders[index].label
            return v
        }
        let v = scrubber.makeItem(withIdentifier: Self.itemId, owner: nil) as? SessionItemView ?? SessionItemView()
        v.row = rows[index]
        return v
    }

    func scrubber(_ scrubber: NSScrubber, layout: NSScrubberFlowLayout, sizeForItemAt index: Int) -> NSSize {
        NSSize(width: picking ? FolderItemView.width(of: folders[index].label) : SessionItemView.width(of: rows[index]), height: 30)
    }

    func scrubber(_ scrubber: NSScrubber, didSelectItemAt index: Int) {
        if picking {
            guard folders.indices.contains(index) else { return }
            onOpen?(folders[index].path)
            stopPicking()
            return
        }
        guard rows.indices.contains(index) else { return }
        onPick?(rows[index])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { scrubber.selectedIndex = -1 }   // so the same one can be tapped again
    }
}

final class SessionItemView: NSScrubberItemView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }   // clickable in the island
    var row: SessionRow? { didSet { if row != oldValue { needsDisplay = true } } }
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let small = NSFont.systemFont(ofSize: 11, weight: .regular)
    private static let padding: CGFloat = 10
    private static let dot: CGFloat = 8
    private static let statusWidth: CGFloat = 26   // fixed, so "3m" turning into "12m" never resizes the row

    private static func color(_ s: SessionRow.State) -> NSColor {
        switch s {
        case .waiting: return NSColor(srgbRed: 1, green: 0.62, blue: 0.2, alpha: 1)      // amber, as on the status page
        case .working: return NSColor(srgbRed: 0.44, green: 0.72, blue: 0.91, alpha: 1)  // sky
        case .done: return NSColor(srgbRed: 0.45, green: 0.85, blue: 0.5, alpha: 1)      // green
        case .idle: return NSColor(white: 1, alpha: 0.35)
        }
    }

    private static func short(_ s: String, _ max: Int) -> String {
        s.count > max ? String(s.prefix(max - 1)) + "…" : s
    }

    /// dot, project, then (dimmer) the branch and the profile's tag.
    private static func text(_ r: SessionRow) -> NSAttributedString {
        let s = NSMutableAttributedString(string: short(r.project, 22), attributes: [.font: font, .foregroundColor: NSColor.white])
        if !r.branch.isEmpty {
            s.append(NSAttributedString(string: "  " + short(r.branch, 18), attributes: [.font: small, .foregroundColor: NSColor(white: 1, alpha: 0.5)]))
        }
        if !r.profileTag.isEmpty {
            s.append(NSAttributedString(string: "  " + short(r.profileTag, 10),
                                        attributes: [.font: small, .foregroundColor: NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)]))   // Claude clay
        }
        return s
    }

    static func width(of r: SessionRow) -> CGFloat {
        ceil(padding + dot + 7 + text(r).size().width + 6 + statusWidth + padding - 4)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let r = row else { return }
        let box = bounds
        let tint = Self.color(r.state)
        (r.state == .waiting ? tint.withAlphaComponent(0.28) : NSColor(white: 1, alpha: 0.14)).setFill()
        NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7).fill()
        tint.setFill()
        NSBezierPath(ovalIn: NSRect(x: box.minX + Self.padding, y: box.midY - Self.dot / 2, width: Self.dot, height: Self.dot)).fill()
        let t = Self.text(r)
        let sz = t.size()
        t.draw(at: NSPoint(x: box.minX + Self.padding + Self.dot + 7, y: box.midY - sz.height / 2))
        if !r.status.isEmpty {
            let st = NSAttributedString(string: r.status, attributes: [.font: Self.font, .foregroundColor: tint])
            let ss = st.size()
            st.draw(at: NSPoint(x: box.maxX - Self.padding + 4 - ss.width, y: box.midY - ss.height / 2))
        }
    }
}

final class FolderItemView: NSScrubberItemView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }   // clickable in the island
    var label = "" { didSet { if label != oldValue { needsDisplay = true } } }
    private static let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white]

    static func width(of label: String) -> CGFloat {
        ceil(NSAttributedString(string: label, attributes: attrs).size().width) + 24
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 1, alpha: 0.14).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        let t = NSAttributedString(string: label, attributes: Self.attrs)
        let sz = t.size()
        t.draw(at: NSPoint(x: bounds.midX - sz.width / 2, y: bounds.midY - sz.height / 2))
    }
}
