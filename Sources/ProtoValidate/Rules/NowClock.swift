internal import CEL
internal import Synchronization

#if canImport(Darwin)
  internal import Darwin
#elseif canImport(Glibc)
  internal import Glibc
#elseif canImport(Musl)
  internal import Musl
#endif

/// The time `now` is in a validation's expressions: the wall clock, read the first time an
/// expression reads `now`, and the same for every expression after.
final class NowClock: Sendable {
  private let time = Mutex<CELTimestamp?>(nil)
  private let read: @Sendable () -> CELTimestamp

  init(_ read: @escaping @Sendable () -> CELTimestamp = NowClock.wallClock) {
    self.read = read
  }

  var timestamp: CELTimestamp {
    time.withLock { time in
      if let time {
        return time
      }
      let now = read()
      time = now
      return now
    }
  }

  /// The wall clock, without Foundation.
  @Sendable static func wallClock() -> CELTimestamp {
    var spec = timespec()
    clock_gettime(CLOCK_REALTIME, &spec)
    return CELTimestamp(secondsSinceEpoch: Int64(spec.tv_sec), nanoseconds: Int32(spec.tv_nsec))
  }
}
