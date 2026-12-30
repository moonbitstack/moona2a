// Asynchronous persistent task & event-log store contract (`AsyncTaskStore`) with an
// in-memory reference implementation supporting optimistic CAS and cursor-based replay.

///|
/// Async storage contract for multi-replica A2A gateways backed by SQL/Redis/object stores.
pub(open) trait AsyncTaskStore {
  /// Load task `id`, if present.
  async fn get(Self, id : String) -> Task?
  /// Store or overwrite `task`, bumping its version.
  async fn put(Self, task : Task) -> Unit
  /// Optimistically replace `task` only if its current version equals `expected_version`.
  async fn cas(Self, task : Task, expected_version~ : Int64) -> Bool
  /// Current optimistic concurrency version of `id` (0 when absent).
  async fn version(Self, id : String) -> Int64
  /// Return a cursor-paginated slice matching `query`.
  async fn list(Self, query : ListTasksQuery) -> TaskPage
  /// Append `event` to `task_id`'s durable log, returning its monotonic sequence cursor (1-based).
  async fn append_event(Self, task_id : String, event : StreamEvent) -> Int64
  /// Read all events for `task_id` with cursor strictly greater than `after_cursor`.
  async fn read_events(Self, task_id : String, after_cursor~ : Int64) -> Array[
    (Int64, StreamEvent),
  ]
  /// Delete task `id` and its metadata/event log.
  async fn remove(Self, id : String) -> Unit
}

///|
/// In-memory reference implementation of [`AsyncTaskStore`].
pub struct MemoryAsyncStore {
  tasks : Map[String, Task]
  versions : Map[String, Int64]
  mut order : Array[String]
  logs : Map[String, Array[(Int64, StreamEvent)]]
}

///|
/// Create an empty `MemoryAsyncStore`.
pub fn MemoryAsyncStore::new() -> MemoryAsyncStore {
  { tasks: Map([]), versions: Map([]), order: [], logs: Map([]), }
}

///|
pub impl AsyncTaskStore for MemoryAsyncStore with fn get(self, id) {
  self.tasks.get(id)
}

///|
pub impl AsyncTaskStore for MemoryAsyncStore with fn put(self, task) {
  if !self.tasks.contains(task.id) {
    self.order.push(task.id)
  }
  self.tasks[task.id] = task
  let next = self.versions.get(task.id).unwrap_or(0L) + 1L
  self.versions[task.id] = next
}

///|
pub impl AsyncTaskStore for MemoryAsyncStore with fn cas(
  self,
  task,
  expected_version~,
) {
  let cur = self.versions.get(task.id).unwrap_or(0L)
  if cur != expected_version {
    return false
  }
  if !self.tasks.contains(task.id) {
    self.order.push(task.id)
  }
  self.tasks[task.id] = task
  self.versions[task.id] = cur + 1L
  true
}

///|
pub impl AsyncTaskStore for MemoryAsyncStore with fn version(self, id) {
  self.versions.get(id).unwrap_or(0L)
}

///|
pub impl AsyncTaskStore for MemoryAsyncStore with fn list(self, query) {
  let matching : Array[Task] = []
  for id in self.order {
    guard self.tasks.get(id) is Some(task) else { continue }
    if query.context_id is Some(cid) && task.context_id != cid {
      continue
    }
    if query.state is Some(st) && st != Unspecified && task.status.state != st {
      continue
    }
    if query.status_timestamp_after is Some(after) {
      match task.status.timestamp {
        Some(ts) => if ts < after { continue }
        None => continue
      }
    }
    matching.push(task)
  }
  matching.sort_by((a, b) => {
    let left = a.status.timestamp.unwrap_or("")
    let right = b.status.timestamp.unwrap_or("")
    if left == right {
      0
    } else if left > right {
      -1
    } else {
      1
    }
  })
  let total = matching.length()
  let size = match query.page_size {
    Some(s) => if s < 1 { 1 } else if s > 100 { 100 } else { s }
    None => 50
  }
  let raw_start = match query.page_token {
    Some(tok) => @string.parse_int(tok) catch { _ => 0 }
    None => 0
  }
  let start = if raw_start < 0 {
    0
  } else if raw_start > total {
    total
  } else {
    raw_start
  }
  let end = if start + size > total { total } else { start + size }
  let page : Array[Task] = []
  for i in start..<end {
    page.push(matching[i])
  }
  {
    tasks: page,
    next_page_token: if end < total {
      end.to_string()
    } else {
      ""
    },
    page_size: size,
    total_size: total,
  }
}

///|
pub impl AsyncTaskStore for MemoryAsyncStore with fn append_event(
  self,
  task_id,
  event,
) {
  let list = match self.logs.get(task_id) {
    Some(existing) => existing
    None => {
      let fresh : Array[(Int64, StreamEvent)] = []
      self.logs[task_id] = fresh
      fresh
    }
  }
  let cursor = (list.length() + 1).to_int64()
  list.push((cursor, event))
  cursor
}

///|
pub impl AsyncTaskStore for MemoryAsyncStore with fn read_events(
  self,
  task_id,
  after_cursor~,
) {
  let out : Array[(Int64, StreamEvent)] = []
  match self.logs.get(task_id) {
    Some(list) =>
      for pair in list {
        if pair.0 > after_cursor {
          out.push(pair)
        }
      }
    None => ()
  }
  out
}

///|
pub impl AsyncTaskStore for MemoryAsyncStore with fn remove(self, id) {
  self.tasks.remove(id)
  self.versions.remove(id)
  self.logs.remove(id)
  let kept : Array[String] = []
  for item in self.order {
    if item != id {
      kept.push(item)
    }
  }
  self.order = kept
}

///|
pub extend MemoryAsyncStore with AsyncTaskStore::{
  get,
  put,
  cas,
  version,
  list,
  append_event,
  read_events,
  remove,
}
