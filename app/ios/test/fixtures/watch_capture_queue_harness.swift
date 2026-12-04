import Foundation

@main
struct WatchCaptureQueueHarness {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let owner = String(repeating: "a", count: 64)
        let seed = WatchCaptureStore(root: root)
        for index in 0..<500 {
            var record = WatchCaptureRecord(owner: owner, destination: "idea", createdAt: Double(index))
            record.status = "saved"
            record.transcript = String(repeating: "fixture transcript ", count: 20)
            record.resultId = "fixture-result"
            try seed.save(record)
        }
        var reads = 0
        let store = WatchCaptureStore(root: root, cacheQueuedRecords: true, readRecordData: {
            reads += 1
            return try Data(contentsOf: $0)
        })
        for _ in 0..<20 {
            let queued = try store.queuedRecords()
            precondition(queued.isEmpty)
        }
        precondition(reads == 500, "An idle poll must not decode retained history again")
        print("cached: 20 idle polls, \(reads) record reads (one cold inventory)")
        reads = 0
        for _ in 0..<20 {
            // Exact old host selection, through the same production store.
            let queued = try store.records().filter { $0.status == "queued" }
            precondition(queued.isEmpty)
        }
        precondition(reads == 10_000)
        print("old host selection: 20 idle polls, \(reads) record reads")

        let source = root.appendingPathComponent("fixture-audio.m4a")
        let audio = Data([1, 2, 3, 4])
        try audio.write(to: source)
        var recording = WatchCaptureRecord(owner: owner, destination: "task", createdAt: 1000)
        recording.duration = 4
        try store.receive(source, metadata: recording.wire)
        var queued = try store.queuedRecords()
        precondition(queued.count == 1 && queued[0].id == recording.id, "New intake must invalidate empty")
        _ = try store.update(id: recording.id, owner: owner) {
            $0.transcript = "Retained task"
            $0.nextAttemptAt = 1234
        }
        queued = try store.queuedRecords()
        precondition(queued[0].transcript == "Retained task" && queued[0].nextAttemptAt == 1234)
        // No owner/time filter belongs in the cache: callers must reevaluate it.
        let otherOwner = String(repeating: "b", count: 64)
        var other = WatchCaptureRecord(owner: otherOwner, destination: "idea", createdAt: 1001)
        other.status = "queued"
        try store.save(other)
        queued = try store.queuedRecords()
        precondition(queued.map(\.id) == [other.id, recording.id])
        _ = try store.update(id: recording.id, owner: owner) { $0.status = "failed" }
        queued = try store.queuedRecords()
        precondition(queued.map(\.id) == [other.id])
        _ = try store.update(id: recording.id, owner: owner) {
            $0.status = "queued"
            $0.nextAttemptAt = 0
        }
        queued = try store.queuedRecords()
        precondition(queued.count == 2, "Manual retry must reenter the queue")
        _ = try store.update(id: recording.id, owner: owner) {
            $0.status = "saved"
            $0.resultId = "saved-task"
        }
        try store.receive(source, metadata: recording.wire)
        queued = try store.queuedRecords()
        precondition(queued.map(\.id) == [other.id], "Duplicate delivery must not overwrite saved")
        let retainedAudio = try Data(contentsOf: store.audioURL(recording.id))
        precondition(retainedAudio == audio)
        let disk = try WatchCaptureStore(root: root).records()
        precondition(disk.count == 502)
        precondition(disk.first(where: { $0.id == recording.id })?.transcript == "Retained task")
        let restarted = try WatchCaptureStore(root: root, cacheQueuedRecords: true).queuedRecords()
        precondition(restarted.map(\.id) == [other.id], "Cold restart must rebuild from durable metadata")

        // Default multi-instance readers deliberately do not opt into caching.
        let uncached = WatchCaptureStore(root: root)
        _ = try uncached.queuedRecords()
        other.status = "saved"
        try seed.save(other)
        let fresh = try uncached.queuedRecords()
        precondition(fresh.isEmpty)

        // A failed write invalidates the cache, and an unreadable cold inventory
        // remains an error rather than silently authorizing an empty inbox.
        let bad = WatchCaptureRecord(id: "../invalid", owner: owner, destination: "task", createdAt: 0)
        do { try store.save(bad); preconditionFailure("Invalid ID admitted") }
        catch WatchCaptureStoreError.invalidRecord { }
        let afterFailure = try store.queuedRecords()
        precondition(afterFailure.isEmpty)
        let broken = root.appendingPathComponent("broken.json")
        try Data([0]).write(to: broken)
        let cold = WatchCaptureStore(root: root, cacheQueuedRecords: true)
        for _ in 0..<2 {
            do { _ = try cold.queuedRecords(); preconditionFailure("Corrupt inventory silently cached") }
            catch { }
        }
        print("ok: intake, retry, owner/time fields, receipt, restart, durability, failure")
    }
}
