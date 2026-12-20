import AppKit

func testSchedule() {
    let suite = "local.tinyeyebreak.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    func time(_ seconds: TimeInterval) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

    defaults.set(-1, forKey: "everyMinutes")
    defaults.set(0, forKey: "breakSeconds")
    var schedule = Schedule(defaults: defaults)
    schedule.restart(at: time(0))
    precondition(schedule.phase == .working && schedule.deadline == time(1200))
    precondition(schedule.breakSeconds == 20)

    // Changing the length or reselecting the interval must not postpone the break.
    schedule.setLength(30)
    schedule.setInterval(20, at: time(100))
    precondition(schedule.deadline == time(1200))
    schedule.setInterval(10, at: time(200))
    precondition(schedule.deadline == time(800))
    let restored = Schedule(defaults: defaults)
    precondition(restored.everyMinutes == 10 && restored.breakSeconds == 30)

    schedule.takeBreak(at: time(800))
    schedule.takeBreak(at: time(801))
    precondition(schedule.phase == .onBreak && schedule.deadline == time(830))
    schedule.restart(at: time(830))
    precondition(schedule.deadline == time(1430))

    // A manual break temporarily owns the timer. Cancel must restore the original pause.
    schedule.togglePause(at: time(900))
    schedule.setInterval(15, at: time(910))
    precondition(schedule.phase == .paused && schedule.deadline == time(4500))
    schedule.takeBreak(at: time(950))
    precondition(schedule.phase == .onBreak && schedule.deadline == time(980))
    schedule.restart(at: time(960))
    precondition(schedule.phase == .paused && schedule.deadline == time(4500))

    // A pause that expires during the manual break should not be restarted.
    schedule.takeBreak(at: time(4490))
    schedule.restart(at: time(4520))
    precondition(schedule.phase == .working && schedule.deadline == time(5420))
    precondition(schedule.pausedUntil == nil)

    // Wait for both the Mac and the display to wake, even if a break was visible.
    schedule.takeBreak(at: time(4600))
    schedule.sleep(until: NSWorkspace.screensDidWakeNotification)
    schedule.sleep(until: NSWorkspace.didWakeNotification)
    schedule.wake(NSWorkspace.didWakeNotification, at: time(4700))
    schedule.takeBreak(at: time(4710))
    precondition(schedule.phase == .asleep && schedule.deadline == nil)
    schedule.wake(NSWorkspace.screensDidWakeNotification, at: time(4800))
    precondition(schedule.phase == .working && schedule.deadline == time(5700))

    schedule.togglePause(at: time(5000))
    schedule.sleep(until: NSWorkspace.didWakeNotification)
    schedule.wake(NSWorkspace.didWakeNotification, at: time(6000))
    precondition(schedule.phase == .paused && schedule.deadline == time(8600))
    schedule.sleep(until: NSWorkspace.didWakeNotification)
    schedule.wake(NSWorkspace.didWakeNotification, at: time(9000))
    precondition(schedule.phase == .working && schedule.deadline == time(9900))
    schedule.togglePause(at: time(9010))
    schedule.togglePause(at: time(9020))
    precondition(schedule.phase == .working && schedule.deadline == time(9920))
}

func testLaunch() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: home, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: home) }

    let lock = home.appendingPathComponent("tinyeyebreak.lock").path
    precondition(acquireLock(lock) && !acquireLock(lock))

    let agent = LoginAgent(home: home)
    let script = home.appendingPathComponent("tinyeyebreak.swift")
    try fm.copyItem(at: currentExecutable(), to: script)
    do {
        try agent.toggle(executable: script)
        preconditionFailure("A Swift script must not be installed as a login executable")
    } catch {
        precondition(!agent.enabled)
    }

    try agent.toggle()
    let data = try Data(contentsOf: agent.plist)
    let object = try PropertyListSerialization.propertyList(from: data, format: nil)
    let plist = object as! [String: Any]
    precondition(plist["Label"] as? String == "local.tinyeyebreak")
    precondition(plist["ProgramArguments"] as? [String] == [currentExecutable().path])
    precondition(plist["RunAtLoad"] as? Bool == true)
    try agent.toggle()
    precondition(!agent.enabled)

    try fm.createDirectory(at: agent.plist, withIntermediateDirectories: false)
    do {
        try agent.toggle()
        preconditionFailure("Launch at Login must never remove a directory")
    } catch {
        precondition(fm.fileExists(atPath: agent.plist.path))
    }
}

@main
struct TinyEyeBreakTests {
    static func main() throws {
        testSchedule()
        try testLaunch()
        print("Schedule and launch tests passed")
    }
}
