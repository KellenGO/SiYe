// 四野 iOS 核心库 —— 线程安全的可变状态小盒子。
//
// Swift 6 的并发检查不允许在 async 上下文里直接调 `NSLock.lock()`，
// 而适配器里确实有「读缓存 → 发网络请求 → 写缓存」的同步状态需要用锁保护。
// 这里用串行队列的 `sync` 包一层：在 async 函数里合法，且行为等价于互斥锁。
// 不用 `Synchronization.Mutex` 是因为它要求 iOS 18+，而本应用的下限是 iOS 17。

import Foundation

public final class Locked<Value>: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.siye.core.locked")
    private var value: Value

    public init(_ value: Value) {
        self.value = value
    }

    /// 读取当前值。
    public func get() -> Value {
        queue.sync { value }
    }

    /// 原子地读-改-写，返回闭包结果。
    @discardableResult
    public func update<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        try queue.sync {
            try body(&value)
        }
    }

    /// 原子地用新值替换并返回旧值。
    @discardableResult
    public func swap(_ newValue: Value) -> Value {
        queue.sync {
            let old = value
            value = newValue
            return old
        }
    }
}
