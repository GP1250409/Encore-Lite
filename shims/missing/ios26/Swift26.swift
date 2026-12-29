// The standard library of iOS 26: SerialExecutor.isIsolatingCurrentContext and AsyncThrowingStream.Continuation: Equatable.
// Module Swift (module-abi-name).
import _Concurrency

extension SerialExecutor {
    // "Unknown": the runtime then asks checkIsolated().
    public func isIsolatingCurrentContext() -> Bool? { nil }
}
extension AsyncThrowingStream.Continuation: Equatable {
    // One reference to the stream's storage.
    public static func == (a: Self, b: Self) -> Bool { unsafeBitCast(a, to: UInt.self) == unsafeBitCast(b, to: UInt.self) }
}
