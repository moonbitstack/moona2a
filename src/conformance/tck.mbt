// Transport-agnostic A2A TCK checks run identically across JSON-RPC, HTTP+JSON REST and gRPC.

///|
pub(all) struct TckReport {
  binding : String
  passed : Int32
  checks : Array[String]
}

///|
priv struct Collector {
  replies : Array[@moonjrpc.Message]
}

///|
impl @moona2a.ReplySink for Collector with fn reply(self, msg) {
  self.replies.push(msg)
}

///|
fn extract_event(msg : @moonjrpc.Message) -> @moona2a.StreamEvent? {
  match msg {
    @moonjrpc.Message::Reply(result~, ..) =>
      Some(@json.from_json(result)) catch {
        _ => None
      }
    _ => None
  }
}

///|
/// Execute the core A2A v1.0 conformance checks against `client`.
pub async fn run_suite(binding : String, client : @moona2a.Client) -> TckReport {
  let checks : Array[String] = []
  // 1. Direct message response.
  let direct = client.send_message(
    @moona2a.Message::user("tck-message-1", "hi"),
  )
  match direct {
    @moona2a.StreamEvent::TaskMessage(msg) =>
      if msg.text() != "Direct message" {
        fail("[\{binding}] unexpected direct message: \{msg.text()}")
      }
    _ => fail("[\{binding}] expected TaskMessage for tck-message-1")
  }
  checks.push("send-direct-message")

  // 2. Task completion lifecycle + get_task.
  let done = client.send_message(@moona2a.Message::user("tck-task-1", "work"))
  let mut completed_id = ""
  match done {
    @moona2a.StreamEvent::TaskSnapshot(task) => {
      if task.status.state != @moona2a.TaskState::Completed {
        fail("[\{binding}] expected Completed state")
      }
      completed_id = task.id
    }
    _ => fail("[\{binding}] expected TaskSnapshot for tck-task-1")
  }
  let fetched = client.get_task(completed_id)
  if fetched.id != completed_id ||
    fetched.status.state != @moona2a.TaskState::Completed {
    fail("[\{binding}] get_task mismatch")
  }
  checks.push("send-and-get-task")

  // 3. Input-required interrupted state.
  let input_ev = client.send_message(
    @moona2a.Message::user("tck-input-required-1", "need info"),
  )
  match input_ev {
    @moona2a.StreamEvent::TaskSnapshot(task) =>
      if task.status.state != @moona2a.TaskState::InputRequired {
        fail("[\{binding}] expected InputRequired")
      }
    _ => fail("[\{binding}] expected TaskSnapshot for input-required")
  }
  checks.push("input-required")

  // 4. Auth-required interrupted state.
  let auth_ev = client.send_message(
    @moona2a.Message::user("tck-auth-required-1", "need auth"),
  )
  match auth_ev {
    @moona2a.StreamEvent::TaskSnapshot(task) =>
      if task.status.state != @moona2a.TaskState::AuthRequired {
        fail("[\{binding}] expected AuthRequired")
      }
    _ => fail("[\{binding}] expected TaskSnapshot for auth-required")
  }
  checks.push("auth-required")

  // 5. Rejected task ends in Failed/Rejected terminal state.
  let rej_ev = client.send_message(
    @moona2a.Message::user("tck-reject-1", "nope"),
  )
  match rej_ev {
    @moona2a.StreamEvent::TaskSnapshot(task) =>
      if !task.status.state.terminal() {
        fail("[\{binding}] expected terminal state for rejected task")
      }
    _ => fail("[\{binding}] expected TaskSnapshot for reject")
  }
  checks.push("rejected-task")

  // 6. Streaming chunked artifact concatenation & ordering.
  let sink : Collector = { replies: [], }
  client.send_streaming_message(
    @moona2a.Message::user("tck-chunked-1", "stream"),
    sink,
  )
  let mut text = ""
  let mut saw_final = false
  for msg in sink.replies {
    match extract_event(msg) {
      Some(@moona2a.StreamEvent::ArtifactChunk(update)) =>
        text = text + update.artifact.text_of()
      Some(ev) => if ev.is_final() { saw_final = true }
      None => fail("[\{binding}] stream emitted non-event reply")
    }
  }
  if text != "part-1 part-2" || !saw_final {
    fail("[\{binding}] bad chunked stream: text='\{text}', final=\{saw_final}")
  }
  checks.push("streaming-chunked-artifact")

  // 7. CancelTask on terminal task fails with TaskNotCancelable.
  let mut cancel_refused = false
  ignore(client.cancel_task(completed_id)) catch {
    @moona2a.Refused::TaskNotCancelable(_) => cancel_refused = true
    @moonjrpc.Failed(f) =>
      cancel_refused = f.code == @moona2a.Refused::TaskNotCancelable("").code()
    _ => ()
  }
  if !cancel_refused {
    fail("[\{binding}] expected TaskNotCancelable on terminal task")
  }
  checks.push("cancel-terminal-refused")

  // 8. GetTask on unknown id fails with TaskNotFound.
  let mut missing_refused = false
  ignore(client.get_task("missing-task-id")) catch {
    @moona2a.Refused::TaskNotFound(_) => missing_refused = true
    @moonjrpc.Failed(f) =>
      missing_refused = f.code == @moona2a.Refused::TaskNotFound("").code()
    _ => ()
  }
  if !missing_refused {
    fail("[\{binding}] expected TaskNotFound on missing id")
  }
  checks.push("unknown-task-not-found")

  // 9. ListTasks returns previously created tasks.
  let page = client.list_tasks(@moona2a.ListTasksQuery::all())
  if page.total_size < 4 {
    fail("[\{binding}] expected >= 4 tasks in list, got \{page.total_size}")
  }
  checks.push("list-tasks")

  // 10. Push notification config CRUD round-trip.
  let cfg = @moona2a.TaskPushConfig::new(
    "cfg-1", completed_id, "https://hooks.example.com/a2a",
  )
  let created = client.create_push_config(cfg)
  if created.id != "cfg-1" {
    fail("[\{binding}] create_push_config mismatch")
  }
  let got = client.get_push_config(completed_id, "cfg-1")
  if got.url != cfg.url {
    fail("[\{binding}] get_push_config url mismatch")
  }
  let listed = client.list_push_configs(completed_id)
  if listed.length() != 1 {
    fail("[\{binding}] list_push_configs expected 1")
  }
  client.delete_push_config(completed_id, "cfg-1")
  checks.push("push-config-crud")

  { binding, passed: checks.length(), checks, }
}
