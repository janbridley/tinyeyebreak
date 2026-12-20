// tinyeyebreak.swift: a 20-20-20 reminder for the menu bar.
// Run with swift tinyeyebreak.swift or build with make.

import AppKit

// MARK: - Break schedule

struct Schedule {
    static let intervals = [10, 15, 20, 30, 45]
    static let lengths = [10, 15, 20, 30, 60]

    enum Phase: Equatable {
        case working, onBreak, paused, asleep
    }

    private let defaults: UserDefaults
    private(set) var everyMinutes: Int
    private(set) var breakSeconds: Int
    private(set) var phase: Phase = .asleep
    private(set) var deadline: Date?
    // A manual break or sleep can temporarily replace the timer for this deadline.
    private(set) var pausedUntil: Date?
    private var awaitingWake: Set<Notification.Name> = []

    var canTakeBreak: Bool { phase == .working || phase == .paused }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let minutes = defaults.integer(forKey: "everyMinutes")
        let seconds = defaults.integer(forKey: "breakSeconds")
        everyMinutes = Self.intervals.contains(minutes) ? minutes : 20
        breakSeconds = Self.lengths.contains(seconds) ? seconds : 20
    }

    /// Start a fresh work interval after launch, wake, or a break unless still paused.
    mutating func restart(at now: Date = Date()) {
        if let pausedUntil, pausedUntil > now {
            phase = .paused
            deadline = pausedUntil
        } else {
            pausedUntil = nil
            phase = .working
            deadline = now.addingTimeInterval(Double(everyMinutes * 60))
        }
    }

    // Display sleep, system sleep and fast user switching can overlap.
    mutating func sleep(until wake: Notification.Name) {
        awaitingWake.insert(wake)
        phase = .asleep
        deadline = nil
    }

    mutating func wake(_ event: Notification.Name, at now: Date = Date()) {
        awaitingWake.remove(event)
        if awaitingWake.isEmpty { restart(at: now) }
    }

    mutating func togglePause(at now: Date = Date()) {
        pausedUntil = pausedUntil == nil ? now.addingTimeInterval(3600) : nil
        if phase != .asleep { restart(at: now) }
    }

    mutating func takeBreak(at now: Date = Date()) {
        guard canTakeBreak else { return }
        phase = .onBreak
        deadline = now.addingTimeInterval(Double(breakSeconds))
    }

    mutating func setInterval(_ minutes: Int, at now: Date = Date()) {
        guard Self.intervals.contains(minutes), minutes != everyMinutes else { return }
        everyMinutes = minutes
        defaults.set(minutes, forKey: "everyMinutes")
        if phase == .working { restart(at: now) }
    }

    mutating func setLength(_ seconds: Int) {
        guard Self.lengths.contains(seconds), seconds != breakSeconds else { return }
        breakSeconds = seconds
        defaults.set(seconds, forKey: "breakSeconds")
    }
}

// MARK: - Single instance and terminal launches

/// Resolve the binary even when invoked by name from PATH. Leave Swift scripts in place.
func currentExecutable() -> URL {
    let argument = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    guard argument.pathExtension != "swift" else { return argument }
    var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
    let length = buffer.withUnsafeMutableBytes {
        proc_pidpath(getpid(), $0.baseAddress, UInt32($0.count))
    }
    guard length > 0 else { return argument }
    return URL(fileURLWithPath: String(decoding: buffer.prefix(Int(length)), as: UTF8.self))
}

/// Hold the lock until process exit. A second launch needs no additional menu item.
func acquireLock(_ path: String) -> Bool {
    let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard fd >= 0 else {
        perror(path)
        exit(EXIT_FAILURE)
    }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
        if errno != EWOULDBLOCK {
            perror(path)
            exit(EXIT_FAILURE)
        }
        close(fd)
        return false
    }
    return true
}

/// Return the terminal to the user. Skip launchd, the detached child and Swift scripts.
func detachIfInteractive() {
    guard getenv("TINYBREAK_DETACHED") == nil, getppid() != 1 else { return }
    let executable = currentExecutable()
    guard executable.pathExtension != "swift" else { return }
    setenv("TINYBREAK_DETACHED", "1", 1)
    var pid: pid_t = 0
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    for fd in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
        posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", O_RDWR, 0)
    }
    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
    var argv: [UnsafeMutablePointer<CChar>?] = [strdup(executable.path), nil]
    defer { free(argv[0]) }
    if posix_spawn(&pid, executable.path, &actions, &attr, &argv, environ) == 0 {
        exit(0)
    }
    posix_spawn_file_actions_destroy(&actions)
    posix_spawnattr_destroy(&attr)
    // The spawn failed. Continue in the foreground.
}

