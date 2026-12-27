// Game Button: one click pauses the heavy apps so a game gets the Mac's memory and CPU. Click again and they pick up where they left off.
// Menu bar icon: left click turns Game Mode on or off, right click shows what is paused. Opening the app again (the Desktop icon) also toggles.
// Pause = SIGSTOP: the app freezes in place, windows, tabs and unsaved work stay. Its memory stays reserved, but macOS
// compresses it or moves it to the SSD as soon as the game needs the room. Resume = SIGCONT.
// Paused: third-party apps using 100 MB or more (with all their helper processes), plus the [also pause] list.
// Never paused: Apple's own apps, background robots (launchd jobs) unless listed, games, and the [keep running] list.
// Settings: ~/Library/Application Support/Game Button/settings.txt, read on every click.
// --background starts it without toggling, which is handy for a login item or launch agent.
// See what would be paused, without pausing: "Game Button.app/Contents/MacOS/GameButton" --list
// Rebuild: ./build.sh
import AppKit
import Darwin

let supportDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Game Button")
let settingsURL = supportDir.appendingPathComponent("settings.txt")
let stateURL = supportDir.appendingPathComponent("paused.json")
let minMB = 100.0
let toggleNote = Notification.Name("io.github.gitandmaybehub.game-button.toggle")

let defaultSettings = """
# Game Button settings. One name per line. Anything after # is a note.
# A name can be an app name, a bundle id, a launchd job name, or part of a program's path. Not case sensitive.
# Changes count on the next click. No restart needed.

[keep running]
# Never paused, even when big.
Google Chrome            # browser and cloud games
Spotify                 # music while you play
Tailscale                # VPN
RustDesk                 # remote control, so you never lock yourself out
VNC
remoting_me2me_host      # Chrome Remote Desktop
Sunshine
Moonlight
Parsec
Discord
Steam
CrossOver
Whisky
Heroic
Epic Games
Battle.net
Minecraft
Prism Launcher
Roblox
GeForce NOW
OpenEmu

[also pause]
# Background programs to pause too. Everything else in the background keeps running.
# The note after # is the name shown in the menu.
com.apple.Virtualization.VirtualMachine   # Docker and other virtual machines

"""

// MARK: Settings

struct Rule { let match: String; let label: String }
struct Settings { var keep: [Rule] = []; var alsoPause: [Rule] = [] }

func loadSettings() -> Settings {
    try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
    if !FileManager.default.fileExists(atPath: settingsURL.path) {
        try? defaultSettings.write(to: settingsURL, atomically: true, encoding: .utf8)
    }
    let text = (try? String(contentsOf: settingsURL, encoding: .utf8)) ?? defaultSettings
    var s = Settings(), section = ""
    for raw in text.components(separatedBy: .newlines) {
        let parts = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let match = parts.first?.trimmingCharacters(in: .whitespaces) ?? ""
        let note = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        if match.isEmpty { continue }
        if match.hasPrefix("[") { section = match.lowercased(); continue }
        let rule = Rule(match: match.lowercased(), label: note.isEmpty ? match : note)
        if section == "[keep running]" { s.keep.append(rule) }
        if section == "[also pause]" { s.alsoPause.append(rule) }
    }
    return s
}

// MARK: Processes

struct Proc { let pid: pid_t; let ppid: pid_t; let uid: uid_t; let stopped: Bool; let start: UInt64 }
struct PausedProc: Codable { let pid: Int32; let start: UInt64 }
struct PausedApp: Codable { let name: String; let mb: Int; let procs: [PausedProc] }

func processInfo(_ pid: pid_t) -> Proc? {
    var b = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &b, size) == size else { return nil }
    return Proc(pid: pid, ppid: pid_t(b.pbi_ppid), uid: b.pbi_uid, stopped: b.pbi_status == UInt32(SSTOP),
                      start: b.pbi_start_tvsec &* 1_000_000 &+ b.pbi_start_tvusec)
}

func processTable() -> [pid_t: Proc] {
    var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 200)
    let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
    var table: [pid_t: Proc] = [:]
    for pid in pids.prefix(max(n, 0)) where pid > 0 {
        table[pid] = processInfo(pid)
    }
    return table
}

func footprintMB(_ pid: pid_t) -> Double {   // the "Memory" number Activity Monitor shows
    var r = rusage_info_v2()
    let ok = withUnsafeMutablePointer(to: &r) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
    }
    return ok == 0 ? Double(r.ri_phys_footprint) / 1_048_576 : 0
}

