import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import KeyboardCore

struct CodexActivityServiceTests {
    @Test(arguments: [false, true])
    func completionAcrossMultipleChunksHasPriorityOverOlderEvents(firstRecord: Bool) async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = home.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let started = #"{"type":"event_msg","payload":{"type":"task_started","started_at":1000}}"#
        let padding = String(repeating: "x", count: 200_000)
        let completed = #"{"type":"event_msg","payload":{"type":"task_complete","text":"\#(padding)","completed_at":1001}}"#
        let prefix = firstRecord ? "" : started + "\n"
        let rollout = prefix + completed + "\n" + #"{"type":"event_msg","payload":{"type":"task_started""#
        try Data(rollout.utf8).write(to: sessions.appendingPathComponent("large.jsonl"))

        let status = await CodexActivityService(homeDirectory: home).runtimeStatus()
        #expect(status.activeTaskCount == 0)
        #expect(status.lastCompletedAt == 1001)
    }

    // A completion written in pieces must replace the cached started status.
    @Test
    func splitCompletionAcrossPollsUpdatesLifecycleCache() async throws {
        let fileManager = FileManager.default
        let home = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = home.appendingPathComponent(".codex/sessions")
        try fileManager.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: home) }
        let rollout = sessions.appendingPathComponent("split.jsonl")
        let now = Date(timeIntervalSince1970: 2000)
        let modifiedAt = Date(timeIntervalSince1970: 1998)
        let started = #"{"type":"event_msg","payload":{"type":"task_started","started_at":1000}}"# + "\n"
        try Data(started.utf8).write(to: rollout)
        try fileManager.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: rollout.path)

        let handle = try FileHandle(forWritingTo: rollout)
        defer { try? handle.close() }
        try handle.seekToEnd()
        let service = CodexActivityService(homeDirectory: home)
        let before = await service.runtimeStatus(now: now)
        #expect(before.activeTaskCount == 1)
        #expect(before.lastCompletedAt == nil)

        // Size growth on the same file must be read even with the old mtime.
        try handle.write(contentsOf: Data(#"{"type":"event_msg","payload":{"type":"task_complete","completed_"#.utf8))
        try fileManager.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: rollout.path)
        #expect(await service.runtimeStatus(now: now) == before)
        try handle.write(contentsOf: Data(#"at":1001}}"#.utf8))
        try fileManager.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: rollout.path)
        let after = await service.runtimeStatus(now: now)
        #expect(after.activeTaskCount == 0)
        #expect(after.lastCompletedAt == 1001)
    }

    // Appends must keep an older status until a newer event lands, and a longer
    // rewrite of the same file must not be mistaken for an append.
    @Test
    func appendsKeepStatusAndInPlaceRewriteReplacesIt() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = home.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let rollout = sessions.appendingPathComponent("long.jsonl")
        let output = #"{"type":"response_item","payload":{"type":"message"}}"# + "\n"
        let started = #"{"type":"event_msg","payload":{"type":"task_started","started_at":1000}}"# + "\n"
        let completed = #"{"type":"event_msg","payload":{"type":"task_complete","completed_at":1001}}"# + "\n"
        try Data((started + String(repeating: output, count: 3000)).utf8).write(to: rollout)

        let handle = try FileHandle(forUpdating: rollout)
        defer { try? handle.close() }
        try handle.seekToEnd()
        let service = CodexActivityService(homeDirectory: home)
        #expect(await service.runtimeStatus().activeTaskCount == 1)
        for _ in 0 ..< 2 {
            try handle.write(contentsOf: Data(output.utf8))
            #expect(await service.runtimeStatus().activeTaskCount == 1)
        }
        try handle.write(contentsOf: Data((completed + output).utf8))
        #expect(await service.runtimeStatus() == CodexRuntimeStatus(lastCompletedAt: 1001))

        let interrupted = #"{"type":"event_msg","payload":{"type":"turn_aborted","completed_at":1002}}"# + "\n"
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data((interrupted + String(repeating: output + "\n", count: 4000)).utf8))
        #expect(await service.runtimeStatus() == CodexRuntimeStatus(lastInterruptedAt: 1002))
    }

    // An event without its newline counts, but only until the line proves invalid.
    @Test
    func unterminatedEventIsNotKeptAfterItsLineChanges() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = home.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let rollout = sessions.appendingPathComponent("tail.jsonl")
        let started = #"{"type":"event_msg","payload":{"type":"task_started","started_at":1000}}"# + "\n"
        let completed = #"{"type":"event_msg","payload":{"type":"task_complete","completed_at":1001}}"#
        try Data((started + completed).utf8).write(to: rollout)
        let service = CodexActivityService(homeDirectory: home)
        #expect(await service.runtimeStatus() == CodexRuntimeStatus(lastCompletedAt: 1001))

        let handle = try FileHandle(forWritingTo: rollout)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("garbage\n".utf8))
        #expect(await service.runtimeStatus() == CodexRuntimeStatus(activeTaskCount: 1))
    }

    // Real sqlite3, fixture-only database: exercise output larger than pipe capacity
    // and the empty-result convention without using any local Codex database.
    @Test
    func recentReadsLargeSummariesAndEmptyDatabase() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = home.appendingPathComponent(".codex/sqlite")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let service = CodexActivityService(homeDirectory: home)
        let sql = directory.appendingPathComponent("fixture.sql")
        let databaseURL = await service.databaseURL
        func apply(_ statement: String) throws {
            try Data(statement.utf8).write(to: sql)
            let input = try FileHandle(forReadingFrom: sql)
            defer { try? input.close() }
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/sqlite3")
            process.arguments = [databaseURL.path]
            process.standardInput = input
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
        }
        try apply("CREATE TABLE thread_turn_summaries(thread_id TEXT, summary TEXT, compact_summary TEXT, updated_at INTEGER);")
        #expect(try await service.recent().isEmpty)
        let summary = String(repeating: "x", count: 1_048_576)
        try apply("INSERT INTO thread_turn_summaries VALUES ('fixture', '\(summary)', NULL, 1000);")
        let activities = try await service.recent()
        #expect(activities.count == 1)
        #expect(activities.first?.threadID == "fixture")
        #expect(activities.first?.summary == summary)
        #expect(activities.first?.updatedAt == 1000)
    }

    @Test
    func sameSizeRolloutReplacementInvalidatesLifecycleCache() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = home.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let rollout = sessions.appendingPathComponent("synthetic.jsonl")
        let started = "{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\",\"started_at\":1000}}"
        let completed = "{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\",\"completed_at\":1001}}"
        let service = CodexActivityService(homeDirectory: home)
        let now = Date(timeIntervalSince1970: 2000)

        try Data(started.padding(toLength: 256, withPad: " ", startingAt: 0).utf8).write(to: rollout)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1998)], ofItemAtPath: rollout.path
        )
        let before = await service.runtimeStatus(now: now)
        #expect(before.activeTaskCount == 1)
        #expect(before.lastCompletedAt == nil)

        try Data(completed.padding(toLength: 256, withPad: " ", startingAt: 0).utf8).write(to: rollout)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1999)], ofItemAtPath: rollout.path
        )
        let after = await service.runtimeStatus(now: now)
        #expect(after.activeTaskCount == 0)
        #expect(after.lastCompletedAt == 1001)
    }

    @Test
    func sameSizeAtomicRolloutReplacementInvalidatesLifecycleCache() async throws {
        try await expectAtomicReplacementInvalidatesLifecycleCache(replacementSize: 256)
    }

    @Test
    func largerAtomicRolloutReplacementInvalidatesLifecycleCache() async throws {
        try await expectAtomicReplacementInvalidatesLifecycleCache(replacementSize: 512)
    }

    private func expectAtomicReplacementInvalidatesLifecycleCache(replacementSize: Int) async throws {
        let fileManager = FileManager.default
        let home = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = home.appendingPathComponent(".codex/sessions")
        try fileManager.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: home) }

        let rollout = sessions.appendingPathComponent("synthetic.jsonl")
        let replacement = sessions.appendingPathComponent("replacement.tmp")
        let started = "{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\",\"started_at\":1000}}\n"
        let completed = "{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\",\"completed_at\":1001}}\n"
        let modifiedAt = Date(timeIntervalSince1970: 1998)
        let now = Date(timeIntervalSince1970: 2000)
        let service = CodexActivityService(homeDirectory: home)

        try Data(started.padding(toLength: 256, withPad: " ", startingAt: 0).utf8).write(to: rollout)
        try fileManager.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: rollout.path)
        let originalAttributes = try fileManager.attributesOfItem(atPath: rollout.path)
        let before = await service.runtimeStatus(now: now)
        #expect(before.activeTaskCount == 1)
        #expect(before.lastCompletedAt == nil)

        // The completion precedes the old 256-byte append offset in both cases.
        try #require(completed.utf8.count < 256)
        try Data(completed.padding(toLength: replacementSize, withPad: " ", startingAt: 0).utf8)
            .write(to: replacement)
        try fileManager.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: replacement.path)
        try #require(rename(replacement.path, rollout.path) == 0)
        let replacementAttributes = try fileManager.attributesOfItem(atPath: rollout.path)
        try #require(originalAttributes[.systemFileNumber] as? NSNumber != replacementAttributes[.systemFileNumber] as? NSNumber)
        try #require(originalAttributes[.modificationDate] as? Date == replacementAttributes[.modificationDate] as? Date)
        try #require(replacementAttributes[.size] as? NSNumber == NSNumber(value: replacementSize))

        let after = await service.runtimeStatus(now: now)
        #expect(after.activeTaskCount == 0)
        #expect(after.lastCompletedAt == 1001)
        #expect(await service.runtimeStatus(now: now) == after)
    }
}
