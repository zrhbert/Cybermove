import CybermoveCore
import CybermoveUI
import Foundation
import Testing

/// Like the CoreMIDI tests, these talk to the real CoreMIDI server through
/// virtual sources, so they need no hardware but do need a macOS session.
@MainActor
@Suite(.serialized) struct MonitorControllerTests {
    private func makeController() -> MonitorController {
        let suite = "CybermoveUITests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return MonitorController(defaults: defaults)
    }

    /// Changing the source restarts the reader. The cancelled old task used
    /// to clear `isRunning` and `task` after the restart, so the controller
    /// looked stopped and the new task could never be cancelled again.
    @Test func changingSourceWhileRunningKeepsRunning() async throws {
        let controller = makeController()
        controller.source = .midi(id: 111_111)        // no such source
        controller.start()
        #expect(controller.isRunning)
        controller.source = .midi(id: 222_222)
        // Give the cancelled first task time to unwind.
        try await Task.sleep(for: .milliseconds(300))
        #expect(controller.isRunning)
        controller.stop()
    }

    /// Switching sources twice must leave only the last one connected; the
    /// leaked reader used to keep delivering data from the earlier source.
    @Test func onlyTheSelectedSourceDelivers() async throws {
        let a = try CoreMIDIVirtualSource(name: "Cybermove UITest A \(UUID().uuidString)")
        let b = try CoreMIDIVirtualSource(name: "Cybermove UITest B \(UUID().uuidString)")
        let controller = makeController()
        controller.source = .midi(id: a.uniqueID)
        controller.start()
        controller.source = .midi(id: b.uniqueID)
        try await Task.sleep(for: .milliseconds(300))
        controller.source = .midi(id: a.uniqueID)     // b must disconnect
        try await Task.sleep(for: .milliseconds(300))
        b.send(bytes: [0x9E, 0x60, 0x40])
        try await Task.sleep(for: .milliseconds(500))
        #expect(controller.engine.snapshot().bytesReceived == 0)
        controller.stop()
    }
}
