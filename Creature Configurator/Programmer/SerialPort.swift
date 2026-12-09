import Darwin
import Foundation

/// A line-oriented byte link to the programmer. `SerialPort` is the real one; tests use a simulator.
nonisolated protocol SerialTransport: AnyObject {
    func write(_ bytes: [UInt8]) throws(ProgrammerError)
    /// The next non-empty line, without its terminator, or `nil` if none arrives within `timeout`.
    func readLine(timeout: Duration) throws(ProgrammerError) -> String?
    /// Throws away anything received but not yet read.
    func discardInput()
    func close()
}

/// A USB CDC serial port, opened with POSIX calls. Every call blocks, so use it off the main thread
/// (`ProgrammerService` runs it on its own dispatch queue).
nonisolated final class SerialPort: SerialTransport {

    let path: String
    private var fd: Int32
    private var pending = LineBuffer()

    // <sys/ttycom.h> builds these with function-like macros, which Swift can't import.
    private static let TIOCEXCL: UInt = 0x2000_740D  // _IO('t', 13)
    private static let TIOCMBIS: UInt = 0x8004_746C  // _IOW('t', 108, int)
    private static let TIOCM_DTR: Int32 = 0x002
    private static let TIOCM_RTS: Int32 = 0x004

    init(path: String) throws(ProgrammerError) {
        self.path = path
        fd = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else {
            let code = errno
            if code == EBUSY { throw .portBusy(path: path) }
            throw .portUnavailable(path: path, reason: String(cString: strerror(code)))
        }

        do throws(ProgrammerError) {
            // Keep other apps (Serial.app, screen) off the port while we're talking to it. Best effort:
            // a port someone else holds already failed to open with EBUSY above, and the sandbox
            // refuses this on some devices (pseudo-terminals) with EPERM.
            if ioctl(fd, Self.TIOCEXCL) == -1, errno == EBUSY { throw .portBusy(path: path) }

            var options = termios()
            guard tcgetattr(fd, &options) == 0 else { throw lastError("read the port settings") }
            cfmakeraw(&options)
            options.c_cflag |= tcflag_t(CLOCAL | CREAD)
            options.c_cflag |= tcflag_t(HUPCL) // drop DTR on close so the firmware ends its shell
            cfsetspeed(&options, speed_t(B115200)) // USB CDC ignores this, but set something sane
            guard tcsetattr(fd, TCSANOW, &options) == 0 else { throw lastError("configure the port") }

            // The firmware starts its shell when it sees DTR.
            var lines = Self.TIOCM_DTR | Self.TIOCM_RTS
            _ = ioctl(fd, Self.TIOCMBIS, &lines)
            tcflush(fd, TCIOFLUSH)
        } catch {
            Darwin.close(fd)
            fd = -1
            throw error
        }
    }

    deinit { close() }

    func close() {
        guard fd >= 0 else { return }
        Darwin.close(fd)
        fd = -1
    }

    func write(_ bytes: [UInt8]) throws(ProgrammerError) {
        guard fd >= 0 else { throw .disconnected }
        var written = 0
        while written < bytes.count {
            try waitFor(POLLOUT, timeout: .seconds(2), what: "the port to accept data")
            let result = bytes[written...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if result < 0 {
                if errno == EAGAIN || errno == EINTR { continue }
                throw errno == ENXIO ? .disconnected : lastError("write to the programmer")
            }
            written += result
        }
    }

    func readLine(timeout: Duration) throws(ProgrammerError) -> String? {
        let deadline = ContinuousClock.now + timeout
        while true {
            if let line = pending.takeLine() { return line }
            let remaining = deadline - .now
            guard remaining > .zero else { return nil }
            guard try waitForInput(timeout: remaining) else { return nil }
            try readAvailable()
        }
    }

    func discardInput() {
        guard fd >= 0 else { return }
        tcflush(fd, TCIFLUSH)
        try? readAvailable()
        pending = LineBuffer()
    }

    // MARK: Internals

    private func readAvailable() throws(ProgrammerError) {
        var buffer = [UInt8](repeating: 0, count: 512)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                pending.append(buffer[..<count])
                continue
            }
            if count == 0 { throw .disconnected } // EOF: the device went away
            if errno == EAGAIN || errno == EINTR { return }
            throw errno == ENXIO ? .disconnected : lastError("read from the programmer")
        }
    }

    /// Returns false on timeout.
    private func waitForInput(timeout: Duration) throws(ProgrammerError) -> Bool {
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let result = poll(&descriptor, 1, Self.milliseconds(timeout))
        if result < 0 { return errno == EINTR ? true : false }
        if result == 0 { return false }
        if descriptor.revents & Int16(POLLHUP | POLLNVAL) != 0 { throw .disconnected }
        return true
    }

    private func waitFor(_ event: Int32, timeout: Duration, what: String) throws(ProgrammerError) {
        var descriptor = pollfd(fd: fd, events: Int16(event), revents: 0)
        let result = poll(&descriptor, 1, Self.milliseconds(timeout))
        if result == 0 { throw .timeout(waitingFor: what) }
        if result > 0, descriptor.revents & Int16(POLLHUP | POLLNVAL) != 0 { throw .disconnected }
    }

    private func lastError(_ action: String) -> ProgrammerError {
        .io("Couldn't \(action): \(String(cString: strerror(errno))).")
    }

    private static func milliseconds(_ duration: Duration) -> Int32 {
        let (seconds, attoseconds) = duration.components
        return Int32(clamping: max(1, seconds * 1000 + attoseconds / 1_000_000_000_000_000))
    }
}

/// Bytes received but not yet returned as lines. The firmware ends replies with CR LF; CR and LF are
/// treated alike and blank lines are skipped.
nonisolated struct LineBuffer {
    private var bytes: [UInt8] = []

    mutating func append(_ newBytes: some Sequence<UInt8>) {
        bytes += newBytes
    }

    /// Pulls out the next non-empty line, or nil if no complete line has arrived.
    mutating func takeLine() -> String? {
        while let end = bytes.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let line = bytes[..<end]
            bytes.removeSubrange(...end)
            if !line.isEmpty { return String(decoding: line, as: UTF8.self) }
        }
        return nil
    }
}
