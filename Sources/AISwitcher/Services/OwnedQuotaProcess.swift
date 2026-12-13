import Darwin
import Foundation

/// A quota subprocess created atomically in its own process group, never the app/user CLI group.
/// The leader stays unreaped until all signals are sent, preventing PID/group-ID reuse during cleanup.
final class OwnedQuotaProcess {
    let pid: pid_t
    let outputDescriptor: Int32
    private var finished = false

    /// Spawn direct argv in a supplied empty directory with null stdin/stderr and piped stdout.
    /// Only this newly created group is owned; spawn or group-identity failure fails closed.
    init(executable: URL, arguments: [String], directory: URL, environment: [String: String]) throws
    {
        var descriptors: [Int32] = [0, 0]
        guard pipe(&descriptors) == 0 else { throw GoogleUsageError.commandFailed }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
            close(descriptors[1])
        }
        var spawned: pid_t = 0
        do {
            for descriptor in descriptors {
                guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) != -1 else {
                    throw GoogleUsageError.commandFailed
                }
            }
            guard fcntl(descriptors[0], F_SETFL, O_NONBLOCK) != -1,
                posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP)) == 0,
                posix_spawnattr_setpgroup(&attributes, 0) == 0,
                posix_spawn_file_actions_addchdir_np(&actions, directory.path) == 0,
                posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
                    == 0,
                posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
                    == 0,
                posix_spawn_file_actions_adddup2(&actions, descriptors[1], STDOUT_FILENO) == 0,
                posix_spawn_file_actions_addclose(&actions, descriptors[0]) == 0,
                posix_spawn_file_actions_addclose(&actions, descriptors[1]) == 0
            else { throw GoogleUsageError.commandFailed }
            let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
            let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
            defer { for pointer in argv + envp { free(pointer) } }
            let result = argv.withUnsafeBufferPointer { args in
                envp.withUnsafeBufferPointer { env in
                    posix_spawn(
                        &spawned, executable.path, &actions, &attributes, args.baseAddress!,
                        env.baseAddress!)
                }
            }
            guard result == 0 else { throw GoogleUsageError.commandFailed }
            guard spawned > 1, spawned != getpgrp(), getpgid(spawned) == spawned else {
                // No negative-PID signal is permitted before isolation has been confirmed.
                kill(spawned, SIGKILL)
                var status: Int32 = 0
                waitpid(spawned, &status, 0)
                throw GoogleUsageError.commandFailed
            }
        } catch {
            close(descriptors[0])
            throw error
        }
        pid = spawned
        outputDescriptor = descriptors[0]
    }

    /// Observe exit without reaping the leader; nil means still running. No PID ownership is released.
    func exitStatus() throws -> Int32? {
        var info = siginfo_t()
        guard waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 else {
            if errno == EINTR { return nil }
            throw GoogleUsageError.commandFailed
        }
        guard info.si_pid == pid else { return nil }
        return info.si_code == CLD_EXITED ? info.si_status : 128 + info.si_status
    }

    /// Bounded TERM→KILL of the owned group, including descendants after normal leader exit.
    /// Signals occur only while the unreaped leader reserves this group ID; unrelated groups are untouched.
    func finish() {
        guard !finished else { return }
        finished = true
        // getpgid may return ESRCH for an exited (unreaped) leader on macOS. Isolation was
        // confirmed immediately after spawn, and WNOWAIT has retained ownership of its PID.
        if pid > 1, pid != getpgrp() {
            kill(-pid, SIGTERM)
            usleep(50_000)
            kill(-pid, SIGKILL)
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        var status: Int32 = 0
        while waitpid(pid, &status, WNOHANG) == 0 && ProcessInfo.processInfo.systemUptime < deadline
        {
            usleep(10_000)
        }
        // Allow the OS to reap orphaned descendants. No further signals after releasing the leader PID.
        while kill(-pid, 0) == 0 && ProcessInfo.processInfo.systemUptime < deadline {
            usleep(10_000)
        }
        close(outputDescriptor)
    }
}
