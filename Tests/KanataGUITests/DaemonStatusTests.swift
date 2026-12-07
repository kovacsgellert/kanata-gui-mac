import Foundation
import Testing
@testable import KanataGUI

struct LaunchdJobTests {
    /// Trimmed `launchctl print system/dev.kanata.gui.kanata` output.
    static let running = """
    system/dev.kanata.gui.kanata = {
    \tactive count = 1
    \tpath = /Library/LaunchDaemons/dev.kanata.gui.kanata.plist
    \ttype = LaunchDaemon
    \tstate = running
    \tproperties = keepalive | runatload | inferred program | system service

    \tprogram = /usr/local/libexec/kanata-gui/kanata
    \targuments = {
    \t\t/usr/local/libexec/kanata-gui/kanata
    \t\t-c
    \t}

    \truns = 1
    \tpid = 712
    \tlast exit code = (never exited)

    \tresource coalition = {
    \t\tID = 861
    \t\tstate = active
    \t}
    }
    """

    @Test func parsesTopLevelFields() throws {
        let job = try #require(LaunchdJob.parse(Self.running))
        #expect(job.state == "running")
        #expect(job.isRunning)
        #expect(job.pid == 712)
        #expect(job.runs == 1)
        #expect(job.lastExitCode == "(never exited)")
        #expect(job.keepAlive)
    }

    @Test func ignoresNestedState() throws {
        let output = "x = {\n\t\tstate = active\n\tstate = spawn scheduled\n\truns = 7\n\tlast exit code = 1\n}"
        let job = try #require(LaunchdJob.parse(output))
        #expect(job.state == "spawn scheduled")
        #expect(!job.isRunning)
        #expect(job.pid == nil)
        #expect(job.runs == 7)
        #expect(job.lastExitCode == "1")
        #expect(!job.keepAlive)
    }

    @Test func rejectsGarbage() {
        #expect(LaunchdJob.parse("Could not find service") == nil)
    }
}

struct DaemonConfigTests {
    @Test func readsProgramArgumentsAndEnabled() throws {
        let plist: [String: Any] = [
            "Label": "dev.kanata.gui.kanata",
            "ProgramArguments": ["/usr/local/libexec/kanata-gui/kanata", "-c", "/Users/me/a b.kbd", "--port", "10001"],
            "RunAtLoad": true,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let config = try #require(DaemonConfig(plistData: data))
        #expect(config.binaryPath == "/usr/local/libexec/kanata-gui/kanata")
        #expect(config.configPath == "/Users/me/a b.kbd")
        #expect(config.port == 10001)
        #expect(config.startsAtBoot)
    }

    @Test func defaultsToDisabled() throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["ProgramArguments": ["/bin/kanata"]], format: .xml, options: 0)
        let config = try #require(DaemonConfig(plistData: data))
        #expect(!config.startsAtBoot)
        #expect(config.configPath == nil)
    }
}

struct KanataStatusTests {
    let running = LaunchdJob(state: "running", pid: 1, runs: 1, lastExitCode: "(never exited)")
    let crashing = LaunchdJob(state: "spawn scheduled", pid: nil, runs: 9, lastExitCode: "1")

    @Test func notInstalledWins() {
        #expect(KanataStatus.derive(installed: false, enabled: true, job: running, portOpen: true, recentlyStarted: false) == .notInstalled)
    }

    @Test func runningNeedsTheOpenPort() {
        #expect(KanataStatus.derive(installed: true, enabled: true, job: running, portOpen: true, recentlyStarted: false) == .running)
        #expect(KanataStatus.derive(installed: true, enabled: true, job: running, portOpen: nil, recentlyStarted: false) == .running)
        #expect(KanataStatus.derive(installed: true, enabled: true, job: running, portOpen: false, recentlyStarted: true) == .starting)
        #expect(KanataStatus.derive(installed: true, enabled: true, job: running, portOpen: false, recentlyStarted: false) == .notResponding)
    }

    @Test func crashLoopIsFailing() {
        #expect(KanataStatus.derive(installed: true, enabled: true, job: crashing, portOpen: nil, recentlyStarted: false)
            == .failing(lastExitCode: "1"))
    }

    @Test func enabledButNotLoadedIsFailing() {
        #expect(KanataStatus.derive(installed: true, enabled: true, job: nil, portOpen: nil, recentlyStarted: false)
            == .failing(lastExitCode: nil))
    }

    @Test func offIsStopped() {
        #expect(KanataStatus.derive(installed: true, enabled: false, job: nil, portOpen: nil, recentlyStarted: false) == .stopped)
        #expect(KanataStatus.derive(installed: true, enabled: false, job: crashing, portOpen: nil, recentlyStarted: false) == .stopped)
    }
}

struct IsOnTests {
    let config = DaemonConfig(binaryPath: "/k", configPath: "/c.kbd", port: 10000, startsAtBoot: false)
    let legacy = DaemonConfig(binaryPath: "/k", configPath: "/c.kbd", port: 10000, startsAtBoot: true)

    @Test func onWhileLoadedWithKeepAlive() {
        let job = LaunchdJob(state: "spawn scheduled", keepAlive: true, pid: nil, runs: 3)
        #expect(KanataDaemon.isOn(config: config, job: job))
    }

    @Test func offWhenLoadedAtBootWithoutKeepAlive() {
        let job = LaunchdJob(state: "not running", pid: nil, runs: 0)
        #expect(!KanataDaemon.isOn(config: config, job: job))
        #expect(!KanataDaemon.isOn(config: config, job: nil))
    }

    @Test func legacyStartAtBootCountsAsOn() {
        #expect(KanataDaemon.isOn(config: legacy, job: nil))
    }
}

struct PreferencesTests {
    @MainActor @Test func keepsOtherKeysAndMigratesOnce() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"didRegisterLoginItem":true}"#.utf8).write(to: file)

        let prefs = Preferences(file: file)
        prefs.migrateStartKanata(wasOn: true)
        #expect(prefs.startKanataOnLaunch)
        prefs.migrateStartKanata(wasOn: false)
        #expect(prefs.startKanataOnLaunch)

        let reloaded = Preferences(file: file)
        #expect(reloaded.didRegisterLoginItem)
        #expect(reloaded.startKanataOnLaunch)
    }
}

struct KanataVersionsTests {
    @Test func driverPairing() {
        #expect(KanataVersions.requiredDriverMajor(forKanata: "v1.12.0") == 6)
        #expect(KanataVersions.requiredDriverMajor(forKanata: "kanata 1.12.0") == 6)
        #expect(KanataVersions.requiredDriverMajor(forKanata: "v1.13.0-prerelease-1") == 8)
        #expect(KanataVersions.requiredDriverMajor(forKanata: "2.0.0") == 8)
    }

    @Test func validation() {
        #expect(KanataVersions.problem(kanata: "v1.12.0", driver: "v6.2.0") == nil)
        #expect(KanataVersions.problem(kanata: "v1.13.0", driver: "v8.7.0") == nil)
        #expect(KanataVersions.problem(kanata: "v1.13.0", driver: "v6.2.0") != nil)
        #expect(KanataVersions.problem(kanata: "v1.12.0; rm -rf /", driver: "v6.2.0") != nil)
        #expect(KanataVersions.problem(kanata: "1.12.0", driver: "v6.2.0") != nil)
    }
}

struct RootControlTests {
    @Test func systemBinaryIsRootControlled() {
        #expect(KanataDaemon.isRootControlled("/bin/sh"))
    }

    @Test func userFileIsNot() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(!KanataDaemon.isRootControlled(file.path))
    }
}
