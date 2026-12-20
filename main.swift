import AppKit
import IOKit.ps
import SwiftUI

// MARK: - System state

enum AutoOff: Equatable {
    case none
    case at(Date)
}

/// A coding-agent session as recorded by session-hook.sh in ~/.vigil/sessions
/// (Claude Code, Codex, Gemini), or the local Ollama server.
struct AgentSession: Identifiable, Equatable {
    let id: String
    var tool: String       // "Claude Code", "Codex", "Gemini" or "Ollama"
    var folder: String     // last component of the session's working directory
    var title: String      // start of its most recent prompt, if known
    var working: Bool      // false = idle, waiting for you, closed or crashed
    var gone: Bool         // closed, or its claude process no longer exists
    var since: Date        // last recorded event; for an idle session, when it went idle
    var watched: Bool      // ticked in the app
}

final class LidState: ObservableObject {
    @Published var isOn = false
    @Published var busy = false
    @Published var onBattery = false
    /// True once the sudoers rule is installed, so toggling needs no password.
    @Published var passwordless = false
    @Published var autoOff: AutoOff = .none
    /// Sessions reported by the hooks, plus Ollama; ticked ones drive the idle turn-off.
    @Published var sessions: [AgentSession] = []

    /// Called on the main thread whenever `isOn` has been re-read.
    var onChange: (() -> Void)?

    private let queue = DispatchQueue(label: "vigil.pmset")
    private var napGuard: NSObjectProtocol?

    static let sudoersFile = "/private/etc/sudoers.d/vigil"
    static let sessionsDir = NSHomeDirectory() + "/.vigil/sessions"
    static let ollamaURL = "http://127.0.0.1:11434/api/ps"
    /// When Ollama was first seen with no model loaded (only touched on `queue`).
    private static var ollamaIdleSince: Date?
    /// How long every ticked session must stay idle before Vigil turns off.
    static let idleLimit: TimeInterval = 10 * 60

    init() {
        let d = UserDefaults.standard
        if d.double(forKey: "autoOffDeadline") > 0 {
            autoOff = .at(Date(timeIntervalSince1970: d.double(forKey: "autoOffDeadline")))
        }
    }

    func refresh() {
        queue.async {
            let on = Self.readSleepDisabled()
            let battery = Self.readOnBattery()
            let pwless = FileManager.default.fileExists(atPath: Self.sudoersFile)
            let found = Self.readSessions()
            DispatchQueue.main.async {
                if self.isOn != on { self.isOn = on }
                if self.onBattery != battery { self.onBattery = battery }
                if self.passwordless != pwless { self.passwordless = pwless }
                if self.sessions != found { self.sessions = found }
                self.stateSettled()
            }
        }
    }

    func set(_ on: Bool) {
        guard !busy, on != isOn else { return }
        busy = true
        queue.async {
            Self.writeSleepDisabled(on)
            let now = Self.readSleepDisabled()
            DispatchQueue.main.async {
                self.busy = false
                self.isOn = now
                self.stateSettled()
            }
        }
    }

    func setAutoOff(_ mode: AutoOff) {
        autoOff = mode
        let d = UserDefaults.standard
        if case .at(let date) = mode {
            d.set(date.timeIntervalSince1970, forKey: "autoOffDeadline")
        } else {
            d.removeObject(forKey: "autoOffDeadline")
        }
    }

    /// Tick or untick a session. Ticks are files, so they survive an app restart.
    func setWatched(_ id: String, _ watched: Bool) {
        let path = Self.sessionsDir + "/" + id + ".watch"
        if watched {
            FileManager.default.createFile(atPath: path, contents: nil)
        } else {
            try? FileManager.default.removeItem(atPath: path)
        }
        if let i = sessions.firstIndex(where: { $0.id == id }) { sessions[i].watched = watched }
        onChange?()
    }

    var watchedSessions: [AgentSession] { sessions.filter(\.watched) }

