import Foundation
@testable import Creature_Configurator

/// A byte-for-byte model of the programmer firmware's shell (creature-controller
/// `firmware/src/programmer/shell.c`, `tud_cdc_rx_cb` and `handle_shell_command`), including its sharp
/// edges: ESC wipes the loaded image but keeps its size, and a load in progress swallows everything.
final class FirmwareSimulator: SerialTransport {

    enum State { case idle, filling, error }

    var state: State = .idle
    var eeprom = [UInt8](repeating: 0xFF, count: 32_768)
    var incoming = [UInt8](repeating: 0, count: 32 * 1024)
    var incomingIndex = 0
    var programSize = 0
    var request: [UInt8] = []

    /// Set to make the chip drop writes to this address, like a badly seated EEPROM.
    var stuckAddress: Int?
    /// Set to make the programmer ignore everything, like one that has crashed.
    var isDead = false
    /// Commands (by first letter) the programmer swallows without replying.
    var ignoredCommands: Set<Character> = []
    /// Unsolicited lines sent before every reply, like a ready banner or stray debug output.
    var chatter: [String] = []
    /// When set, `L` is refused with this message.
    var loadRejection: String?

    private(set) var sentCommands: [String] = []
    private(set) var rawWrites: [[UInt8]] = []
    private var replies: [String] = []

    // MARK: SerialTransport

    func write(_ bytes: [UInt8]) throws(ProgrammerError) {
        rawWrites.append(bytes)
        guard !isDead else { return }
        for byte in bytes { receive(byte) }
    }

    func readLine(timeout: Duration) throws(ProgrammerError) -> String? {
        replies.isEmpty ? nil : replies.removeFirst()
    }

    func discardInput() { replies.removeAll() }
    func close() {}

    // MARK: Firmware

    private func receive(_ byte: UInt8) {
        switch state {
        case .filling:
            guard incomingIndex < incoming.count - 1 else { state = .error; return }
            incoming[incomingIndex] = byte
            incomingIndex += 1
            if incomingIndex == programSize {
                state = .idle
                reply("OK")
            }
        case .idle:
            if byte == 0x1B {
                request.removeAll()
                resetIncoming()
            } else if byte == 0x0A || byte == 0x0D {
                guard !request.isEmpty else { return }
                let command = String(decoding: request, as: UTF8.self)
                request.removeAll()
                handle(command)
            } else if request.count < 63 {
                request.append(byte)
            } else {
                request.removeAll()
            }
        case .error:
            break
        }
    }

    private func reply(_ line: String) {
        replies += chatter
        replies.append(line)
    }

    private func resetIncoming() {
        incoming = [UInt8](repeating: 0, count: incoming.count)
        incomingIndex = 0
    }

    private func handle(_ command: String) {
        sentCommands.append(command)
        if let first = command.first, ignoredCommands.contains(first) { return }
        switch command.first {
        case "I":
            reply(#"{"version": "9.9.9", "free_heap": 123456, "uptime": 4242}"#)
        case "L":
            if let loadRejection {
                reply("ERR \(loadRejection)")
                return
            }
            guard let size = Int(command.dropFirst()), size > 0 else {
                reply("ERR Size is non-numeric")
                return
            }
            guard size <= incoming.count else {
                reply("ERR Size too large: \(size) (max is \(incoming.count))")
                return
            }
            programSize = size
            resetIncoming()
            state = .filling
            reply("GO_AHEAD")
        case "B":
            guard programSize > 0 else { reply("ERR No data to burn!"); return }
            guard programSize <= 32_768 - 256 else {
                reply("ERR Image would overwrite reserved hours region")
                return
            }
            for address in 0..<programSize where address != stuckAddress {
                eeprom[address] = incoming[address]
            }
            reply("OK")
        case "V":
            guard programSize > 0 else { reply("ERR No data to verify!"); return }
            for address in 0..<programSize where eeprom[address] != incoming[address] {
                reply(String(format: "ERR Mismatch at byte %d: expected 0x%02X, got 0x%02X",
                                      address, incoming[address], eeprom[address]))
                return
            }
            reply("OK Data verified successfully!")
        default:
            reply("ERR Unknown command: \(command) (use H for help)")
        }
    }
}
