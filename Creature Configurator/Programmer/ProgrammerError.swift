import Foundation

nonisolated enum ProgrammerError: LocalizedError, Equatable, Sendable {
    case noProgrammerSelected
    case portBusy(path: String)
    case portUnavailable(path: String, reason: String)
    case disconnected
    case io(String)
    case notResponding
    case timeout(waitingFor: String)
    case rejected(command: String, message: String)
    case verifyFailed(String)
    case unexpectedReply(String)
    case invalidImage(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .noProgrammerSelected:
            "No programmer is selected."
        case .portBusy(let path):
            "\(path) is in use by another app."
        case .portUnavailable(let path, let reason):
            "Couldn't open \(path): \(reason)."
        case .disconnected:
            "The programmer was disconnected."
        case .io(let message):
            message
        case .notResponding:
            "The programmer isn't responding."
        case .timeout(let what):
            "Timed out waiting for \(what)."
        case .rejected(let command, let message):
            "The programmer rejected \(command): \(message)"
        case .verifyFailed(let message):
            "Verification failed: \(message)"
        case .unexpectedReply(let line):
            "The programmer sent something unexpected: \(line)"
        case .invalidImage(let message):
            message
        case .cancelled:
            "Cancelled."
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .portBusy:
            "Disconnect from it in Serial.app (or any other terminal) and try again."
        case .notResponding, .disconnected:
            "Unplug the programmer, plug it back in, and try again."
        case .verifyFailed:
            "Check the EEPROM is seated in the socket and try again."
        case .rejected(_, let message) where message.contains("I2C"):
            "Check the EEPROM is seated in the socket, the right way round, and try again."
        default:
            nil
        }
    }
}