func pathOf(_ pid: pid_t) -> String {
    var buf = [CChar](repeating: 0, count: 4096)
    return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
}

func launchdLabels() -> [pid_t: String] {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = ["list"]
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return [:] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    var map: [pid_t: String] = [:]
    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
        let f = line.split(separator: "\t")
        if f.count == 3, let pid = pid_t(f[0]) { map[pid] = String(f[2]) }
    }
    return map
}

func isAppleApp(_ bundleID: String?) -> Bool {
    bundleID?.lowercased().hasPrefix("com.apple.") == true
}

func isGame(_ app: NSRunningApplication?, path: String) -> Bool {
    if path.lowercased().contains("/steamapps/") { return true }
    guard let url = app?.bundleURL else { return false }
    let category = Bundle(url: url)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String ?? ""
    return category.lowercased().contains("games") || url.path.lowercased().contains("/steamapps/")
}

// A kept helper and its descendants must not be included with their parent app.
func pauseTree(root: pid_t, kids: [pid_t: [pid_t]], keep: (pid_t) -> Bool) -> [pid_t] {
    var stack = [root], result: [pid_t] = []
    while let pid = stack.popLast() {
        guard !keep(pid) else { continue }
        result.append(pid)
        stack += kids[pid] ?? []
    }
    return result
}

// What Game Mode would pause right now, biggest first. Nothing is paused here.
func heavyApps(_ s: Settings) -> [PausedApp] {
    let me = getuid(), own = getpid()
    let table = processTable(), labels = launchdLabels()
    var kids: [pid_t: [pid_t]] = [:]
    for p in table.values { kids[p.ppid, default: []].append(p.pid) }
    var apps: [pid_t: NSRunningApplication] = [:]
    for a in NSWorkspace.shared.runningApplications { apps[a.processIdentifier] = a }
    func find(_ rules: [Rule], _ fields: [String]) -> Rule? {
        let hay = fields.joined(separator: "\n").lowercased()
        return rules.first { hay.contains($0.match) }
    }
    var out: [PausedApp] = []
    for p in table.values where p.ppid == 1 && p.uid == me && p.pid != own && !p.stopped {
        let path = pathOf(p.pid), app = apps[p.pid]
        let fields = [app?.localizedName ?? "", app?.bundleIdentifier ?? "", path, labels[p.pid] ?? ""]
        if isAppleApp(app?.bundleIdentifier) && app?.activationPolicy != .prohibited { continue }
        if isGame(app, path: path) || find(s.keep, fields) != nil { continue }
        let listed = find(s.alsoPause, fields)
        let thirdPartyApp = app.map { $0.activationPolicy != .prohibited } == true
            && !path.hasPrefix("/System/") && !path.hasPrefix("/usr/") && !path.hasPrefix("/Library/Apple/")
        guard listed != nil || thirdPartyApp else { continue }
        let candidates = pauseTree(root: p.pid, kids: kids) { pid in
            guard pid != p.pid else { return false } // root was checked above
            let child = apps[pid], childPath = pathOf(pid)
            return pid == own || isAppleApp(child?.bundleIdentifier)
                || isGame(child, path: childPath)
                || find(s.keep, [child?.localizedName ?? "", child?.bundleIdentifier ?? "", childPath, labels[pid] ?? ""]) != nil
        }
        var procs: [PausedProc] = [], mb = 0.0
        for pid in candidates {
            guard let q = table[pid], q.uid == me, q.pid != own, !q.stopped else { continue }
            procs.append(PausedProc(pid: pid, start: q.start))
            mb += footprintMB(pid)
        }
        if listed == nil && mb < minMB { continue }
        let name = listed?.label ?? app?.localizedName ?? (path as NSString).lastPathComponent
        out.append(PausedApp(name: name, mb: Int(mb), procs: procs))
    }
    return out.sorted { $0.mb > $1.mb }
}

// The scan can take long enough for a PID to be reused or independently stopped.
func pauseIfCurrent(_ target: PausedProc) -> Bool {
    guard let current = processInfo(target.pid), current.start == target.start,
          current.uid == getuid(), !current.stopped else { return false }
    return kill(target.pid, SIGSTOP) == 0
}

func pauseHeavyApps() -> [PausedApp] {
    heavyApps(loadSettings()).compactMap { app in
        let stopped = app.procs.filter(pauseIfCurrent)
        return stopped.isEmpty ? nil : PausedApp(name: app.name, mb: app.mb, procs: stopped)
    }
}

