// Non-streaming RPC handlers for `Server`: @spec.SendMessage, @spec.GetTask, @spec.ListTasks, @spec.CancelTask,
// GetExtendedAgentCard.

///|
/// Answer `@spec.SendMessage`: either the task the agent worked, or the message it answered with.
async fn Server::on_send(
  self : Server,
  params : Json?,
  headers : Array[(String, String)],
) -> Json raise @moonjrpc.Failed {
  let request : SendMessageRequest = decode(params)
  let prepared = self.prepare(request)
  self.remember_inline_push(prepared.task, prepared.configuration.push)
  if prepared.configuration.return_immediately {
    if self.state.group is Some(group) {
      self.record(prepared.task, StreamEvent::TaskSnapshot(prepared.task))
      let discarded = Discard::{ }
      group.spawn_bg(no_wait=true) <| () => {
        try self.work(prepared, discarded, headers) |> ignore catch {
          _ => ()
        }
      }
      let task = prepared.task
      return Json::object({
        "task": task.encode(view={
          artifacts: true,
          history: self.history(prepared.configuration.history_length),
        }),
      })
    }
  }
  self.answer_send(prepared, headers)
}

///|
/// Run a send to completion and shape the one-body answer.
async fn Server::answer_send(
  self : Server,
  prepared : Prepared,
  headers : Array[(String, String)],
) -> Json raise @moonjrpc.Failed {
  let collected = Collected::new()
  let folding = self.work(prepared, collected, headers)
  let view : View = {
    artifacts: true,
    history: self.history(prepared.configuration.history_length),
  }
  match collected.message() {
    Some(message) =>
      if !folding.published {
        Json::object({ "message": message.to_json() })
      } else {
        Json::object({ "task": folding.task.encode(view~) })
      }
    None => Json::object({ "task": folding.task.encode(view~) })
  }
}

///|
/// Answer `@spec.GetTask`.
fn Server::on_get(self : Server, params : Json?) -> Json raise @moonjrpc.Failed {
  let fields = params_object(params)
  let id = match pick_str(fields, "id", "id") {
    Some(id) =>
      if id == "" {
        raise @spec.InvalidParams("GetTask needs an id").as_failed()
      } else {
        id
      }
    None => raise @spec.InvalidParams("GetTask needs an id").as_failed()
  }
  let task = match self.state.store.get(id) {
    Some(task) => task
    None => raise @spec.TaskNotFound(id).as_failed()
  }
  task.encode(view={
    artifacts: true,
    history: self.history(pick_int(fields, "historyLength", "history_length")),
  })
}

///|
/// Answer `@spec.ListTasks`: the caller's tasks, most recently updated first.
fn Server::on_list(
  self : Server,
  params : Json?,
) -> Json raise @moonjrpc.Failed {
  let query : ListTasksQuery = decode(params)
  let matching : Array[Task] = []
  for task in self.state.store.all() {
    if query.context_id is Some(context_id) && task.context_id != context_id {
      continue
    }
    match query.state {
      Some(state) =>
        if state != Unspecified && task.status.state != state {
          continue
        }
      None => ()
    }
    if query.status_timestamp_after is Some(after) {
      match task.status.timestamp {
        Some(stamp) => if stamp < after { continue }
        None => continue
      }
    }
    matching.push(task)
  }
  // Section 3.1.4: newest first.
  let sorted = matching.copy()
  sorted.sort_by(fn(a, b) {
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
  let total = sorted.length()
  let page_size = match query.page_size {
    Some(size) =>
      if size < 1 {
        1
      } else if size > self.state.config.max_page_size {
        self.state.config.max_page_size
      } else {
        size
      }
    None => self.state.config.page_size
  }
  let start = match query.page_token {
    Some(token) => @string.parse_int(token) catch { _ => 0 }
    None => 0
  }
  let start = if start < 0 { 0 } else if start > total { total } else { start }
  let end = if start + page_size > total { total } else { start + page_size }
  let encoded : Array[Json] = []
  for i in start..<end {
    encoded.push(
      sorted[i].encode(view={
        artifacts: query.include_artifacts,
        history: self.history(query.history_length),
      }),
    )
  }
  Json::object({
    "tasks": Json::array(encoded),
    "nextPageToken": Json::string(
      if end < total {
        end.to_string()
      } else {
        ""
      },
    ),
    "pageSize": Json::number(page_size.to_double(), repr=page_size.to_string()),
    "totalSize": Json::number(total.to_double(), repr=total.to_string()),
  })
}

///|
/// Answer `@spec.CancelTask` with the task as it stands after the cancellation, as `a2a.proto` declares
/// it; the task is not wrapped the way a send's answer is.
async fn Server::on_cancel(
  self : Server,
  params : Json?,
) -> Json raise @moonjrpc.Failed {
  let fields = params_object(params)
  let id = match pick_str(fields, "id", "id") {
    Some(id) => id
    None =>
      raise @spec.InvalidParams("CancelTask needs an id").as_failed()
  }
  let task = match self.state.store.get(id) {
    Some(task) => task
    None => raise @spec.TaskNotFound(id).as_failed()
  }
  if task.status.state.terminal() {
    raise @spec.TaskNotCancelable(id).as_failed()
  }
  self.state.executor.cancel(id) catch {
    _ => ()
  }
  let stopped = task.with_state_at(Canceled, self.state.clock)
  self.record(
    stopped,
    StatusChange(TaskStatusUpdate::of(task.id, task.context_id, Canceled)),
  )
  stopped.encode(view={
    artifacts: true,
    history: self.history(pick_int(fields, "historyLength", "history_length")),
  })
}

///|
/// Answer `GetExtendedAgentCard`.
fn Server::on_extended_card(
  self : Server,
  params : Json?,
) -> Json raise @moonjrpc.Failed {
  ignore(params)
  if !self.state.card.capabilities.extended_agent_card {
    raise @spec.UnsupportedOperation("this agent serves no extended card").as_failed()
  }
  match self.state.extended {
    Some(card) => card.to_json()
    None => raise @spec.ExtendedAgentCardNotConfigured("").as_failed()
  }
}
