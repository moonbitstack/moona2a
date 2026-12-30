// Task lifecycle preparation, event folding, recording and execution loop.
// Method handlers live in `handlers.mbt`.

///|
/// A request that has been checked against the store and the card, ready to run.
priv struct Prepared {
  task : Task
  /// The task as it stood before this message, when the message continued one.
  previous : Task?
  configuration : SendMessageConfig
}

///|
/// A sink that folds what an agent emits into the task it is working, and passes the same events
/// on. The task is published the first time the agent says something about it, so an agent that
/// only answers with a message never leaves a task behind.
priv struct Folding {
  server : Server
  mut task : Task
  mut published : Bool
  out : &EventSink
}

///|
/// Turn what raised into the failure a caller sees. A refusal keeps its own name and code;
/// anything else is the internal error the specification reserves for a bug.
pub fn failure_of(error : Error) -> @moonjrpc.Failure {
  match error {
    @moonjrpc.Failed(failure) => failure
    @spec.TaskNotFound(detail) => @spec.TaskNotFound(detail).failure()
    @spec.TaskNotCancelable(detail) => @spec.TaskNotCancelable(detail).failure()
    @spec.PushNotificationNotSupported(detail) =>
      @spec.PushNotificationNotSupported(detail).failure()
    @spec.UnsupportedOperation(detail) =>
      @spec.UnsupportedOperation(detail).failure()
    @spec.ContentTypeNotSupported(detail) =>
      @spec.ContentTypeNotSupported(detail).failure()
    @spec.InvalidAgentResponse(detail) =>
      @spec.InvalidAgentResponse(detail).failure()
    @spec.ExtendedAgentCardNotConfigured(detail) =>
      @spec.ExtendedAgentCardNotConfigured(detail).failure()
    @spec.ExtensionSupportRequired(detail) =>
      @spec.ExtensionSupportRequired(detail).failure()
    @spec.VersionNotSupported(detail) =>
      @spec.VersionNotSupported(detail).failure()
    @spec.InvalidRequest(detail) => @spec.InvalidRequest(detail).failure()
    @spec.InvalidParams(detail) => @spec.InvalidParams(detail).failure()
    _ =>
      { code: @moonjrpc.internal_error, message: "Internal error", data: None, }
  }
}

///|
impl EventSink for Folding with fn emit(self, event) {
  match event {
    TaskMessage(_) => self.forward(event)
    TaskSnapshot(task) => {
      self.task = task
      self.published = true
      self.server.record(task, event)
      self.forward(event)
    }
    StatusChange(update) => {
      self.announce()
      self.task = { ..self.task, status: update.status, }
      self.server.record(self.task, event)
      self.forward(event)
    }
    ArtifactChunk(update) => {
      self.announce()
      self.task = self.task.taking(update.artifact, update.append)
      self.server.record(self.task, event)
      self.forward(event)
    }
  }
}

///|
/// Hand an event to whoever is watching. A watcher that has gone away is not the task's problem,
/// so a failed delivery leaves the run going.
async fn Folding::forward(self : Folding, event : StreamEvent) -> Unit noraise {
  self.out.emit(event) catch {
    _ => ()
  }
}

///|
/// Make sure the task exists for the watchers before anything about it is said.
async fn Folding::announce(self : Folding) -> Unit noraise {
  if !self.published {
    self.published = true
    let snapshot = StreamEvent::TaskSnapshot(self.task)
    self.server.record(self.task, snapshot)
    self.forward(snapshot)
  }
}

///|
/// Put `task` where the store keeps it and hand `event` to the task's log and its push
/// registrations.
async fn Server::record(
  self : Server,
  task : Task,
  event : StreamEvent,
) -> Unit noraise {
  self.state.store.put(task)
  let log = match self.state.logs.get(task.id) {
    Some(log) => log
    None => {
      let log = TaskLog::new()
      self.state.logs[task.id] = log
      log
    }
  }
  log.events.push(event)
  if event.is_final() {
    log.open = false
  }
  for config in self.push_configs(task.id) {
    self.state.notifier.notify(config, event) catch {
      _ => ()
    }
  }
}

