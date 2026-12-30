// Explicit clock source for deterministic task status timestamps in UTC (ISO 8601 milliseconds).

///|
/// Explicit clock source for Sans-I/O deterministic task timestamps.
pub struct Clock {
  now_ms : () -> Int64
}

///|
/// System wall-clock source backed by `@env.now()`.
pub fn Clock::system() -> Clock {
  { now_ms: () => @env.now().reinterpret_as_int64(), }
}

///|
/// Fixed deterministic clock pinned to `millis` since Unix epoch.
pub fn Clock::fixed(millis : Int64) -> Clock {
  { now_ms: () => millis, }
}

///|
/// Current instant in milliseconds since Unix epoch.
pub fn Clock::now_ms(self : Clock) -> Int64 {
  (self.now_ms)()
}

///|
/// Current instant formatted as ISO 8601 UTC with millisecond precision.
pub fn Clock::timestamp(self : Clock) -> String {
  let millis = (self.now_ms)()
  let seconds = millis / 1000L
  let nano = (millis % 1000L).to_int() * 1000000
  @moondate.Moment::of_epoch(seconds, nano~, zone=@moondate.Zone::Utc).layout(
    "2006-01-02T15:04:05.000Z07:00",
  )
}