enum ResumeStatus { case resumed, gone, retry }

func resumeIfCurrent(_ p: PausedProc) -> ResumeStatus {
    guard p.pid > 1 else { return .gone }
    guard let current = processInfo(p.pid) else {
        return kill(p.pid, 0) != 0 && errno == ESRCH ? .gone : .retry
    }
    guard current.start == p.start else { return .gone }
    if kill(p.pid, SIGCONT) == 0 { return .resumed }
    return errno == ESRCH ? .gone : .retry
}

func resume(_ apps: [PausedApp], attempt: (PausedProc) -> ResumeStatus = resumeIfCurrent)
    -> (pending: [PausedApp], resumed: [String]) {
    var pending: [PausedApp] = [], resumed: [String] = []
    for app in apps.reversed() {
        var retry: [PausedProc] = [], woke = false
        for p in app.procs.reversed() {
            switch attempt(p) {
            case .resumed: woke = true
            case .gone: continue
            case .retry: retry.append(p)
            }
        }
        if !retry.isEmpty {
            pending.append(PausedApp(name: app.name, mb: app.mb, procs: retry.reversed()))
        } else if woke { resumed.append(app.name) }
    }
    return (pending.reversed(), resumed)
}

@discardableResult
func saveState(_ apps: [PausedApp], to url: URL = stateURL) -> Bool {
    do {
        if apps.isEmpty {
            if unlink(url.path) != 0 && errno != ENOENT { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        } else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(apps).write(to: url, options: .atomic)
        }
        return true
    } catch {
        log("Could not save pause state: \(error.localizedDescription)")
        return false
    }
}

// After a crash or restart of this app: the apps it left frozen, so the next click resumes them.
func loadState() -> [PausedApp] {
    guard let data = try? Data(contentsOf: stateURL), let apps = try? JSONDecoder().decode([PausedApp].self, from: data) else { return [] }
    let table = processTable()
    return apps.compactMap { a in
        let live = a.procs.filter { table[$0.pid]?.start == $0.start && table[$0.pid]?.stopped == true }
        return live.isEmpty ? nil : PausedApp(name: a.name, mb: a.mb, procs: live)
    }
}

func size(_ mb: Int) -> String { mb >= 1024 ? String(format: "%.1f GB", Double(mb) / 1024) : "\(mb) MB" }

func log(_ s: String) {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd h:mm:ss a"
    print("\(f.string(from: Date())) \(s)")
}

// MARK: App

