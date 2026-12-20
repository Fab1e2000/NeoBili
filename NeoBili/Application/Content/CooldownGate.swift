import Foundation

/// 时间窗口节流门控：统一管理自动刷新冷却、启动静默检查间隔与运行时鉴权校验防抖。
struct CooldownGate {
    let interval: TimeInterval
    private let now: () -> Date
    private(set) var lastRecordedAt: Date?

    init(interval: TimeInterval, initialDate: Date? = nil, now: @escaping () -> Date = Date.init) {
        self.interval = max(0, interval)
        self.now = now
        self.lastRecordedAt = initialDate
    }

    /// 当前是否仍处于冷却窗口内（若系统时钟回拨使时间差为负，视为已过期放行）。
    func isCoolingDown() -> Bool {
        guard interval > 0, let lastRecordedAt else { return false }
        let elapsed = now().timeIntervalSince(lastRecordedAt)
        return elapsed >= 0 && elapsed < interval
    }

    /// 检查当前是否允许执行；`force` 为真时无视冷却放行。
    func canProceed(force: Bool = false) -> Bool {
        force || !isCoolingDown()
    }

    /// 若当前不在冷却期（或 `force` 为真），立即记录本次触发时间并放行。
    mutating func tryAcquire(force: Bool = false) -> Bool {
        guard canProceed(force: force) else { return false }
        lastRecordedAt = now()
        return true
    }

    mutating func recordNow() {
        lastRecordedAt = now()
    }

    mutating func update(recordedAt date: Date?) {
        lastRecordedAt = date
    }

    mutating func reset() {
        lastRecordedAt = nil
    }
}
