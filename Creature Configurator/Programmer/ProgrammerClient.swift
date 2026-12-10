import Foundation

/// What `I` returns: `{"version": "…", "free_heap": …, "uptime": …}`.
nonisolated struct ProgrammerInfo: Codable, Hashable, Sendable {
    let version: String
    let freeHeap: UInt32
    /// Milliseconds since the programmer booted.
    let uptime: UInt64

    enum CodingKeys: String, CodingKey {
        case version
        case freeHeap = "free_heap"
        case uptime
    }
}

nonisolated struct ProgrammerLogEntry: Identifiable, Hashable, Sendable {
    enum Kind: Sendable { case sent, received, note }

    let id = UUID()
    let date = Date()
    let kind: Kind
    let text: String
}

/// Speaks the I2C EEPROM programmer's shell protocol (creature-controller `firmware/src/programmer/shell.c`).
///
/// The firmware's rules that matter here:
/// - Commands end at CR *or* LF. Send only LF: after `L<n>` switches to loading, the firmware takes every
///   byte that follows as image data, so a CR LF ending makes the LF the image's first byte.
/// - ESC (0x1B) clears the request buffer **and wipes the loaded image**, but leaves its size alone.
///   Sending ESC between `L` and `B` burns that many zero bytes, and `V` then "verifies" the zeros.
///   This client sends ESC only before `L`.
/// - While loading, ESC and commands are taken as data too. A load that never finished leaves the
///   programmer deaf until it gets the rest of the bytes, so `connect()` feeds it filler until it says OK.
/// - Replies are single lines: `GO_AHEAD`, `OK…`, `ERR …`, or JSON for `I`. Anything else (a future
///   ready banner, say) is logged and skipped.
nonisolated struct ProgrammerClient {

    let transport: any SerialTransport
    var log: @Sendable (ProgrammerLogEntry) -> Void = { _ in }

    /// How long to wait after opening the port for the firmware to notice DTR and start its shell
    /// (it polls every 100 ms, and clears its buffers when it does).
    var settleTime: Duration = .milliseconds(300)
    var replyTimeout: Duration = .seconds(2)
    var sleep: @Sendable (Duration) -> Void = { duration in
        let (seconds, attoseconds) = duration.components
        Thread.sleep(forTimeInterval: Double(seconds) + Double(attoseconds) / 1e18)
    }

    private static let escape: UInt8 = 0x1B

    // MARK: Session

    /// Gets the programmer to a clean, idle state and returns what it says about itself.
    @discardableResult
    func connect() throws(ProgrammerError) -> ProgrammerInfo {
        sleep(settleTime)
        transport.discardInput()

        if let info = try resetAndIdentify() { return info }

        // No answer: most likely a load that never finished. Feed it filler until it takes the
        // last byte it was waiting for and says OK; after that, extra ESCs are harmless.
        note("No reply; checking for an unfinished load")
        if try flushUnfinishedLoad(), let info = try resetAndIdentify() { return info }
        throw .notResponding
    }

    /// Loads, burns and verifies `image`, reporting each step as it starts.
    func program(_ image: [UInt8], onStep: (ProgrammingStep) -> Void = { _ in }) throws(ProgrammerError) {
        try checkCancellation()
        guard !image.isEmpty else { throw .invalidImage("The image is empty.") }
        guard image.count <= EEPROMLayout.maxImageSize else {
            throw .invalidImage("The image is \(image.count) bytes; the most is \(EEPROMLayout.maxImageSize).")
        }
        onStep(.loading)
        try load(image)
        try checkCancellation()
        onStep(.burning)
        try burn(byteCount: image.count)
        onStep(.verifying)
        try verify(byteCount: image.count)
    }

    // MARK: Commands

    func load(_ image: [UInt8]) throws(ProgrammerError) {
        // A clean slate first. Never after this point: ESC would wipe the image we're about to send.
        try send([Self.escape], describedAs: "<ESC>")
        try sendCommand("L\(image.count)")
        let goAhead = try awaitReply(to: "L\(image.count)", timeout: replyTimeout)
        guard goAhead == "GO_AHEAD" else { throw .unexpectedReply(goAhead) }

        for start in stride(from: 0, to: image.count, by: 64) {
            try transport.write(Array(image[start..<min(start + 64, image.count)]))
        }
        log(.init(kind: .sent, text: "<\(image.count) bytes of image data>"))

        let done = try awaitReply(to: "the image data", timeout: replyTimeout)
        guard done.hasPrefix("OK") else { throw .unexpectedReply(done) }
    }

    func burn(byteCount: Int) throws(ProgrammerError) {
        try sendCommand("B")
        let reply = try awaitReply(to: "B", timeout: writeTimeout(byteCount))
        guard reply.hasPrefix("OK") else { throw .unexpectedReply(reply) }
    }

    func verify(byteCount: Int) throws(ProgrammerError) {
        try sendCommand("V")
        let reply: String
        do {
            reply = try awaitReply(to: "V", timeout: writeTimeout(byteCount))
        } catch {
            if case .rejected(_, let message) = error { throw .verifyFailed(message) }
            throw error
        }
        guard reply.hasPrefix("OK") else { throw .unexpectedReply(reply) }
    }

    // MARK: Reading the chip

    /// Reads the configuration image off the chip without writing to it.
    ///
    /// Uses the programmer's `D` (dump) command when it has one, reading the image in short ranges and
    /// following its length bytes to know when to stop. Firmware without `D` answers
    /// `ERR Unknown command`, and then this falls back to `readImageByVerifying`.
    ///
    /// `onProgress` gets the number of bytes read so far and how many the read is heading for.
    func readImage(onProgress: (_ known: Int, _ length: Int) -> Void = { _, _ in }) throws(ProgrammerError) -> [UInt8] {
        if let bytes = try readImageByDumping(onProgress: onProgress) {
            note("Read \(bytes.count) bytes from the chip")
            return bytes
        }
        note("This programmer has no D command; reading with V instead (update its firmware for faster reads)")
        return try readImageByVerifying(onProgress: onProgress)
    }

    /// How much to dump at a time. A whole config usually fits in the first range.
    static let dumpChunkSize = 256

    /// Returns nil if the programmer doesn't know `D`.
    private func readImageByDumping(onProgress: (Int, Int) -> Void) throws(ProgrammerError) -> [UInt8]? {
        var bytes: [UInt8] = []
        var target = Self.dumpChunkSize

        while true {
            onProgress(bytes.count, target)
            try checkCancellation()
            guard let chunk = try dump(start: bytes.count, length: target - bytes.count) else {
                guard bytes.isEmpty else { throw .unexpectedReply("D stopped working partway through the read") }
                return nil
            }
            bytes += chunk

            switch EEPROMImage.extent(of: bytes) {
            case .needs(let count):
                target = min(max(count, bytes.count + Self.dumpChunkSize), EEPROMLayout.maxImageSize)
            case .complete(let length):
                onProgress(length, length)
                return Array(bytes.prefix(length))
            case .notAnImage:
                onProgress(EEPROMLayout.headerSize, EEPROMLayout.headerSize)
                return Array(bytes.prefix(EEPROMLayout.headerSize))
            }
        }
    }

    /// Sends `D<start>,<length>` and collects the bytes. Returns nil if the programmer doesn't know `D`.
    ///
    /// The reply is a `DUMP 0x0000 <length>` line, hex lines of 32 bytes (`0x0000: 48 4F 50 …`), then
    /// `OK Dumped <length> bytes`, or an `ERR …` line in place of the OK.
    func dump(start: Int, length: Int) throws(ProgrammerError) -> [UInt8]? {
        let command = "D\(start),\(length)"
        try sendCommand(command)

        var bytes: [UInt8] = []
        var sawHeader = false
        while true {
            // Each line arrives within a few milliseconds; the timeout is per line, not per dump.
            guard let line = try transport.readLine(timeout: replyTimeout) else {
                throw .timeout(waitingFor: "the rest of the dump (\(bytes.count) of \(length) bytes)")
            }
            log(.init(kind: .received, text: line))

            if line.hasPrefix("ERR") {
                let message = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if message.hasPrefix("Unknown command") { return nil }
                throw .rejected(command: command, message: message)
            }
            switch Self.parseDumpLine(line) {
            case .header(let headerStart, let headerLength):
                guard headerStart == start, headerLength == length else {
                    throw .unexpectedReply(line)
                }
                sawHeader = true
            case .data(let address, let data):
                guard sawHeader, address == start + bytes.count else { throw .unexpectedReply(line) }
                bytes += data
            case .other where line.hasPrefix("OK"):
                guard sawHeader, bytes.count == length else {
                    throw .unexpectedReply("\(line) after \(bytes.count) of \(length) bytes")
                }
                return bytes
            case .other:
                continue // a banner or stray line
            }
        }
    }

    enum DumpLine: Equatable {
        case header(start: Int, length: Int)
        case data(address: Int, bytes: [UInt8])
        case other
    }

    /// Parses one line of `D` output (`shell.c` `dump_eeprom()`).
    static func parseDumpLine(_ line: String) -> DumpLine {
        if let match = line.wholeMatch(of: /DUMP 0x([0-9A-Fa-f]+) (\d+)/),
           let start = Int(match.1, radix: 16), let length = Int(match.2) {
            return .header(start: start, length: length)
        }
        if let match = line.wholeMatch(of: /0x([0-9A-Fa-f]+):((?: [0-9A-Fa-f]{2})+)/),
           let address = Int(match.1, radix: 16) {
            let bytes = match.2.split(separator: " ").compactMap { UInt8($0, radix: 16) }
            return .data(address: address, bytes: bytes)
        }
        return .other
    }

    /// Reads the image with `V`, for firmware without `D`.
    ///
    /// `V` compares the loaded buffer with the chip and reports the first byte that differs,
    /// *including the chip's value*. So this loads a guess, runs `V`, fixes the byte it names, and
    /// repeats until `V` says OK. Every byte before the reported one is known to match, so each round
    /// settles at least one byte, and guesses of 0xFF (erased) come free. Roughly one round trip per
    /// byte, so about a second for a typical config.
    func readImageByVerifying(onProgress: (_ known: Int, _ length: Int) -> Void = { _, _ in }) throws(ProgrammerError) -> [UInt8] {
        var bytes = [UInt8](repeating: 0xFF, count: EEPROMLayout.headerSize)
        var known = 0

        while true {
            onProgress(known, bytes.count)
            try checkCancellation()

            if let (index, actual) = try firstDifference(from: bytes) {
                guard index >= known, index < bytes.count, bytes[index] != actual else {
                    throw .unexpectedReply("V reported byte \(index) as 0x\(String(format: "%02X", actual)), "
                                           + "which doesn't move the read forward")
                }
                bytes[index] = actual
                known = index + 1 // everything before it matched, and now this one does too
                continue
            }

            known = bytes.count
            switch EEPROMImage.extent(of: bytes) {
            case .needs(let count):
                bytes += [UInt8](repeating: 0xFF, count: count - bytes.count)
            case .complete(let length):
                onProgress(length, length)
                return Array(bytes.prefix(length))
            case .notAnImage:
                onProgress(bytes.count, bytes.count)
                return bytes
            }
        }
    }

    /// Loads `guess` and runs `V`. Returns nil if the chip matches it, or the first byte that
    /// doesn't and the chip's value there.
    private func firstDifference(from guess: [UInt8]) throws(ProgrammerError) -> (index: Int, actual: UInt8)? {
        try load(guess)
        try sendCommand("V")
        do throws(ProgrammerError) {
            let reply = try awaitReply(to: "V", timeout: writeTimeout(guess.count))
            guard reply.hasPrefix("OK") else { throw .unexpectedReply(reply) }
            return nil
        } catch {
            guard case .rejected(_, let message) = error else { throw error }
            guard let mismatch = Self.parseMismatch(message) else { throw .verifyFailed(message) }
            return mismatch
        }
    }

    /// Parses `Mismatch at byte 7: expected 0x01, got 0xFF` (from `verify_eeprom_data()`).
    static func parseMismatch(_ message: String) -> (index: Int, actual: UInt8)? {
        let pattern = /Mismatch at byte (\d+): expected 0x[0-9A-Fa-f]{2}, got 0x([0-9A-Fa-f]{2})/
        guard let match = message.firstMatch(of: pattern),
              let index = Int(match.1),
              let actual = UInt8(match.2, radix: 16) else { return nil }
        return (index, actual)
    }

    // MARK: Internals

    private func resetAndIdentify() throws(ProgrammerError) -> ProgrammerInfo? {
        try send([Self.escape], describedAs: "<ESC>")
        sleep(.milliseconds(20))
        try sendCommand("I")

        let deadline = ContinuousClock.now + replyTimeout
        while case let remaining = deadline - .now, remaining > .zero {
            guard let line = try transport.readLine(timeout: remaining) else { break }
            log(.init(kind: .received, text: line))
            if line.hasPrefix("{"),
               let info = try? JSONDecoder().decode(ProgrammerInfo.self, from: Data(line.utf8)) {
                return info
            }
        }
        return nil
    }

    /// Returns true if the programmer finished a stale load.
    private func flushUnfinishedLoad() throws(ProgrammerError) -> Bool {
        let filler = [UInt8](repeating: Self.escape, count: 512)
        var sent = 0
        while sent < EEPROMLayout.eepromSize {
            try transport.write(filler)
            sent += filler.count
            while let line = try transport.readLine(timeout: .milliseconds(30)) {
                log(.init(kind: .received, text: line))
                if line.hasPrefix("OK") {
                    note("Finished a stale load after \(sent) filler bytes")
                    sleep(.milliseconds(50))
                    transport.discardInput()
                    return true
                }
            }
        }
        return false
    }

    private func sendCommand(_ command: String) throws(ProgrammerError) {
        try send(Array((command + "\n").utf8), describedAs: command)
    }

    private func send(_ bytes: [UInt8], describedAs description: String) throws(ProgrammerError) {
        try checkCancellation()
        log(.init(kind: .sent, text: description))
        try transport.write(bytes)
    }

    /// Waits for `OK…`, `GO_AHEAD` or `ERR …`, skipping anything else. `ERR` throws.
    private func awaitReply(to command: String, timeout: Duration) throws(ProgrammerError) -> String {
        let deadline = ContinuousClock.now + timeout
        while case let remaining = deadline - .now, remaining > .zero {
            guard let line = try transport.readLine(timeout: remaining) else { break }
            log(.init(kind: .received, text: line))
            if line.hasPrefix("ERR") {
                throw .rejected(command: command, message: String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces))
            }
            if line.hasPrefix("OK") || line == "GO_AHEAD" { return line }
        }
        throw .timeout(waitingFor: "a reply to \(command)")
    }

    /// The firmware writes 64-byte pages with a 15 ms pause after each, and reads back at 100 kHz.
    private func writeTimeout(_ byteCount: Int) -> Duration {
        replyTimeout + .milliseconds(((byteCount + 63) / 64) * 25)
    }

    private func checkCancellation() throws(ProgrammerError) {
        if Task.isCancelled { throw .cancelled }
    }

    private func note(_ text: String) {
        log(.init(kind: .note, text: text))
    }
}

nonisolated enum ProgrammingStep: Int, CaseIterable, Sendable, Comparable {
    case connecting, loading, burning, verifying

    var title: String {
        switch self {
        case .connecting: "Connect"
        case .loading: "Load"
        case .burning: "Burn"
        case .verifying: "Verify"
        }
    }

    var systemImage: String {
        switch self {
        case .connecting: "cable.connector"
        case .loading: "arrow.down.doc"
        case .burning: "flame"
        case .verifying: "checkmark.seal"
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}
