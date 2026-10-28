import Darwin
import Foundation

struct ShellResult {
    var code: Int32
    var out: String
    var err: String

    var ok: Bool { code == 0 }
    /// The most useful output for an error message.
    var message: String {
        let e = err.trimmingCharacters(in: .whitespacesAndNewlines)
        return e.isEmpty ? out.trimmingCharacters(in: .whitespacesAndNewlines) : e
    }
}

/// Runs processes off the main thread. Privileged operations go through
/// `sudo -n` so the app never prompts after the one-time installer step,
/// which drops a narrow NOPASSWD sudoers file (see Resources/kanata-gui.sudoers).
enum Shell {
    static func run(_ executable: String, _ args: [String]) async -> ShellResult {
        await Task.detached { runSync(executable, args) }.value
    }

    static func runPrivileged(_ args: [String]) async -> ShellResult {
        await run("/usr/bin/sudo", ["-n"] + args)
    }

    private final class Output: @unchecked Sendable { var data = Data() }

    static func runSync(_ executable: String, _ args: [String]) -> ShellResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch {
            return ShellResult(code: 127, out: "", err: error.localizedDescription)
        }
        // Drain both pipes while the process runs: waiting first would
        // deadlock once it fills a pipe buffer (64 KB).
        let errOutput = Output()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            errOutput.data = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        return ShellResult(
            code: p.terminationStatus,
            out: String(decoding: outData, as: UTF8.self),
            err: String(decoding: errOutput.data, as: UTF8.self)
        )
    }

    /// Runs `/bin/sh <script> <args…>` as root after the standard macOS admin
    /// password prompt. Every argument is quoted by AppleScript itself, so
    /// paths with spaces or odd version strings cannot break out of the
    /// command. Output goes to `KanataConstants.setupLog` for the UI to follow.
    static func runScriptAsAdmin(_ script: String, _ args: [String]) async -> ShellResult {
        let appleScript = [
            "on run argv",
            "set cmd to \"umask 022; /bin/sh\"",
            "repeat with a in argv",
            "set cmd to cmd & \" \" & quoted form of (a as text)",
            "end repeat",
            "do shell script cmd & \" > \(KanataConstants.setupLog.path) 2>&1\" with administrator privileges",
            "end run",
        ]
        return await run("/usr/bin/osascript", appleScript.flatMap { ["-e", $0] } + [script] + args)
    }

    /// Whether something accepts TCP connections on 127.0.0.1:`port`.
    static func isPortOpen(_ port: Int, timeoutMs: Int32 = 300) async -> Bool {
        await Task.detached { isPortOpenSync(port, timeoutMs: timeoutMs) }.value
    }

    private static func isPortOpenSync(_ port: Int, timeoutMs: Int32) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(clamping: port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, timeoutMs) == 1 else { return false }
        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len)
        return soError == 0
    }
}