class Delegate: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    var paused: [PausedApp] = []
    var hudPanel: NSPanel?
    var termSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ note: Notification) {
        paused = loadState()
        saveState(paused)
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        refreshIcon()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(toggle), name: toggleNote, object: nil,
                                                            suspensionBehavior: .deliverImmediately)
        // Never leave apps frozen: resume them before logout, restart, shutdown, or a stop from launchctl.
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(turnOff), name: NSWorkspace.willPowerOffNotification, object: nil)
        signal(SIGTERM, SIG_IGN)
        termSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termSignal?.setEventHandler { [weak self] in self?.turnOff(); exit(0) }
        termSignal?.resume()
        log("started, \(paused.isEmpty ? "Game Mode off" : "\(paused.count) apps still paused")")
        if !CommandLine.arguments.contains("--background") { toggle() }
    }

    // The Desktop icon (or the app) opened while it already runs.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        toggle()
        return false
    }

    func applicationWillTerminate(_ note: Notification) { turnOff() }

    @objc func clicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true { showMenu() } else { toggle() }
    }

    @objc func toggle() {
        if paused.isEmpty {
            paused = pauseHeavyApps()
            if !saveState(paused) {
                turnOff()
                return
            }
            log("ON: " + paused.map { "\($0.name) \(size($0.mb)) (\($0.procs.count))" }.joined(separator: ", "))
            if paused.isEmpty { hud("Nothing to pause", "No heavy apps are open") }
            else { hud("Game Mode ON", "Paused \(paused.count) apps · \(size(paused.reduce(0) { $0 + $1.mb }))") }
        } else {
            let n = resumePaused()
            if paused.isEmpty { hud("Game Mode OFF", "\(n) apps running again") }
        }
        refreshIcon()
    }

    @objc func turnOff() {
        guard !paused.isEmpty else { return }
        _ = resumePaused()
        refreshIcon()
    }

    func resumePaused() -> Int {
        let result = resume(paused)
        paused = result.pending
        saveState(paused)
        log("Resumed: " + result.resumed.joined(separator: ", "))
        if !paused.isEmpty { log("Retry needed: " + paused.map(\.name).joined(separator: ", ")) }
        return result.resumed.count
    }

    func refreshIcon() {
        let on = !paused.isEmpty
        // On = a green controller. contentTintColor on a template image draws nothing in the macOS 26 menu bar, so the image carries the color.
        var img = NSImage(systemSymbolName: on ? "gamecontroller.fill" : "gamecontroller", accessibilityDescription: "Game Button")
        if on { img = img?.withSymbolConfiguration(.init(paletteColors: [.systemGreen])) }
        img?.isTemplate = !on
        item.button?.image = img
        item.button?.toolTip = on ? "Game Mode is on: \(paused.count) apps paused. Click to resume them."
                                  : "Game Button: click to pause heavy apps for gaming."
    }

    func showMenu() {
        let menu = NSMenu()
        if paused.isEmpty {
            menu.addItem(withTitle: "Game Mode is off. Click the icon to pause heavy apps.", action: nil, keyEquivalent: "")
        } else {
            menu.addItem(withTitle: "Game Mode is on. Paused:", action: nil, keyEquivalent: "")
            for a in paused { menu.addItem(withTitle: "    \(a.name)   \(size(a.mb))", action: nil, keyEquivalent: "") }
            menu.addItem(withTitle: "Click the icon to resume them.", action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit Game Button", action: #selector(quit), keyEquivalent: "").target = self
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc func openSettings() {
        _ = loadSettings()
        NSWorkspace.shared.open(settingsURL)
    }

    @objc func quit() { NSApp.terminate(nil) }

    // A short dark card in the middle of the screen, like the volume one, then it fades.
    func hud(_ title: String, _ detail: String) {
        hudPanel?.orderOut(nil)
        guard let screen = NSScreen.main else { return }
        let w: CGFloat = 320, h: CGFloat = 132
        let panel = NSPanel(contentRect: NSRect(x: screen.frame.midX - w / 2, y: screen.frame.midY - h / 2, width: w, height: h),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let box = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        box.appearance = NSAppearance(named: .vibrantDark)
        box.material = .hudWindow
        box.state = .active
        let r: CGFloat = 22
        box.maskImage = NSImage(size: NSSize(width: r * 2 + 1, height: r * 2 + 1), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        box.maskImage?.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        box.maskImage?.resizingMode = .stretch
        let icon = NSImageView(frame: NSRect(x: (w - 60) / 2, y: 74, width: 60, height: 44))
        icon.image = NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 34, weight: .regular))
        icon.contentTintColor = title == "Game Mode ON" ? .systemGreen : .secondaryLabelColor
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 20, weight: .semibold)
        t.alignment = .center
        t.frame = NSRect(x: 12, y: 40, width: w - 24, height: 28)
        let d = NSTextField(labelWithString: detail)
        d.font = .systemFont(ofSize: 13)
        d.textColor = .secondaryLabelColor
        d.alignment = .center
        d.frame = NSRect(x: 12, y: 16, width: w - 24, height: 20)
        [icon, t, d].forEach { box.addSubview($0) }
        panel.contentView = box
        panel.orderFrontRegardless()
        hudPanel = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard self?.hudPanel === panel else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; panel.animator().alphaValue = 0 },
                                                 completionHandler: { panel.orderOut(nil) })
        }
    }
}

setvbuf(stdout, nil, _IOLBF, 0)

if CommandLine.arguments.contains("--list") {
    let apps = heavyApps(loadSettings())
    for a in apps { print(size(a.mb).padding(toLength: 10, withPad: " ", startingAt: 0) + "\(a.name) (\(a.procs.count) processes)") }
    print("Total: \(size(apps.reduce(0) { $0 + $1.mb })) in \(apps.count) apps")
    exit(0)
}

// Only one copy: a second launch just asks the running copy to toggle.
let bundleID = Bundle.main.bundleIdentifier ?? "io.github.gitandmaybehub.game-button"
if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains(where: { $0.processIdentifier != getpid() }) {
    if !CommandLine.arguments.contains("--background") {
        DistributedNotificationCenter.default().postNotificationName(toggleNote, object: nil, userInfo: nil, deliverImmediately: true)
    }
    exit(0)
}

let delegate = Delegate()
NSApplication.shared.delegate = delegate
NSApp.run()
