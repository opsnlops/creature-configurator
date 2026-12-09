import Dispatch
import Foundation
import os

/// Runs programmer sessions. Serial I/O blocks, so this actor runs on its own dispatch queue
/// instead of the shared concurrency pool, and only one session can touch the hardware at a time.
actor ProgrammerService {

    enum Event: Sendable {
        case step(ProgrammingStep)
        case readProgress(known: Int, length: Int)
        case log(ProgrammerLogEntry)
    }

    private let queue = DispatchSerialQueue(label: "engineering.creature.configurator.programmer", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let logger = Logger(subsystem: "creature.engineering.CreatureConfigurator", category: "Programmer")

    /// Opens the port, asks the programmer who it is, and closes the port again.
    func identify(path: String, events: @escaping @Sendable (Event) -> Void) throws(ProgrammerError) -> ProgrammerInfo {
        try withClient(path: path, events: events) { client throws(ProgrammerError) in
            try client.connect()
        }
    }

    /// Loads, burns and verifies `image` in one session.
    func program(_ image: [UInt8], path: String,
                 events: @escaping @Sendable (Event) -> Void) throws(ProgrammerError) -> ProgrammerInfo {
        try withClient(path: path, events: events) { client throws(ProgrammerError) in
            events(.step(.connecting))
            let info = try client.connect()
            try client.program(image) { events(.step($0)) }
            return info
        }
    }

    /// Reads the configuration image off the chip. Read-only: it never sends `B`.
    func readImage(path: String,
                   events: @escaping @Sendable (Event) -> Void) throws(ProgrammerError) -> (ProgrammerInfo, [UInt8]) {
        try withClient(path: path, events: events) { client throws(ProgrammerError) in
            let info = try client.connect()
            let bytes = try client.readImage { known, length in
                events(.readProgress(known: known, length: length))
            }
            return (info, bytes)
        }
    }

    private func withClient<T>(path: String, events: @escaping @Sendable (Event) -> Void,
                               _ body: (ProgrammerClient) throws(ProgrammerError) -> T) throws(ProgrammerError) -> T {
        let logger = logger
        logger.info("Opening \(path, privacy: .public)")
        let port = try SerialPort(path: path)
        defer {
            port.close()
            logger.info("Closed \(path, privacy: .public)")
        }
        let client = ProgrammerClient(transport: port) { entry in
            logger.debug("\(String(describing: entry.kind), privacy: .public): \(entry.text, privacy: .public)")
            events(.log(entry))
        }
        do {
            return try body(client)
        } catch {
            logger.error("Programmer session failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }
}
