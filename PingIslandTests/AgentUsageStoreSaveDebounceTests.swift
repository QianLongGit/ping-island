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
//
// 等待方式——云端构建机负载高时，Task.sleep 与 .utility 优先级的存盘
// 任务都会晚到，固定 150ms 的「等它发生」窗口偶发失败：
//   · 正向前置「等某次落盘发生」：轮询，条件成立立即返回；
//   · 否定断言「等够一段时间证明它不会再写」：固定睡眠一个 settle
//     窗口，并且从正向前置确认之后才开始计时。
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
    /// 默认防抖 50ms：不必让用例等真实的 500ms
    private let debounceNanoseconds: UInt64 = 50_000_000
    /// 验证 flushNow 时用的防抖：拉到 10 秒。负载再高防抖也不会抢在
    /// flushNow 前面到期，用例才确定地走到「有待写改动 → 立刻落盘」
    private let pendingDebounceNanoseconds: UInt64 = 10_000_000_000
    /// 突发用例的防抖：30 次事件必须在同一个防抖窗口内完成。窗口留 1 秒，
    /// 主线程被卡时才不会把一次突发拆成两次落盘
    private let burstDebounceNanoseconds: UInt64 = 1_000_000_000
    /// 否定断言的观察窗口：正向前置确认之后再等这么久，证明没有多写
    private let settleNanoseconds: UInt64 = 400_000_000
    /// 验证「被取消的防抖任务不再落盘」时的观察窗口：必须盖过防抖时长，
    /// 一个其实没被取消的任务会在防抖到期时自己醒来再写一次
    private let cancelledSaveSettleNanoseconds: UInt64 = 2_000_000_000
    /// 验证「落盘后清掉在途句柄」时的观察窗口：存盘任务写完还要跳回 store
    /// 清句柄，负载高时这一跳会被拖慢，窗口比默认值留得宽
    private let clearedHandleSettleNanoseconds: UInt64 = 1_000_000_000
    /// 轮询间隔与上限：条件成立立即返回，超时交给紧随其后的断言报错。
    /// 上限取 4 秒：突发用例的防抖本身占 1 秒，对它们相当于「该落盘的
    /// 时刻之后再留 3 秒」，与其它用例的余量一致
    private let pollIntervalNanoseconds: UInt64 = 10_000_000
    private let pollTimeout: TimeInterval = 4

    // ── 防抖：密集事件只落盘一次 ────────────────────────────────

    func testRapidEventsPersistOnce() async throws {
        let recorder = PersistRecorder()
        let fileURL = try makeUsageFileURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let store = makeStore(
            fileURL: fileURL,
            recorder: recorder,
            debounceNanoseconds: burstDebounceNanoseconds
        )

        for index in 0..<30 {
            await store.recordHookEvent(
                makeHookEvent(sessionID: "rapid-\(index)", toolUseID: "rapid-tool-\(index)")
            )
        }

        // 正向前置：防抖到期的那一次落盘发生（轮询）；否定断言：之后一个 settle 窗口里没有第二次
        let wait = await awaitPersist(atLeast: 1, recorder: recorder)

        XCTAssertEqual(
            recorder.count, 1,
            describe("30 次事件落在同一个防抖窗口内：只能落盘 1 次", recorder: recorder, wait: wait)
        )
        XCTAssertEqual(recorder.recordedFileURLs, [fileURL], "落盘必须写进 store 自己的文件")
    }

    // ── 防抖不吞事件：窗口外的事件照常各落盘一次 ────────────────

    func testEventsAfterQuietPeriodPersistAgain() async throws {
        let recorder = PersistRecorder()
        let fileURL = try makeUsageFileURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let store = makeStore(fileURL: fileURL, recorder: recorder)

        await store.recordHookEvent(makeHookEvent(sessionID: "first", toolUseID: "first-tool"))

        // 正向前置：第一个事件自己的防抖存盘到期落盘（轮询，不再赌 150ms）
        let firstWait = await waitUntil { recorder.count >= 1 }
        XCTAssertEqual(
            recorder.count, 1,
            describe("第一个事件必须在防抖窗口过后落盘", recorder: recorder, wait: firstWait)
        )

        await store.recordHookEvent(makeHookEvent(sessionID: "second", toolUseID: "second-tool"))

        // 正向前置：第二个事件也落盘（轮询）；否定断言：之后一个 settle 窗口里没有第三次
        let secondWait = await awaitPersist(atLeast: 2, recorder: recorder)

        XCTAssertEqual(
            recorder.count, 2,
            describe("间隔超过防抖窗口的两次事件各落盘一次", recorder: recorder, wait: secondWait)
        )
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
        let store = makeStore(
            fileURL: fileURL,
            recorder: recorder,
            debounceNanoseconds: burstDebounceNanoseconds
        )

        for index in 0..<30 {
            await store.recordHookEvent(
                makeHookEvent(sessionID: "debounce-\(index)", toolUseID: "debounce-tool-\(index)")
            )
        }

        // 正向前置：那一次落盘发生（轮询）；否定断言：之后一个 settle 窗口里没有第二次
        let wait = await awaitPersist(atLeast: 1, recorder: recorder)

        let document = try XCTUnwrap(
            recorder.lastDocument,
            describe("防抖到期后必须落盘", recorder: recorder, wait: wait)
        )
        XCTAssertEqual(
            recorder.count, 1,
            describe("30 次事件只能落盘 1 次", recorder: recorder, wait: wait)
        )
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
        // 防抖拉到 10 秒：这次落盘只可能来自 flushNow
        let store = makeStore(
            fileURL: fileURL,
            recorder: recorder,
            debounceNanoseconds: pendingDebounceNanoseconds
        )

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
        // 防抖 1 秒：一个没被真正取消的防抖任务会在 1 秒后自己醒来再写一次
        let store = makeStore(
            fileURL: fileURL,
            recorder: recorder,
            debounceNanoseconds: burstDebounceNanoseconds
        )

        await store.recordHookEvent(makeHookEvent(sessionID: "flush", toolUseID: "flush-tool"))
        await store.flushNow()
        XCTAssertEqual(recorder.count, 1, "flushNow 必须先把待写改动落盘一次")

        // 否定断言：从 flushNow 返回起等满一个盖过防抖时长的窗口。漏掉 cancel、
        // 或者取消不再打断等待的回归，都会在防抖到期时多写一次，落在这个窗口里
        try await settle(for: cancelledSaveSettleNanoseconds)
        XCTAssertEqual(recorder.count, 1, "flushNow 之后，被取消的防抖任务不得再次落盘")
    }

    // ── 落盘完成后必须清掉在途句柄：之后的 flushNow 不得重复写 ────

    func testCompletedSaveClearsPendingHandle() async throws {
        let recorder = PersistRecorder()
        let fileURL = try makeUsageFileURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        let store = makeStore(fileURL: fileURL, recorder: recorder)

        await store.recordHookEvent(makeHookEvent(sessionID: "settled", toolUseID: "settled-tool"))

        // 正向前置：防抖存盘落盘（轮询）；否定断言：之后一个放宽的观察窗口里没有第二次。
        // 窗口放在 flushNow 之前还有一层必要：存盘任务写完之后要再跳回 store
        // 清在途句柄，一看到落盘就立刻 flushNow 会撞上这几微秒。
        let wait = await awaitPersist(
            atLeast: 1, recorder: recorder, settleNanoseconds: clearedHandleSettleNanoseconds
        )
        XCTAssertEqual(
            recorder.count, 1,
            describe("防抖到期后落盘一次", recorder: recorder, wait: wait)
        )

        await store.flushNow()
        XCTAssertEqual(recorder.count, 1, "已落盘的改动不得被 flushNow 再写一遍")
    }

    // ── 等待 ────────────────────────────────────────────────────

    /// 一次轮询的结果：等了多久、是否超时——断言的失败信息要用
    private struct WaitResult {
        let elapsed: TimeInterval
        let timedOut: Bool
    }

    /// 轮询等正向条件成立：约 10ms 一次，最长 pollTimeout
    ///
    /// 条件一成立立即返回，机器健康时不拖慢用例。超时不在这里报错：
    /// 交给紧随其后的断言，把实际次数与等待时长写进失败信息。
    private func waitUntil(_ condition: () -> Bool) async -> WaitResult {
        let startedAt = Date()
        var timedOut = false
        while !condition() {
            if Date().timeIntervalSince(startedAt) >= pollTimeout {
                timedOut = true
                break
            }
            // 用例任务被取消时立即退出：取消之后 sleep 会立刻返回，不退出就会空转到超时
            do { try await Task.sleep(nanoseconds: pollIntervalNanoseconds) } catch { break }
        }
        return WaitResult(elapsed: Date().timeIntervalSince(startedAt), timedOut: timedOut)
    }

    /// 等第 minimumCount 次落盘发生（正向前置，轮询）；等到之后再留一个
    /// 观察窗口（不给就是默认一个 settle 窗口），紧随其后的否定断言从这一刻开始计时
    ///
    /// 轮询超时就不再空等，让断言立刻带着「实际次数 / 等了多久」报错。
    private func awaitPersist(
        atLeast minimumCount: Int,
        recorder: PersistRecorder,
        settleNanoseconds: UInt64? = nil
    ) async -> WaitResult {
        let wait = await waitUntil { recorder.count >= minimumCount }
        if !wait.timedOut {
            try? await Task.sleep(nanoseconds: settleNanoseconds ?? self.settleNanoseconds)
        }
        return wait
    }

    /// 固定睡眠一个观察窗口（不给就是默认一个 settle 窗口）：只给否定断言用，证明某件事不会发生
    private func settle(for nanoseconds: UInt64? = nil) async throws {
        try await Task.sleep(nanoseconds: nanoseconds ?? settleNanoseconds)
    }

    /// 断言的失败信息：原说明 + 实际落盘次数 + 轮询等了多久
    private func describe(_ message: String, recorder: PersistRecorder, wait: WaitResult) -> String {
        let elapsedMilliseconds = Int(wait.elapsed * 1000)
        let timeoutText = wait.timedOut ? "，已超时" : ""
        return "\(message)（实际落盘 \(recorder.count) 次，轮询等待 \(elapsedMilliseconds)ms\(timeoutText)）"
    }

    // ── 夹具 ────────────────────────────────────────────────────

    /// 落盘换成计数闭包的 store：fileURL 只用来验证「写进的是自己的文件」
    private func makeStore(
        fileURL: URL,
        recorder: PersistRecorder,
        debounceNanoseconds: UInt64? = nil
    ) -> AgentUsageStore {
        AgentUsageStore(
            fileURL: fileURL,
            saveDebounceNanoseconds: debounceNanoseconds ?? self.debounceNanoseconds,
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
