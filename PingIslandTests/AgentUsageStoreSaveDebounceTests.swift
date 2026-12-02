import XCTest
@testable import Ping_Island

// ══════════════════════════════════════════════════════════════════
// MARK: - 用量存盘防抖（T32）
//
// 场景：hook / 转写 / token 事件每次都会改内存文档并排一次「防抖后
// 落盘」。防抖曾经形同虚设——`try? await Task.sleep` 吞掉取消错误后
// 照常落盘——密集事件下每次都把整份 agent-usage.json 重新编码写盘
// （日常机 96 秒写盘 2.1GB）。
//
// 这里把防抖窗口缩到 50ms、把落盘换成计数闭包，断言「到底写了几次」
// 与「写下去的文档没丢数据」，不依赖真实磁盘与真实 500ms。
// ══════════════════════════════════════════════════════════════════

/// 落盘记录器：persist 闭包在协作式线程池里被调用，必须非隔离且加锁
private nonisolated final class PersistRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var documents: [AgentUsageDocument] = []
    private var fileURLs: [URL] = []

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return documents.count
    }

    var lastDocument: AgentUsageDocument? {
        lock.lock()
        defer { lock.unlock() }
        return documents.last
    }

    var recordedFileURLs: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return fileURLs
    }

    func record(_ document: AgentUsageDocument, fileURL: URL) {
        lock.lock()
        documents.append(document)
        fileURLs.append(fileURL)
        lock.unlock()
    }
}

final class AgentUsageStoreSaveDebounceTests: XCTestCase {
    /// 防抖 50ms：30 次事件必然落在同一窗口内，又不必让测试等真实 500ms
    private let debounceNanoseconds: UInt64 = 50_000_000
    /// 等待窗口：留出 8 倍防抖余量，慢机器上最后一个存盘也一定到期
    private let settleNanoseconds: UInt64 = 400_000_000

    // ── 防抖：密集事件只落盘一次 ────────────────────────────────

    func testRapidEventsPersistOnce() async throws {
        let recorder = PersistRecorder()
        let fileURL = try makeUsageFileURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let store = makeStore(fileURL: fileURL, recorder: recorder)

        for index in 0..<30 {
            await store.recordHookEvent(
                makeHookEvent(sessionID: "rapid-\(index)", toolUseID: "rapid-tool-\(index)")
            )
        }
        try await Task.sleep(nanoseconds: settleNanoseconds)

        XCTAssertEqual(recorder.count, 1, "30 次事件落在同一个防抖窗口内：只能落盘 1 次")
        XCTAssertEqual(recorder.recordedFileURLs, [fileURL], "落盘必须写进 store 自己的文件")
    }

    // ── 防抖不吞事件：窗口外的事件照常各落盘一次 ────────────────

    func testEventsAfterQuietPeriodPersistAgain() async throws {
        let recorder = PersistRecorder()
        let fileURL = try makeUsageFileURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let store = makeStore(fileURL: fileURL, recorder: recorder)

        await store.recordHookEvent(makeHookEvent(sessionID: "first", toolUseID: "first-tool"))

        // 静默超过防抖窗口：第一个事件自己的存盘到期
        try await Task.sleep(nanoseconds: 3 * debounceNanoseconds)
        XCTAssertEqual(recorder.count, 1, "静默超过防抖窗口后，第一个事件必须已经落盘")

        await store.recordHookEvent(makeHookEvent(sessionID: "second", toolUseID: "second-tool"))
        try await Task.sleep(nanoseconds: settleNanoseconds)

        XCTAssertEqual(recorder.count, 2, "间隔超过防抖窗口的两次事件各落盘一次")
        XCTAssertEqual(
            recordedSessionIDs(in: recorder.lastDocument),
            ["first", "second"],
            "第二次落盘的文档必须带着第一个事件的会话"
        )
    }

    // ── 防抖合并的是写盘次数，不是数据 ──────────────────────────

    func testPersistReceivesDocumentWithRecordedSessions() async throws {
        let recorder = PersistRecorder()
        let fileURL = try makeUsageFileURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let store = makeStore(fileURL: fileURL, recorder: recorder)

        for index in 0..<30 {
            await store.recordHookEvent(
                makeHookEvent(sessionID: "debounce-\(index)", toolUseID: "debounce-tool-\(index)")
            )
        }
        try await Task.sleep(nanoseconds: settleNanoseconds)

        let document = try XCTUnwrap(recorder.lastDocument, "防抖到期后必须落盘")
        XCTAssertEqual(recorder.count, 1)
        XCTAssertEqual(
            recordedSessionIDs(in: document),
            Set((0..<30).map { "debounce-\($0)" }),
            "30 个会话一个都不能少"
        )
        XCTAssertEqual(toolUseCount(in: document, tool: "Edit"), 30, "30 次工具调用全部计入")
    }

