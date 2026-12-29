// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if os(macOS) || os(Linux)
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Runs a program the user installed with as little access as it needs. On
/// macOS its sandbox (sandbox-exec, which Homebrew uses too) lets the
/// program read itself, the system's libraries and the installed libraries
/// it is built on, and nothing else: no network, no writing, none of the
/// user's files, no other programs. Without the sandbox it is not started.
enum ConfinedProgram {
    static let sandbox = "/usr/bin/sandbox-exec"

    /// All the program is told about its surroundings.
    static let environment = ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "LANG": "C"]

    /// Everything not allowed here is refused. The names in `param` are
    /// filled in by sandbox-exec, so no path is read as part of the rules.
    static func profile(ancestors: Int, libraries: Int) -> String {
        var rules = """
        (version 1)
        (deny default)
        (import "system.sb")
        (allow process-exec (literal (param "PROGRAM")) (literal (param "LINK")))
        (allow file-read* (literal (param "PROGRAM")) (literal (param "LINK")))
        (allow file-read* (subpath "/usr/lib") (subpath "/System/Library"))
        (allow sysctl-read)

        """
        for k in 0 ..< ancestors { rules += "(allow file-read-metadata (literal (param \"FOLDER\(k)\")))\n" }
        for k in 0 ..< libraries { rules += "(allow file-read* (subpath (param \"LIBRARY\(k)\")))\n" }
        return rules
    }

    /// Where Homebrew and MacPorts keep the libraries nrsc5 is built on.
    /// Their settings and data folders are left out.
    static let libraryFolders = ["/opt/homebrew/Cellar", "/opt/homebrew/opt", "/opt/homebrew/lib", "/usr/local/Cellar", "/usr/local/opt",
                                 "/usr/local/lib", "/opt/local/lib"]

    /// The command that runs `executable` confined.
    static func command(_ executable: URL, _ arguments: [String]) -> (executable: URL, arguments: [String]) {
        let link = executable.standardizedFileURL.path
        let program = realPath(link)
        var folders: Set<String> = ["/"]
        for path in [link, program] + libraryFolders {
            var folder = URL(fileURLWithPath: path).deletingLastPathComponent().path
            while folder != "/", !folder.isEmpty {
                folders.insert(folder)
                folder = URL(fileURLWithPath: folder).deletingLastPathComponent().path
            }
        }
        let ancestors = folders.sorted()
        var out = ["-p", profile(ancestors: ancestors.count, libraries: libraryFolders.count)]
        out += ["-D", "PROGRAM=" + program, "-D", "LINK=" + link]
        for (k, folder) in ancestors.enumerated() { out += ["-D", "FOLDER\(k)=" + folder] }
        for (k, folder) in libraryFolders.enumerated() { out += ["-D", "LIBRARY\(k)=" + folder] }
        return (URL(fileURLWithPath: sandbox), out + [program] + arguments)
    }

    /// The path with every link followed, as the sandbox sees it.
    private static func realPath(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    /// Memory a running program uses, bytes; nil if it cannot be read.
    static func memoryInUse(pid: Int32) -> Int? {
        #if os(macOS)
        var usage = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        return result == 0 ? Int(usage.ri_phys_footprint) : nil
        #else
        // Pages: total, then resident.
        guard let text = try? String(contentsOfFile: "/proc/\(pid)/statm", encoding: .utf8) else { return nil }
        let fields = text.split(separator: " ")
        return fields.count > 1 ? Int(fields[1]).map { $0 * Int(sysconf(Int32(_SC_PAGESIZE))) } : nil
        #endif
    }
}
#endif