/// The per-user LaunchAgent for the unbundled binary.
struct LoginAgent {
    let plist: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        plist = home.appendingPathComponent("Library/LaunchAgents/local.tinyeyebreak.plist")
    }

    var enabled: Bool { FileManager.default.fileExists(atPath: plist.path) }

    func toggle(executable: URL = currentExecutable()) throws {
        if enabled {
            // Never recursively delete a directory that happens to have the plist's name.
            guard unlink(plist.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            return
        }
        let fm = FileManager.default
        guard executable.pathExtension != "swift", fm.isExecutableFile(atPath: executable.path)
        else {
            throw NSError(
                domain: "local.tinyeyebreak", code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Start tinyeyebreak from a compiled binary to enable Launch at Login."
                ])
        }
        let data = try PropertyListSerialization.data(
            fromPropertyList: [
                "Label": "local.tinyeyebreak",
                "ProgramArguments": [executable.path],
                "RunAtLoad": true,
            ], format: .xml, options: 0)
        try fm.createDirectory(
            at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: plist, options: .atomic)
    }
}

// MARK: - Blackout windows

/// A nonactivating panel takes Escape without switching the user's active application.
final class BlackoutWindow: NSPanel {
    override var canBecomeKey: Bool { cancel != nil }
    private var cancel: NSButton?

    /// Keep the full global frame, including the menu bar on every display.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    init(frame: NSRect) {
        // Supplying a screen here would offset the global coordinates on secondary displays.
        super.init(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .black
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    func addCancelButton(target: AnyObject, action: Selector) {
        let button = NSButton(title: "Cancel", target: target, action: action)
        button.keyEquivalent = "\u{1b}"
        button.appearance = NSAppearance(named: .vibrantDark)
        button.font = .systemFont(ofSize: 18, weight: .semibold)
        button.sizeToFit()
        button.setFrameOrigin(NSPoint(x: 40, y: 40))
        contentView?.addSubview(button)
        cancel = button
    }
}

// MARK: - Timer and menu bar

@MainActor
final class TinyEyeBreak: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private lazy var statusItem = NSStatusBar.system.statusItem(
        withLength: NSStatusItem.squareLength)
    private let login = LoginAgent()
    private var schedule = Schedule() {
        didSet {
            if oldValue.phase != schedule.phase || timer?.fireDate != schedule.deadline {
                updateTimer()
            }
        }
    }
    private var timer: Timer?
    private var overlays: [BlackoutWindow] = []

