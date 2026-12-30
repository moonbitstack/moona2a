// Reusable in-process A2A TCK agent covering core lifecycle, streaming, artifacts and errors.

///|
pub struct TckAgent {
  mut artifacts : Int64
}

///|
pub fn TckAgent::new() -> TckAgent {
  { artifacts: 0L, }
}

///|
fn TckAgent::next_artifact(self : TckAgent) -> String {
  self.artifacts = self.artifacts + 1L
  "tck-artifact-\{self.artifacts}"
}

///|
pub impl @moona2a.Executor for TckAgent with fn execute(self, context, out) {
  let id = context.message.message_id
  if id.has_prefix("tck-message") {
    out.emit(context.replying([@moona2a.Part::text("Direct message")]))
    return
  }
  if id.has_prefix("tck-input-required") {
    out.emit(context.status(@moona2a.TaskState::InputRequired))
    return
  }
  if id.has_prefix("tck-auth-required") {
    out.emit(context.status(@moona2a.TaskState::AuthRequired))
    return
  }
  if id.has_prefix("tck-reject") {
    out.emit(context.status(@moona2a.TaskState::Rejected))
    return
  }
  if id.has_prefix("tck-chunked") {
    out.emit(context.status(@moona2a.TaskState::Working))
    let aid = self.next_artifact()
    out.emit(
      context.artifact(
        @moona2a.Artifact::text(aid, "part-1 "),
        append=true,
        last_chunk=false,
      ),
    )
    out.emit(
      context.artifact(
        @moona2a.Artifact::text(aid, "part-2"),
        append=true,
        last_chunk=true,
      ),
    )
    out.emit(context.status(@moona2a.TaskState::Completed))
    return
  }
  out.emit(context.status(@moona2a.TaskState::Working))
  out.emit(
    context.artifact(@moona2a.Artifact::text(self.next_artifact(), "ok")),
  )
  out.emit(context.status(@moona2a.TaskState::Completed))
}

///|
pub impl @moona2a.Executor for TckAgent with fn cancel(self, task_id) {
  ignore(self)
  ignore(task_id)
}

///|
pub extend TckAgent with @moona2a.Executor::{execute, cancel}

///|
/// Build an `AgentCard` declaring JSON-RPC, HTTP+JSON REST and gRPC bindings.
pub fn tck_card(base_url : String) -> @moona2a.AgentCard {
  let card = @moona2a.AgentCard::new(
    "tck-agent",
    "In-process A2A TCK conformance agent",
    "1.0.0",
    base_url,
    [
      @moona2a.AgentSkill::new("tck", "TCK", "answers conformance scenarios", [
        "tck",
      ]),
    ],
  ).capable(@moona2a.AgentCapabilities::streaming_and_push())
  {
    ..card,
    supported_interfaces: [
      @moona2a.AgentInterface::json_rpc(base_url, protocol_version="1.0"),
      @moona2a.AgentInterface::http_json(base_url, protocol_version="1.0"),
      @moona2a.AgentInterface::grpc(base_url, protocol_version="1.0"),
    ],
  }
}

///|
/// Build a TCK `Server` with memory store, fixed clock and strict media checking.
pub fn tck_server(base_url : String) -> @moona2a.Server {
  let store = @moona2a.MemoryStore::new()
  @moona2a.Server::new(TckAgent::new(), tck_card(base_url))
  .storing(store)
  .with_clock(@moona2a.Clock::fixed(1700000000000L))
  .under({ ..@moona2a.ServerConfig::new(), refuse_unknown_media: true, })
}
