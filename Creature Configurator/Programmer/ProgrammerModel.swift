import Foundation
import Observation

/// The programmer as the UI sees it: which ports exist, which one is selected, and how the
/// current or last programming run went.
@Observable
final class ProgrammerModel {

    enum Phase: Equatable {
        case idle
        case running(ProgrammingStep)
        case succeeded(productName: String, byteCount: Int, at: Date)
        case failed(ProgrammerError, during: ProgrammingStep?)
    }

    private(set) var devices: [SerialDevice] = []
    var selectedPath: String? {
        didSet { UserDefaults.standard.set(selectedPath, forKey: Self.selectedPathKey) }
    }
    private(set) var phase: Phase = .idle
    private(set) var info: ProgrammerInfo?
    private(set) var infoError: ProgrammerError?
    private(set) var isIdentifying = false
    private(set) var log: [ProgrammerLogEntry] = []

    var selectedDevice: SerialDevice? { devices.first { $0.path == selectedPath } }

    var isRunning: Bool {
        if case .running = phase { true } else { false }
    }

    var isBusy: Bool { isRunning || isIdentifying }

    private let service = ProgrammerService()
    private var programTask: Task<Void, Never>?
    private var identifiedPath: String?
    private static let selectedPathKey = "programmerSerialPort"
    private static let maxLogEntries = 500

    init() {
        selectedPath = UserDefaults.standard.string(forKey: Self.selectedPathKey)
    }

    // MARK: Ports

    /// Watches for programmers being plugged in and unplugged until the calling task is cancelled.
    func monitorDevices() async {
        while !Task.isCancelled {
            await refreshDevices()
            try? await Task.sleep(for: .seconds(1.5))
        }
    }

    func refreshDevices() async {
        let found = SerialPortDiscovery.scan()
        if found != devices { devices = found }

        if selectedDevice == nil, let programmer = devices.first(where: \.isProgrammer) {
            selectedPath = programmer.path
        }
        if selectedDevice == nil {
            identifiedPath = nil
            info = nil
            infoError = nil
        } else if selectedPath != identifiedPath, !isBusy {
            await identify()
        }
    }

    func select(_ path: String?) {
        selectedPath = path
        identifiedPath = nil
        info = nil
        infoError = nil
        Task { await refreshDevices() }
    }

    // MARK: Talking to the programmer

    func identify() async {
        guard let path = selectedPath, !isBusy else { return }
        isIdentifying = true
        defer { isIdentifying = false }
        identifiedPath = path

        do {
            info = try await withEventStream { events async throws(ProgrammerError) in
                try await service.identify(path: path, events: events)
            }
            infoError = nil
        } catch {
            info = nil
            infoError = error
        }
    }

    /// Encodes `config`, then loads, burns and verifies it.
    func program(_ config: CreatureConfig) {
        guard !isBusy else { return }

        let image: [UInt8]
        do {
            image = try EEPROMImage.encode(config)
        } catch {
            phase = .failed(.invalidImage(error.localizedDescription), during: nil)
            return
        }
        guard let path = selectedPath, selectedDevice != nil else {
            phase = .failed(.noProgrammerSelected, during: nil)
            return
        }

        log.removeAll()
        phase = .running(.connecting)
        programTask = Task {
            do throws(ProgrammerError) {
                info = try await withEventStream { events async throws(ProgrammerError) in
                    try await service.program(image, path: path, events: events)
                }
                infoError = nil
                identifiedPath = path
                phase = .succeeded(productName: config.productName, byteCount: image.count, at: .now)
            } catch {
                if case .running(let step) = phase {
                    phase = .failed(error, during: step)
                } else {
                    phase = .failed(error, during: nil)
                }
            }
        }
    }

    func cancel() {
        programTask?.cancel()
    }

    func clearLog() {
        log.removeAll()
    }

    // MARK: Events

    /// Runs `body`, applying the events it sends to this model in order on the main actor.
    private func withEventStream<T: Sendable>(
        _ body: (@escaping @Sendable (ProgrammerService.Event) -> Void) async throws(ProgrammerError) -> T
    ) async throws(ProgrammerError) -> T {
        let (stream, continuation) = AsyncStream.makeStream(of: ProgrammerService.Event.self)
        let consumer = Task {
            for await event in stream { apply(event) }
        }
        defer { continuation.finish() }

        let result: Result<T, ProgrammerError>
        do {
            result = .success(try await body { continuation.yield($0) })
        } catch {
            result = .failure(error)
        }
        continuation.finish()
        await consumer.value
        return try result.get()
    }

    private func apply(_ event: ProgrammerService.Event) {
        switch event {
        case .step(let step):
            if isRunning { phase = .running(step) }
        case .log(let entry):
            log.append(entry)
            if log.count > Self.maxLogEntries { log.removeFirst(log.count - Self.maxLogEntries) }
        }
    }
}