    private let sleepEvents = [
        NSWorkspace.willSleepNotification: NSWorkspace.didWakeNotification,
        NSWorkspace.screensDidSleepNotification: NSWorkspace.screensDidWakeNotification,
        NSWorkspace.sessionDidResignActiveNotification:
            NSWorkspace.sessionDidBecomeActiveNotification,
    ]

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem.button?.image = NSImage(
            systemSymbolName: "eye", accessibilityDescription: "tinyeyebreak")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        let workspace = NSWorkspace.shared.notificationCenter
        for name in Array(sleepEvents.keys) + sleepEvents.values {
            workspace.addObserver(
                self, selector: #selector(workspaceChanged(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        schedule.restart()
    }

    @objc private func workspaceChanged(_ note: Notification) {
        if let wake = sleepEvents[note.name] {
            schedule.sleep(until: wake)
        } else {
            schedule.wake(note.name)
        }
    }

    /// One deadline at a time. Common modes also fire during menu tracking and drags.
    private func updateTimer() {
        timer?.invalidate()
        timer = nil
        if schedule.phase != .onBreak { dismissOverlays() }
        updateStatus()
        guard let deadline = schedule.deadline else { return }
        let next = Timer(
            fireAt: deadline, interval: 0, target: self, selector: #selector(timerFired(_:)),
            userInfo: nil, repeats: false)
        if schedule.phase != .onBreak { next.tolerance = 1 }
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    @objc private func timerFired(_ sender: Timer) {
        guard sender === timer else { return }
        timer = nil
        statusItem.menu?.cancelTracking()
        if schedule.phase == .working {
            breakNow()
        } else {
            schedule.restart()
        }
    }

    @objc private func togglePause() {
        schedule.togglePause()
    }

    @objc private func breakNow() {
        guard schedule.canTakeBreak else { return }
        guard showOverlays() else {
            schedule.restart()
            return
        }
        schedule.takeBreak()
    }

    @objc private func endBreak() {
        if schedule.phase == .onBreak { schedule.restart() }
    }

    @objc private func screensChanged(_ note: Notification) {
        if schedule.phase == .onBreak, !showOverlays() { schedule.restart() }
    }

    /// Repeated notifications with unchanged frames need no redraw or focus change.
    private func showOverlays() -> Bool {
        let frames = NSScreen.screens.map(\.frame)
        guard !frames.isEmpty else { return false }
        if frames == overlays.map(\.frame) { return true }

        let mouse = NSEvent.mouseLocation
        let key = frames.firstIndex { NSMouseInRect(mouse, $0, false) } ?? 0
        let old = overlays
        overlays = frames.map(BlackoutWindow.init(frame:))
        for (index, window) in overlays.enumerated() where index != key {
            window.orderFrontRegardless()
        }
        overlays[key].addCancelButton(target: self, action: #selector(endBreak))
        overlays[key].makeKeyAndOrderFront(nil)
        for window in old { window.orderOut(nil) }
        return true
    }

    private func dismissOverlays() {
        for window in overlays { window.orderOut(nil) }
        overlays.removeAll()
    }

    @objc private func pickEvery(_ sender: NSMenuItem) {
        schedule.setInterval(sender.tag)
    }

    @objc private func pickBreak(_ sender: NSMenuItem) {
        schedule.setLength(sender.tag)
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            try login.toggle()
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Couldn’t change Launch at Login"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private var statusText: String {
        if schedule.phase == .onBreak { return "On break" }
        guard let deadline = schedule.deadline else { return "Sleeping" }
        let time = deadline.formatted(date: .omitted, time: .shortened)
        return schedule.phase == .paused ? "Paused until " + time : "Next break at " + time
    }

    private func updateStatus() {
        let text = statusText
        guard let button = statusItem.button, button.toolTip != text else { return }
        button.appearsDisabled = schedule.phase == .paused
        button.toolTip = text
        button.setAccessibilityLabel("tinyeyebreak, " + text)
    }

    /// Only read the login plist and populate the pickers when AppKit requests the menu.
    func menuNeedsUpdate(_ menu: NSMenu) {
        func addPicker(
            _ title: String, values: [Int], unit: String, current: Int, action: Selector
        ) {
            let picker = NSMenu()
            picker.items = values.map { value in
                let item = NSMenuItem(title: "\(value) \(unit)", action: action, keyEquivalent: "")
                item.target = self
                item.tag = value
                item.state = value == current ? .on : .off
                return item
            }
            menu.addItem(
                withTitle: "\(title) \(current) \(unit)", action: nil, keyEquivalent: ""
            ).submenu = picker
        }

        menu.removeAllItems()
        menu.addItem(withTitle: statusText, action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(.separator())
        menu.addItem(
            withTitle: schedule.pausedUntil == nil ? "Pause for one hour" : "Resume",
            action: #selector(togglePause), keyEquivalent: "p"
        ).target = self
        menu.addItem(
            withTitle: "Take a break now", action: #selector(breakNow), keyEquivalent: "b"
        ).target = self
        addPicker(
            "Break every", values: Schedule.intervals, unit: "min",
            current: schedule.everyMinutes, action: #selector(pickEvery(_:)))
        addPicker(
            "Break for", values: Schedule.lengths, unit: "s",
            current: schedule.breakSeconds, action: #selector(pickBreak(_:)))
        menu.addItem(.separator())
        // Place the check in the shortcut column. The thin space prevents a key match.
        let item = menu.addItem(
            withTitle: "Launch at Login", action: #selector(toggleLaunchAtLogin),
            keyEquivalent: login.enabled ? "✓\u{2009}" : "")
        item.keyEquivalentModifierMask = []
        item.target = self
        menu.addItem(
            withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }
}

// MARK: - Startup

#if !TESTING
    let _ = MainActor.assumeIsolated {
        detachIfInteractive()
        guard acquireLock(NSHomeDirectory() + "/Library/Caches/tinyeyebreak.lock") else {
            exit(0)
        }
        let app = NSApplication.shared
        let controller = TinyEyeBreak()
        app.delegate = controller
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(controller) { app.run() }
    }
#endif