///|
/// The push registrations a task has, empty when it has none.
fn Server::push_configs(
  self : Server,
  task_id : String,
) -> Array[TaskPushConfig] {
  match self.state.push.get(task_id) {
    Some(configs) => configs
    None => []
  }
}

///|
/// Refuse the request when the card requires an extension the caller did not declare.
fn Server::gate(
  self : Server,
  declared : Array[String],
) -> Unit raise @moonjrpc.Failed {
  for extension in self.state.card.capabilities.extensions {
    if extension.required && !declared.contains(extension.uri) {
      raise @spec.ExtensionSupportRequired(extension.uri).as_failed()
    }
  }
}

///|
/// The `historyLength` a reply uses: what the caller asked for, else the server's own cap.
fn Server::history(self : Server, asked : Int32?) -> Int32? {
  match asked {
    Some(n) => Some(n)
    None =>
      if self.state.config.history_limit > 0 {
        Some(self.state.config.history_limit)
      } else {
        None
      }
  }
}

///|
/// Check the request against the store and this agent's card, and settle which task it works on.
fn Server::prepare(
  self : Server,
  request : SendMessageRequest,
) -> Prepared raise @moonjrpc.Failed {
  let message = request.message
  if message.parts.length() == 0 {
    raise @spec.InvalidParams("a message needs at least one part").as_failed()
  }
  if self.state.config.refuse_unknown_media {
    for part in message.parts {
      match part.media_type() {
        Some(media_type) =>
          if !self.state.card.accepts(media_type) {
            raise @spec.ContentTypeNotSupported(media_type).as_failed()
          }
        None => ()
      }
    }
  }
  let configuration = request.configuration.unwrap_or(
    SendMessageConfig::waiting(),
  )
  match message.task_id {
    Some(task_id) => {
      let previous = match self.state.store.get(task_id) {
        Some(task) => task
        None => raise @spec.TaskNotFound(task_id).as_failed()
      }
      if previous.status.state.terminal() {
        raise @spec.UnsupportedOperation(
          "task \{task_id} has finished and takes no more messages",
        ).as_failed()
      }
      match message.context_id {
        Some(context_id) =>
          if context_id != previous.context_id {
            raise @spec.InvalidParams(
              "contextId \{context_id} does not belong to task \{task_id}",
            ).as_failed()
          }
        None => ()
      }
      // Section 3.4.3: a message that names only the task inherits the task's context.
      let message = message.in_task(task_id, previous.context_id)
      let task = previous
        .saying(message)
        .with_state_at(Working, self.state.clock)
      { task, previous: Some(previous), configuration, }
    }
    None => {
      let context_id = message.context_id.unwrap_or(self.mint())
      let task_id = self.mint()
      let message = message.in_task(task_id, context_id)
      let task = Task::new_at(task_id, context_id, self.state.clock)
        .saying(message)
        .with_state_at(Submitted, self.state.clock)
      { task, previous: None, configuration, }
    }
  }
}

///|
/// Run the agent on `prepared`, folding its events into the task.
async fn Server::work(
  self : Server,
  prepared : Prepared,
  out : &EventSink,
  headers : Array[(String, String)],
) -> Folding raise @moonjrpc.Failed {
  let folding = Folding::{
    server: self,
    task: prepared.task,
    published: false,
    out,
  }
  let context : RequestContext = {
    message: prepared.task.history[prepared.task.history.length() - 1],
    task_id: prepared.task.id,
    context_id: prepared.task.context_id,
    task: prepared.previous,
    headers,
  }
  let outcome = try {
    self.state.executor.execute(context, folding)
    None
  } catch {
    error => Some(error)
  }
  match outcome {
    None => ()
    Some(error) => {
      // A run that blew up still owes the watchers a terminal state.
      folding.announce()
      let update = TaskStatusUpdate::{
        task_id: folding.task.id,
        context_id: folding.task.context_id,
        status: TaskStatus::recorded_at(Failed, self.state.clock),
        metadata: None,
      }
      folding.task = { ..folding.task, status: update.status, }
      self.record(folding.task, StatusChange(update))
      folding.forward(StatusChange(update))
      raise @moonjrpc.Failed(failure_of(error))
    }
  }
  folding
}
