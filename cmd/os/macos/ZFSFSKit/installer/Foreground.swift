// SPDX-License-Identifier: CDDL-1.0

import Darwin
import Darwin.crt_externs
import Foundation

private struct ForegroundError: LocalizedError {
    let operation: String
    let code: Int32

    var errorDescription: String? { "\(operation): \(String(cString: strerror(code)))" }
}

private func checkForeground(_ result: Int32, _ operation: String) throws {
    guard result == 0 else { throw ForegroundError(operation: operation, code: result) }
}

private func foregroundPipe() throws -> [Int32] {
    var descriptors = [Int32](repeating: -1, count: 2)
    guard pipe2(&descriptors, O_CLOEXEC) == 0 else {
        throw ForegroundError(operation: "pipe2", code: errno)
    }
    do {
        // A caller may have closed a standard descriptor. Do not let the pipe
        // change what the child inherits on stdin or stderr in that case.
        for index in descriptors.indices where descriptors[index] <= STDERR_FILENO {
            let fd = fcntl(descriptors[index], F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
            guard fd >= 0 else { throw ForegroundError(operation: "fcntl", code: errno) }
            close(descriptors[index])
            descriptors[index] = fd
        }
        return descriptors
    } catch {
        descriptors.forEach { close($0) }
        throw error
    }
}

private func readForegroundOutput(_ fd: Int32) throws -> Data {
    var output = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        if count == 0 { return output }
        if count < 0 {
            if errno == EINTR { continue }
            throw ForegroundError(operation: "read", code: errno)
        }
        output.append(contentsOf: buffer.prefix(count))
    }
}

/// Runs a child in the inherited process group so it can access the controlling terminal.
/// Capturing changes only stdout. The caller still owns terminal job control.
func runForeground(_ executable: String, _ arguments: [String], capture: Bool) throws -> (status: Int32, output: Data) {
    let strings = [executable] + arguments
    guard !executable.isEmpty, strings.allSatisfy({ !$0.utf8.contains(0) }) else {
        throw ForegroundError(operation: "argv", code: EINVAL)
    }
    var argv = strings.map { strdup($0) }
    defer { argv.forEach { free($0) } }
    guard argv.allSatisfy({ $0 != nil }) else { throw ForegroundError(operation: "strdup", code: ENOMEM) }
    argv.append(nil)

    var descriptors = capture ? try foregroundPipe() : []
    defer { descriptors.filter { $0 >= 0 }.forEach { close($0) } }
    var actions: posix_spawn_file_actions_t?
    try checkForeground(posix_spawn_file_actions_init(&actions), "posix_spawn_file_actions_init")
    defer { posix_spawn_file_actions_destroy(&actions) }
    if capture {
        try checkForeground(posix_spawn_file_actions_adddup2(&actions, descriptors[1], STDOUT_FILENO), "posix_spawn dup2")
        for descriptor in descriptors {
            try checkForeground(posix_spawn_file_actions_addclose(&actions, descriptor), "posix_spawn close")
        }
    }
    var pid: pid_t = 0
    // Passing no spawn attributes preserves the current process group.
    let result = argv.withUnsafeMutableBufferPointer { pointers in
        posix_spawn(&pid, executable, &actions, nil, pointers.baseAddress!, _NSGetEnviron().pointee)
    }
    try checkForeground(result, "posix_spawn \(executable)")

    var output: Result<Data, Error> = .success(Data())
    if capture {
        close(descriptors[1])
        descriptors[1] = -1
        // Drain before waitpid so the child can write more than the pipe capacity.
        output = Result { try readForegroundOutput(descriptors[0]) }
        close(descriptors[0])
        descriptors[0] = -1
    }
    var waitStatus: Int32 = 0
    while waitpid(pid, &waitStatus, 0) < 0 {
        if errno != EINTR { throw ForegroundError(operation: "waitpid", code: errno) }
    }
    // Darwin's WTERMSIG and WEXITSTATUS macros are not imported into Swift.
    let signal = waitStatus & 0x7f
    let status = signal == 0 ? (waitStatus >> 8) & 0xff : 128 + signal
    return (status, try output.get())
}