    /// When the idle rule will turn Vigil off: nil while nothing is ticked
    /// or while any ticked session is still working.
    var idleDeadline: Date? {
        let watched = watchedSessions
        guard !watched.isEmpty, !watched.contains(where: \.working),
              let lastIdle = watched.map(\.since).max() else { return nil }
        return lastIdle.addingTimeInterval(Self.idleLimit)
    }

    private func clearWatches() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: Self.sessionsDir)) ?? [] where name.hasSuffix(".watch") {
            try? fm.removeItem(atPath: Self.sessionsDir + "/" + name)
        }
        for i in sessions.indices { sessions[i].watched = false }
    }

    /// One admin prompt that installs a sudoers rule for exactly the two pmset
    /// commands this app runs, so later toggles (and auto-off) need no password.
    func installPasswordless() {
        guard !busy else { return }
        let user = NSUserName()
        guard user.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) != nil else { return }
        let rule = "\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"
        let tmp = Self.sudoersFile + ".tmp"   // names containing a dot are ignored by sudo
        let shell = "/usr/bin/printf '%s\\n' '\(rule)' > \(tmp) && /usr/sbin/visudo -cf \(tmp) "
            + "&& /bin/chmod 0440 \(tmp) && /bin/mv -f \(tmp) \(Self.sudoersFile) "
            + "|| { /bin/rm -f \(tmp); exit 1; }"
        busy = true
        queue.async {
            Self.runAsAdmin(shell, prompt: "Vigil wants to switch lid-closed sleep on and off without asking for your password each time.")
            DispatchQueue.main.async {
                self.busy = false
                self.refresh()
            }
        }
    }

    private func stateSettled() {
        if isOn {
            if napGuard == nil {
                // Keep timers punctual while the app sits in the menu bar.
                napGuard = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep, reason: "Vigil auto-off")
            }
            checkAutoOff()
        } else if !busy {
            if autoOff != .none { setAutoOff(.none) }
            if !watchedSessions.isEmpty { clearWatches() }
            if let g = napGuard { ProcessInfo.processInfo.endActivity(g); napGuard = nil }
        }
        onChange?()
    }

    private func checkAutoOff() {
        guard !busy else { return }
        if case .at(let date) = autoOff, Date() >= date {
            set(false)
        } else if let deadline = idleDeadline, Date() >= deadline {
            set(false)
        }
    }

    @discardableResult
    private static func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    /// Runs a shell command as root through the standard macOS admin prompt.
    /// Cancelling the prompt simply leaves things unchanged.
    private static func runAsAdmin(_ shell: String, prompt: String) {
        func quote(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        run("/usr/bin/osascript",
            ["-e", "do shell script \(quote(shell)) with prompt \(quote(prompt)) with administrator privileges"])
    }

    private static func readSleepDisabled() -> Bool {
        for line in run("/usr/bin/pmset", ["-g"]).output.split(separator: "\n")
        where line.contains("SleepDisabled") {
            // pmset separates the name and value with tabs, not spaces.
            return line.split(whereSeparator: { $0 == " " || $0 == "\t" }).last == "1"
        }
        return false
    }

    /// pmset needs root: use the passwordless sudoers rule when it is installed,
    /// otherwise fall back to the admin prompt.
    private static func writeSleepDisabled(_ on: Bool) {
        let value = on ? "1" : "0"
        if run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", value]).status == 0 { return }
        runAsAdmin("/usr/bin/pmset -a disablesleep \(value)",
                   prompt: "Vigil wants to turn lid-closed sleep \(on ? "off" : "back on").")
    }

    private static func readOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue()
        else { return false }
        return (type as String) == kIOPMBatteryPowerKey
    }

    private static func readSessions() -> [AgentSession] {
        let fm = FileManager.default
        let dir = sessionsDir
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        var result: [AgentSession] = []
        for name in names where name.hasSuffix(".state") {
            let id = String(name.dropLast(".state".count))
            let base = dir + "/" + id
            guard let state = try? String(contentsOfFile: base + ".state", encoding: .utf8),
                  let attrs = try? fm.attributesOfItem(atPath: base + ".state"),
                  let since = attrs[.modificationDate] as? Date else { continue }
            let meta = ((try? String(contentsOfFile: base + ".meta", encoding: .utf8)) ?? "")
                .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let pid = Int32(meta.first ?? "") ?? 0
            let cwd = meta.count > 1 ? meta[1] : ""
            let title = meta.count > 2 ? meta[2] : ""
            let tool = ["claude": "Claude Code", "codex": "Codex", "gemini": "Gemini"][meta.count > 3 ? meta[3] : ""] ?? "Claude Code"
            // A session whose claude process is gone can never report "idle" itself.
            let alive = pid <= 0 || kill(pid, 0) == 0 || errno == EPERM
            let status = state.trimmingCharacters(in: .whitespacesAndNewlines)
            let gone = status == "ended" || !alive
            let watched = fm.fileExists(atPath: base + ".watch")
            let age = Date().timeIntervalSince(since)
            if gone && !watched && age > 3600 {
                for ext in [".state", ".meta"] { try? fm.removeItem(atPath: base + ext) }
                continue
            }
            guard watched || (!gone && age < 24 * 3600) else { continue }
            result.append(AgentSession(
                id: id, tool: tool,
                folder: cwd.isEmpty ? "Session" : (cwd as NSString).lastPathComponent,
                title: title, working: status == "busy" && !gone, gone: gone,
                since: since, watched: watched))
        }
        result.sort { $0.since > $1.since }
        let shown = result.filter(\.watched) + result.filter { !$0.watched }.prefix(5)
        return shown.sorted { $0.since > $1.since } + readOllama()
    }

    /// Local models have no sessions, so the Ollama server is one row: working
    /// while any model is loaded. Ollama unloads a model a few minutes after its
    /// last request (5 by default), so "no model loaded" means it has gone quiet.
    private static func readOllama() -> [AgentSession] {
        let watched = FileManager.default.fileExists(atPath: sessionsDir + "/ollama.watch")
        let reply = run("/usr/bin/curl", ["-s", "-m", "1", ollamaURL])
        var models: [String]?
        if reply.status == 0, let data = reply.output.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            models = ((json["models"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
        }
        if let models, !models.isEmpty {
            ollamaIdleSince = nil
            return [AgentSession(id: "ollama", tool: "Ollama", folder: "Local models",
                                 title: models.joined(separator: ", "), working: true, gone: false,
                                 since: Date(), watched: watched)]
        }
        guard models != nil || watched else { return [] }   // server not running and not ticked
        let since = ollamaIdleSince ?? Date()
        ollamaIdleSince = since
        return [AgentSession(id: "ollama", tool: "Ollama", folder: "Local models",
                             title: models == nil ? "Server not running" : "No model loaded",
                             working: false, gone: models == nil, since: since, watched: watched)]
    }
}

func remainingText(until date: Date, now: Date = Date()) -> String {
    let s = max(0, Int(date.timeIntervalSince(now).rounded()))
    if s >= 3600 { return "\(s / 3600) hr \((s % 3600) / 60) min" }
    return String(format: "%d:%02d", s / 60, s % 60)
}

// MARK: - Symbols

enum Symbol {
    /// First SF Symbol name in the list that exists on this macOS version.
    static func name(_ candidates: [String]) -> String {
        candidates.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }
            ?? "circle.fill"
    }
    static let on = name(["cup.and.heat.waves.fill", "cup.and.saucer.fill", "sun.max.fill"])
    static let off = name(["moon.zzz.fill", "moon.fill"])
}

