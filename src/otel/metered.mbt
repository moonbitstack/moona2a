// OpenTelemetry metrics decorator for A2A `Executor`, backed by `moontel/meter`.

///|
/// Records task execution count and duration metrics through `@moontel/meter.Meter`.
pub struct Metered {
  inner : &@moona2a.Executor
  requests : @meter.Counter
  failures : @meter.Counter
  cancels : @meter.Counter
  duration_ms : @meter.Histogram
  now : () -> Int64
}

///|
/// Wrap `executor` with standard A2A counter and duration histogram metrics.
pub fn Metered::wrap(
  executor : &@moona2a.Executor,
  meter : @meter.Meter,
  now~ : () -> Int64,
) -> Metered raise @meter.Refused {
  {
    inner: executor,
    requests: meter.counter(
      "a2a.server.requests",
      description="Total A2A task executions started",
      unit="{request}",
    ),
    failures: meter.counter(
      "a2a.server.failures",
      description="Total A2A task executions that raised",
      unit="{request}",
    ),
    cancels: meter.counter(
      "a2a.server.cancels",
      description="Total A2A task cancellation calls",
      unit="{request}",
    ),
    duration_ms: meter.histogram(
      "a2a.server.duration",
      description="A2A task execution duration in milliseconds",
      unit="ms",
    ),
    now,
  }
}

///|
pub impl @moona2a.Executor for Metered with fn execute(self, ctx, out) {
  let start = (self.now)()
  self.requests.add(1.0)
  let outcome = try {
    self.inner.execute(ctx, out)
    None
  } catch {
    err => Some(err)
  }
  let elapsed = (self.now)() - start
  self.duration_ms.record(if elapsed < 0L { 0.0 } else { elapsed.to_double() })
  match outcome {
    Some(err) => {
      self.failures.add(1.0)
      raise err
    }
    None => ()
  }
}

///|
pub impl @moona2a.Executor for Metered with fn cancel(self, task_id) {
  self.cancels.add(1.0)
  self.inner.cancel(task_id)
}

///|
pub extend Metered with @moona2a.Executor::{execute, cancel}
