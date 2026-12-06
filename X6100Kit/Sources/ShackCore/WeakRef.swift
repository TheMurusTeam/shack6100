/// A weak reference that a closure called on another thread (a decoder's,
/// the audio's) can capture as a constant, to call back an object on the
/// main thread: `[weak self]` there is a captured variable, which Swift 6
/// does not accept in such a closure.
public final class WeakRef<T: AnyObject>: @unchecked Sendable {
    public weak var value: T?

    public init(_ value: T) {
        self.value = value
    }
}