// MARK: - Window UI

struct ContentView: View {
    @ObservedObject var state: LidState
    /// Reports the content's natural height so the window can follow it.
    var onHeight: (CGFloat) -> Void = { _ in }

    private var accent: [Color] {
        state.isOn
            ? [Color(red: 1.00, green: 0.62, blue: 0.20), Color(red: 0.98, green: 0.36, blue: 0.42)]
            : [Color(red: 0.45, green: 0.50, blue: 0.62), Color(red: 0.30, green: 0.33, blue: 0.45)]
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: accent, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 92, height: 92)
                    .shadow(color: accent[1].opacity(state.isOn ? 0.45 : 0.2), radius: state.isOn ? 18 : 8, y: 6)
                Image(systemName: state.isOn ? Symbol.on : Symbol.off)
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(.top, 46)

            Text(state.isOn ? "Awake" : "Off")
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .padding(.top, 18)
                .contentTransition(.opacity)

            Text(state.isOn
                 ? "Your Mac keeps running with the lid closed."
                 : "Your Mac sleeps normally when the lid closes.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
                .padding(.horizontal, 28)

            HStack(spacing: 10) {
                Text("Stay awake with lid closed")
                    .font(.system(size: 13, weight: .medium))
                Spacer(minLength: 8)
                if state.busy {
                    ProgressView().controlSize(.small)
                }
                Toggle("", isOn: Binding(get: { state.isOn }, set: { state.set($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(accent[0])
                    .disabled(state.busy)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.08)))
            .padding(.horizontal, 20)
            .padding(.top, 24)

            if state.isOn {
                autoOffCard
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
                    .transition(.opacity)
            }

            HStack(spacing: 6) {
                Image(systemName: state.onBattery ? "battery.50" : "powerplug.fill")
                Text(powerText)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(state.isOn && state.onBattery ? Color.orange : Color.secondary)
            .padding(.top, 14)
            .padding(.bottom, 22)
        }
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            LinearGradient(colors: [accent[0].opacity(state.isOn ? 0.16 : 0.07), .clear],
                           startPoint: .top, endPoint: .center)
        )
        .background(.regularMaterial)
        .animation(.easeInOut(duration: 0.35), value: state.isOn)
        .animation(.easeInOut(duration: 0.2), value: state.busy)
        .ignoresSafeArea()
    }

    private var autoOffCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("Turn off automatically")
                    .font(.system(size: 13, weight: .medium))
                Spacer(minLength: 8)
                Menu(timerLabel) {
                    Button("No timer") { state.setAutoOff(.none) }
                    Divider()
                    ForEach([15, 30, 60, 120, 240], id: \.self) { minutes in
                        Button(minutes < 60 ? "In \(minutes) minutes" : "In \(minutes / 60) hour\(minutes == 60 ? "" : "s")") {
                            state.setAutoOff(.at(Date().addingTimeInterval(Double(minutes) * 60)))
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(!state.passwordless || state.busy)
            }

            if case .at(let date) = state.autoOff {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("Timer: turns off in \(remainingText(until: date, now: context.date))")
                        .monospacedDigit()
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }

            if !state.passwordless {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Needs a one-time setup so it can turn off without your password.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Set up…") { state.installPasswordless() }
                        .controlSize(.small)
                        .disabled(state.busy)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            } else {
                Divider()
                Text("When these sessions are idle for 10 minutes")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if state.sessions.isEmpty {
                    Text("No sessions seen yet. A session shows up here once it does something.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(state.sessions) { session in
                        sessionRow(session)
                    }
                }

                if let deadline = state.idleDeadline {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("All ticked sessions are idle — turning off in \(remainingText(until: deadline, now: context.date))")
                            .monospacedDigit()
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.08)))
    }

    private func sessionRow(_ session: AgentSession) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Toggle(isOn: Binding(get: { session.watched }, set: { state.setWatched(session.id, $0) })) {
                VStack(alignment: .leading, spacing: 1) {
                    (Text(session.folder).font(.system(size: 12, weight: .medium))
                        + Text("  \(session.tool)").font(.system(size: 11)).foregroundColor(.secondary))
                        .lineLimit(1)
                    if !session.title.isEmpty {
                        Text(session.title)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
            .toggleStyle(.checkbox)
            Spacer(minLength: 6)
            HStack(spacing: 4) {
                Circle()
                    .fill(session.working ? Color.green : Color.secondary.opacity(0.5))
                    .frame(width: 6, height: 6)
                Text(sessionStatus(session))
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize()
        }
    }

    private func sessionStatus(_ session: AgentSession) -> String {
        if session.working { return "Working" }
        if session.gone { return "Closed" }
        let minutes = Int(Date().timeIntervalSince(session.since) / 60)
        return minutes < 1 ? "Idle" : "Idle \(minutes) min"
    }

    private var timerLabel: String {
        if case .at = state.autoOff { return "Timer" }
        return "No timer"
    }

    private var powerText: String {
        if state.onBattery {
            return state.isOn ? "On battery — plug in to avoid draining it" : "On battery"
        }
        return "Plugged in"
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    let state = LidState()
    var window: NSWindow?
    var statusItem: NSStatusItem?
    var timer: Timer?
    var firstRead = true
    var autoOffItem: NSMenuItem?

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let item = autoOffItem else { return }
        var deadlines: [Date] = []
        if case .at(let date) = state.autoOff { deadlines.append(date) }
        if let date = state.idleDeadline { deadlines.append(date) }
        let watching = state.watchedSessions.count
        if let next = deadlines.min() {
            item.title = "Turns off in \(remainingText(until: next))"
            item.isHidden = false
        } else if watching > 0 {
            item.title = "Watching \(watching) session\(watching == 1 ? "" : "s")"
            item.isHidden = false
        } else {
            item.isHidden = true
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        state.onChange = { [weak self] in self?.stateDidRefresh() }
        state.refresh()
        showWindow()
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.state.refresh() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Opening the app again (Finder, Spotlight, Dock) brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: Window

    @objc func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: .zero,
                             styleMask: [.titled, .closable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Vigil"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.standardWindowButton(.miniaturizeButton)?.isHidden = true
            w.standardWindowButton(.zoomButton)?.isHidden = true
            let host = NSHostingView(rootView: ContentView(state: state) { [weak self] height in
                self?.resizeWindow(toContentHeight: height)
            })
            // The window is resized by hand below: letting the hosting view drive the
            // window size through Auto Layout crashes when the height changes at runtime.
            host.sizingOptions = []
            w.contentView = host
            w.setContentSize(NSSize(width: 320, height: 380))
            w.center()
            w.delegate = self
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        state.refresh()
    }

    /// Grow or shrink the window to fit the content, keeping its top edge in place.
    private func resizeWindow(toContentHeight height: CGFloat) {
        DispatchQueue.main.async { [weak self] in
            guard let w = self?.window, height > 0 else { return }
            let target = w.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 320, height: height.rounded(.up))).size
            var frame = w.frame
            guard abs(frame.height - target.height) > 0.5 || abs(frame.width - target.width) > 0.5 else { return }
            frame.origin.y = frame.maxY - target.height
            frame.size = target
            w.setFrame(frame, display: true)
        }
    }

    func windowWillClose(_ notification: Notification) {
        // On: live on in the menu bar only. Off: nothing left to show, so quit.
        if state.isOn {
            NSApp.setActivationPolicy(.accessory)
        } else {
            NSApp.terminate(nil)
        }
    }

    // MARK: Menu bar

    private func stateDidRefresh() {
        if state.isOn {
            if statusItem == nil { installStatusItem() }
        } else {
            removeStatusItem()
            // Turned off while only the menu bar icon was showing: nothing left to show.
            if !firstRead, window?.isVisible != true, !state.busy {
                NSApp.terminate(nil)
            }
        }
        firstRead = false
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: Symbol.on, accessibilityDescription: "Vigil is on")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = "Vigil is on"

        let menu = NSMenu()
        let header = NSMenuItem(title: "Vigil is On", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        let detail = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        detail.isEnabled = false
        menu.addItem(detail)
        autoOffItem = detail
        menu.delegate = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Turn Off", action: #selector(turnOff), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open Vigil", action: #selector(showWindow), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q").target = self
        item.menu = menu
        statusItem = item
    }

    private func removeStatusItem() {
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    @objc func turnOff() { state.set(false) }
    @objc func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
