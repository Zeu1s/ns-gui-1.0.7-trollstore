import Foundation

/// 逐帖抓详情的全局排速器。
///
/// 站点实测规则是"每 2 秒一次"，429 正文为
/// `{"success":false,"message":"每过2秒才能试一次"}`。通知正文补全、收藏与
/// 历史页的元数据补全都要逐帖打详情，此前各自为政：进一次收藏页在 4 秒内
/// 打出 70 个请求、33 个 429，而失败的详情又会回头挤隐藏 WebView 全局锁。
/// 所有逐帖抓详情的路径共用这一个实例，才谈得上"全局"串行。
///
/// 2026-10 优化：等待队列支持优先级与取消。此前是纯 FIFO——用户点开列表时，
/// 前面堵着的往往是通知预取的后台任务，前台只能干等；且补全任务被取消
/// （列表刷新、通知下一轮接管）后，等待者仍占着队列把请求打出去。
/// 现在前台请求插到后台等待者之前，被取消的等待者直接摘除、请求不再发出。
/// 2.1 秒间隔与 45 秒熔断是站点规则，不在本次调整范围内。
actor NodeSeekDetailRequestPacer {
    static let shared = NodeSeekDetailRequestPacer()

    enum Priority: Int, Comparable {
        /// 通知正文补全等后台任务：不急，让前台先走。
        case background = 0
        /// 用户正在看的列表（主题帖、收藏、最近浏览）的元数据补全。
        case foreground = 1

        static func < (lhs: Priority, rhs: Priority) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    enum Limit {
        static let minimumRequestInterval: TimeInterval = 2.1
        /// 并发 2 对"2 秒一次"的接口没有任何收益，只会把突发翻倍。
        static let maximumConcurrentRequests = 1
        /// 命中 429 后的全局熔断冷却。限流窗口内继续试只会把窗口拖得更长。
        static let rateLimitedCooldown: TimeInterval = 45
    }

    private struct Waiter {
        let id: UUID
        let priority: Priority
        let continuation: CheckedContinuation<Void, Never>
    }

    private var activeRequestCount = 0
    /// 始终按优先级降序、同级先到先得保持排序，`release` 直接取队首。
    private var waiters: [Waiter] = []
    /// 在队列里就被取消的等待者：其续体由取消路径恢复，醒来后不能再归还槽位
    /// （它从没拿到过），用这个集合把两种醒来区分开。
    private var cancelledWhileQueued: Set<UUID> = []
    private var lastRequestStartDate: Date?
    private var rateLimitedUntil: Date?

    /// 是否正处于 429 熔断窗口内。调用方应当跳过补全，而不是排队等下去。
    func isCoolingDown() -> Bool {
        guard let rateLimitedUntil else { return false }
        return rateLimitedUntil > Date()
    }

    func noteRateLimited() {
        let now = Date()
        guard (rateLimitedUntil ?? now) <= now else { return }
        rateLimitedUntil = now.addingTimeInterval(Limit.rateLimitedCooldown)
        AppLogMetrics.shared.record(.rateLimited)
        AppLog.warning(
            .service,
            "详情排速进入熔断冷却 \(Int(Limit.rateLimitedCooldown)) 秒，期间跳过所有非必需补全"
        )
    }

    /// 取得一个抓取槽位：先串行化，再保证两次请求之间至少间隔 `minimumRequestInterval`。
    /// 返回 `false` 表示等待期间任务被取消、槽位已归还，调用方应放弃本次请求、
    /// 也不要再调用 `release()`。
    @discardableResult
    func acquire(priority: Priority = .foreground) async -> Bool {
        if Task.isCancelled { return false }
        let startedWaiting = Date()
        var queuedAhead = 0
        if activeRequestCount < Limit.maximumConcurrentRequests, waiters.isEmpty {
            activeRequestCount += 1
        } else {
            queuedAhead = waiters.count + 1
            let waiterID = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let waiter = Waiter(id: waiterID, priority: priority, continuation: continuation)
                    let insertionIndex = waiters.firstIndex { $0.priority < priority } ?? waiters.count
                    waiters.insert(waiter, at: insertionIndex)
                }
            } onCancel: {
                Task { await self.cancelWaiter(id: waiterID) }
            }
            if cancelledWhileQueued.remove(waiterID) != nil {
                // 还在排队就被取消：槽位没转到我手上，直接放弃。
                return false
            }
            if Task.isCancelled {
                // 槽位已经转到我手上才收到取消：归还给下一个等待者。
                release()
                return false
            }
        }

        if let lastRequestStartDate {
            let delay = Limit.minimumRequestInterval - Date().timeIntervalSince(lastRequestStartDate)
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                if Task.isCancelled {
                    release()
                    return false
                }
            }
        }
        lastRequestStartDate = Date()

        if queuedAhead > 0 {
            AppLog.debug(
                .service,
                "详情排速槽位排队结束: 队列深度=\(queuedAhead), 等待=\(AppLog.elapsedMilliseconds(since: startedWaiting))ms"
            )
        }
        return true
    }

    func release() {
        if waiters.isEmpty {
            activeRequestCount = max(activeRequestCount - 1, 0)
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        cancelledWhileQueued.insert(id)
        waiter.continuation.resume()
    }

    func noteCooldownSkip() {
        AppLogMetrics.shared.record(.cooldownSkips)
    }
}
