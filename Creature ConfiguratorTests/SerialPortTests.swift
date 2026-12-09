import Testing
@testable import Creature_Configurator

// `SerialPort` itself is only tested against real hardware: the app sandbox, which the test host
// runs in, refuses to configure pseudo-terminals. Its line handling lives in `LineBuffer`.

@Suite("Serial port")
struct SerialPortTests {

    @Test func splitsCRLFAndBareLineEndings() {
        var buffer = LineBuffer()
        buffer.append(Array("GO_AHEAD\r\nOK\nERR one\rnext".utf8))
        #expect(buffer.takeLine() == "GO_AHEAD")
        #expect(buffer.takeLine() == "OK")
        #expect(buffer.takeLine() == "ERR one")
        #expect(buffer.takeLine() == nil) // "next" has no ending yet
    }

    @Test func joinsALineSplitAcrossReads() {
        var buffer = LineBuffer()
        buffer.append(Array("ERR Mismatch at by".utf8))
        #expect(buffer.takeLine() == nil)
        buffer.append(Array("te 3: expected 0x01, got 0xFF\r\n".utf8))
        #expect(buffer.takeLine() == "ERR Mismatch at byte 3: expected 0x01, got 0xFF")
        #expect(buffer.takeLine() == nil)
    }

    @Test func skipsBlankLines() {
        var buffer = LineBuffer()
        buffer.append(Array("\r\n\r\n\nOK\r\n".utf8))
        #expect(buffer.takeLine() == "OK")
        #expect(buffer.takeLine() == nil)
    }

    @Test func keepsJSONIntact() {
        var buffer = LineBuffer()
        buffer.append(Array(#"{"version":"3.3.3","uptime":1234}"#.utf8) + [0x0D, 0x0A])
        #expect(buffer.takeLine() == #"{"version":"3.3.3","uptime":1234}"#)
    }

    @Test func reportsAPortThatIsntThere() {
        let path = "/dev/cu.no-such-programmer"
        #expect {
            _ = try SerialPort(path: path)
        } throws: { error in
            guard case .portUnavailable(let failedPath, _) = error as? ProgrammerError else { return false }
            return failedPath == path
        }
    }
}
