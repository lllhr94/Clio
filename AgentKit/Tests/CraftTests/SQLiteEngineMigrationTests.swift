import Craft
import Foundation
import XCTest

final class SQLiteEngineMigrationTests: XCTestCase {
    func testOpenHandleSupportsInMemoryAndFileBackedWithIdempotentMigrations() throws {
        let mem = try SQLiteConnection.openHandle(path: ":memory:", create: true, applyPragmas: true)
        XCTAssertNotNil(mem.rawHandle)
        try mem.execute("CREATE TABLE t (id INTEGER PRIMARY KEY, val TEXT);")
        try mem.execute("INSERT INTO t (id, val) VALUES (1, 'ok');")
        let stmt = try mem.prepare("SELECT val FROM t WHERE id = 1;")
        defer { stmt.finalize() }
        XCTAssertTrue(try stmt.step())
        XCTAssertEqual(stmt.string(at: 0), "ok")
        mem.close()
        XCTAssertNil(mem.rawHandle)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clio-sqlite-mig-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("test.db")
        let conn = try SQLiteConnection.open(at: dbURL)
        var step1Runs = 0
        var step2Runs = 0
        let steps: [(version: Int32, apply: (SQLiteConnection) throws -> Void)] = [
            (1, { c in
                step1Runs += 1
                try c.execute("CREATE TABLE items (id TEXT PRIMARY KEY);")
            }),
            (2, { c in
                step2Runs += 1
                try c.execute("ALTER TABLE items ADD COLUMN note TEXT;")
            }),
        ]
        try conn.migrate(steps: steps)
        try conn.migrate(steps: steps)
        XCTAssertEqual(step1Runs, 1)
        XCTAssertEqual(step2Runs, 1)
        XCTAssertEqual(try conn.userVersion(), 2)
        XCTAssertEqual(try conn.pragmaString("journal_mode").lowercased(), "wal")
        conn.close()
    }

    func testCasualTrackAndTaskStoreRoundTripOnSQLiteConnection() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clio-stores-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let casual = CasualTrackStore(canonicalTeamDirectory: dir)
        let entry = CasualEntry(id: "e1", botID: "chief", role: .user, text: "hello", createdAtMs: 1000)
        XCTAssertTrue(try casual.appendEntry(entry))
        XCTAssertEqual(casual.entries(for: "chief").count, 1)

        let tasks = TaskStore(canonicalTeamDirectory: dir)
        let created = try tasks.createThread(
            stableParentChatID: "bot-chief",
            askerBotID: "chief",
            helperBotID: "helper",
            helperBotName: "小助手",
            taskPrompt: "summarize",
            inheritedPlanMode: false,
            taintedIn: false
        )
        XCTAssertEqual(tasks.threads(forParentChat: "bot-chief").first?.threadID, created.thread.threadID)
    }
}