    // ── 退出前落盘：待写改动立刻写一次，而且只写一次 ──────────────

    func testFlushNowPersistsPendingChangesOnce() async throws {
        let recorder = PersistRecorder()
        let fileURL = try makeUsageFileURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let store = makeStore(fileURL: fileURL, recorder: recorder)

        await store.recordHookEvent(makeHookEvent(sessionID: "flush", toolUseID: "flush-tool"))
        await store.flushNow()

        XCTAssertEqual(recorder.count, 1, "flushNow 必须把防抖窗口内的改动立刻落盘")
        XCTAssertEqual(
            recordedSessionIDs(in: recorder.lastDocument),
            ["flush"],
            "落盘的文档必须带着待写的会话"
        )
        XCTAssertEqual(recorder.recordedFileURLs, [fileURL], "必须写进自己的文件")

        // 没有待写改动了：不能再写
        await store.flushNow()
        XCTAssertEqual(recorder.count, 1, "没有待写改动时 flushNow 不落盘")
    }

    // ── 退出前落盘后，被取消的防抖任务不得再写一次 ────────────────

    func testFlushedPendingSaveDoesNotPersistAgain() async throws {
        let recorder = PersistRecorder()
        let fileURL = try makeUsageFileURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let store = makeStore(fileURL: fileURL, recorder: recorder)

        await store.recordHookEvent(makeHookEvent(sessionID: "flush", toolUseID: "flush-tool"))
        await store.flushNow()
        XCTAssertEqual(recorder.count, 1)

        // 等过原本的防抖窗口：被取消的那个任务必须真的放弃
        try await Task.sleep(nanoseconds: settleNanoseconds)
        XCTAssertEqual(recorder.count, 1, "flushNow 之后，被取消的防抖任务不得再次落盘")
    }

    // ── 落盘完成后必须清掉在途句柄：之后的 flushNow 不得重复写 ────

    func testCompletedSaveClearsPendingHandle() async throws {
        let recorder = PersistRecorder()
        let fileURL = try makeUsageFileURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let store = makeStore(fileURL: fileURL, recorder: recorder)

        await store.recordHookEvent(makeHookEvent(sessionID: "settled", toolUseID: "settled-tool"))
        try await Task.sleep(nanoseconds: settleNanoseconds)
        XCTAssertEqual(recorder.count, 1, "防抖到期后落盘一次")

        await store.flushNow()
        XCTAssertEqual(recorder.count, 1, "已落盘的改动不得被 flushNow 再写一遍")
    }

    // ── 夹具 ────────────────────────────────────────────────────

    /// 落盘换成计数闭包的 store：fileURL 只用来验证「写进的是自己的文件」
    private func makeStore(fileURL: URL, recorder: PersistRecorder) -> AgentUsageStore {
        AgentUsageStore(
            fileURL: fileURL,
            saveDebounceNanoseconds: debounceNanoseconds,
            persist: { document, fileURL in
                recorder.record(document, fileURL: fileURL)
            }
        )
    }

    /// 每个用例独占一个临时目录
    private func makeUsageFileURL() throws -> URL {
        let directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ping-island-usage-debounce-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        return directoryURL.appendingPathComponent("usage.json")
    }

    /// 一次 PreToolUse 事件：记一个会话 + 一次 Edit 工具调用
    private func makeHookEvent(sessionID: String, toolUseID: String) -> HookEvent {
        HookEvent(
            sessionId: sessionID,
            cwd: "/tmp/ping-island-usage/\(sessionID)",
            event: "PreToolUse",
            status: "running_tool",
            provider: .claude,
            clientInfo: SessionClientInfo(kind: .claudeCode, name: "Claude Code"),
            pid: nil,
            tty: nil,
            tool: "Edit",
            toolInput: nil,
            toolUseId: toolUseID,
            notificationType: nil,
            message: nil
        )
    }

    /// 文档里全部日桶的会话 id（用例跨过午夜也不会漏）
    private func recordedSessionIDs(in document: AgentUsageDocument?) -> Set<String> {
        Set(document?.buckets.values.flatMap { Array($0.sessionRecords.keys) } ?? [])
    }

    /// 文档里某个工具在全部日桶的调用次数合计
    private func toolUseCount(in document: AgentUsageDocument, tool: String) -> Int {
        document.buckets.values.reduce(0) { $0 + $1.toolCounts[tool, default: 0] }
    }
}
