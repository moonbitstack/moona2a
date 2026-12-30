// The server side of the protocol: core types, configuration, builder methods and state.
// Request dispatch lives in `dispatch.mbt`; task lifecycle and handlers live in `lifecycle.mbt`
// and `handlers.mbt`.

///|
/// What an executor is given when it is asked to work a request: the message, the ids it belongs
/// to, and the task as it stands when the message continues one.
pub(all) struct RequestContext {
  message : Message
  task_id : String
  context_id : String
  task : Task?
  /// What the request carried outside the message: the headers of the call that started
  /// this run, in the binding's own spelling. Empty when the host has none to give.
  headers : Array[(String, String)]
}

///|
/// The event that moves this request's task to `state`.
pub fn RequestContext::status(
  self : RequestContext,
  state : TaskState,
) -> StreamEvent {
  StreamEvent::StatusChange(
    TaskStatusUpdate::of(self.task_id, self.context_id, state),
  )
}

///|
/// The event that hands this request's caller `artifact`, or more of one.
pub fn RequestContext::artifact(
  self : RequestContext,
  artifact : Artifact,
  append? : Bool,
  last_chunk? : Bool,
) -> StreamEvent {
  StreamEvent::ArtifactChunk(
    TaskArtifactUpdate::of(
      self.task_id,
      self.context_id,
      artifact,
      append=append.unwrap_or(false),
      last_chunk=last_chunk.unwrap_or(true),
    ),
  )
}

///|
/// A message this request's caller receives outside the task. An executor that says only this
/// answers with a message instead of opening a task.
pub fn RequestContext::replying(
  self : RequestContext,
  parts : Array[Part],
) -> StreamEvent {
  let message : Message = {
    message_id: self.task_id,
    role: Agent,
    parts,
    context_id: Some(self.context_id),
    task_id: Some(self.task_id),
    reference_task_ids: None,
    extensions: None,
    metadata: None,
  }
  StreamEvent::TaskMessage(message)
}

///|
/// The agent behind a server. An implementation works a request by emitting events — status
/// changes, artifacts, or a message that answers without a task — and stops a task when asked.
pub(open) trait Executor {
  /// Work `ctx`, sending what happens to `out`. Emitting nothing and returning leaves the task in
  /// the state it was given.
  async fn execute(Self, RequestContext, &EventSink) -> Unit
  /// Stop the task with `task_id`. The server records the cancellation itself.
  async fn cancel(Self, String) -> Unit
}

///|
/// Where a server sends push notifications.
pub(open) trait Notifier {
  /// Post `event` to `config`'s webhook, authenticating as the configuration says.
  async fn notify(Self, TaskPushConfig, StreamEvent) -> Unit
}

///|
/// An executor built from two functions, for the common case of one agent with no state of its own.
pub struct CallableExecutor {
  run : async (RequestContext, &EventSink) -> Unit
  stop : async (String) -> Unit
}

///|
/// An executor that works requests with `run` and stops tasks with `stop`.
pub fn CallableExecutor::new(
  run~ : async (RequestContext, &EventSink) -> Unit,
  stop~ : async (String) -> Unit,
) -> CallableExecutor {
  { run, stop, }
}

///|
pub impl Executor for CallableExecutor with fn execute(self, ctx, out) {
  (self.run)(ctx, out)
}

///|
pub impl Executor for CallableExecutor with fn cancel(self, task_id) {
  (self.stop)(task_id)
}

///|
/// The protocol version this library speaks, as a client writes it in `A2A-Version`.
pub let protocol_version : String = "1.0"

///|
/// The defaults a server runs with.
#derive(Eq, @debug.Debug)
pub(all) struct ServerConfig {
  /// How many messages a reply brings back when the caller asks for no particular number. 0 means
  /// the whole history, which is what the specification leaves to the implementation.
  history_limit : Int32
  /// How many tasks a page of `@spec.ListTasks` holds when the caller asks for no particular number.
  page_size : Int32
  /// The largest page a caller may ask for; section 3.1.4 caps it at 100.
  max_page_size : Int32
  /// Whether a part naming a media type the card does not offer is refused with
  /// `@spec.ContentTypeNotSupported`.
  refuse_unknown_media : Bool
  /// Whether webhook push URLs targeting loopback hosts are permitted (default `false`).
  allow_loopback_push : Bool
}

///|
/// A server that brings back the whole history, 50 tasks to a page, and no more than 100.
pub fn ServerConfig::new() -> ServerConfig {
  {
    history_limit: 0,
    page_size: 50,
    max_page_size: 100,
    refuse_unknown_media: false,
    allow_loopback_push: false,
  }
}

///|
/// Resolve a `ServerConfig` using `@moonknob.Merge` arbitration (`Preset < Config < Flat`).
#callsite(autofill(loc))
pub fn ServerConfig::resolve(
  config? : ServerConfig,
  history_limit? : Int32,
  page_size? : Int32,
  max_page_size? : Int32,
  refuse_unknown_media? : Bool,
  allow_loopback_push? : Bool,
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[ServerConfig] = Ignore,
  loc~ : SourceLoc,
) -> ServerConfig {
  let preset = ServerConfig::new()
  let base = config.unwrap_or(preset)
  let merge = @moonknob.Merge::new(wins)
  let merged : ServerConfig = {
    history_limit: merge.pick(
      "history_limit",
      base.history_limit,
      history_limit,
    ),
    page_size: merge.pick("page_size", base.page_size, page_size),
    max_page_size: merge.pick(
      "max_page_size",
      base.max_page_size,
      max_page_size,
    ),
    refuse_unknown_media: merge.pick(
      "refuse_unknown_media",
      base.refuse_unknown_media,
      refuse_unknown_media,
    ),
    allow_loopback_push: merge.pick(
      "allow_loopback_push",
      base.allow_loopback_push,
      allow_loopback_push,
    ),
  }
  merge.settle(clash, base, merged, "ServerConfig::resolve", loc~)
}

///|
/// Where a server's tasks live: a store it owns, or one the host keeps and it borrows.
priv enum Store {
  Owned(MemoryStore)
  Borrowed(&TaskStore)
}

///|
fn Store::get(self : Store, id : String) -> Task? {
  match self {
    Owned(store) => store.get(id)
    Borrowed(store) => store.get(id)
  }
}

///|
fn Store::put(self : Store, task : Task) -> Unit {
  match self {
    Owned(store) => store.put(task)
    Borrowed(store) => store.put(task)
  }
}

///|
fn Store::all(self : Store) -> Array[Task] {
  match self {
    Owned(store) => store.all()
    Borrowed(store) => store.all()
  }
}

///|
/// Where a server's push notifications go: nowhere, or a notifier the host keeps.
priv enum Notice {
  Nowhere
  Given(&Notifier)
}

///|
async fn Notice::notify(
  self : Notice,
  config : TaskPushConfig,
  event : StreamEvent,
) -> Unit {
  match self {
    Nowhere => ()
    Given(notifier) => notifier.notify(config, event)
  }
}

///|
/// Everything a server mutates. Held behind the `Server` handle so a handler that captured the
/// handle sees the same maps as the one that made it.
struct ServerState {
  store : Store
  executor : &Executor
  notifier : Notice
  card : AgentCard
  config : ServerConfig
  clock : Clock
  push : Map[String, Array[TaskPushConfig]]
  logs : Map[String, TaskLog]
  /// Task and message ids are the server's to mint; a counter keeps them unique in a process and
  /// the clock in front of it keeps them apart across restarts.
  minted : Array[Int64]
  /// Where a run goes when the caller asked not to wait. Set by the host with `attach`.
  mut group : @async.TaskGroup[Unit]?
  /// The card a caller sees after authenticating, when the agent has one.
  mut extended : AgentCard?
}

///|
/// An A2A endpoint: it holds the agent, the store and the card, and answers the protocol's
/// methods.
pub struct Server {
  state : ServerState
}

///|
/// A server for `executor` and `card`, keeping tasks in its own memory and sending no
/// notifications.
pub fn Server::new(executor : &Executor, card : AgentCard) -> Server {
  {
    state: {
      store: Owned(MemoryStore::new()),
      executor,
      notifier: Nowhere,
      card,
      config: ServerConfig::new(),
      clock: Clock::system(),
      push: Map([]),
      logs: Map([]),
      minted: [0L],
      group: None,
      extended: None,
    },
  }
}

///|
/// A server over the given store, notifier and configuration.
pub fn Server::configured(
  executor~ : &Executor,
  card~ : AgentCard,
  store~ : &TaskStore,
  notifier~ : &Notifier,
  config~ : ServerConfig,
  clock? : Clock,
) -> Server {
  {
    state: {
      store: Borrowed(store),
      executor,
      notifier: Given(notifier),
      card,
      config,
      clock: clock.unwrap_or(Clock::system()),
      push: Map([]),
      logs: Map([]),
      minted: [0L],
      group: None,
      extended: None,
    },
  }
}

///|
/// The same server using an explicit `clock` for deterministic timestamps and minted ids.
pub fn Server::with_clock(self : Server, clock : Clock) -> Server {
  { state: { ..self.state, clock, }, }
}

///|
/// The same server, keeping its tasks in `store`.
pub fn Server::storing(self : Server, store : &TaskStore) -> Server {
  { state: { ..self.state, store: Borrowed(store), }, }
}

///|
/// The same server, sending its push notifications through `notifier`.
pub fn Server::notifying(self : Server, notifier : &Notifier) -> Server {
  { state: { ..self.state, notifier: Given(notifier), }, }
}

///|
/// The same server under `config`.
pub fn Server::under(self : Server, config : ServerConfig) -> Server {
  { state: { ..self.state, config, }, }
}

///|
/// Let the server start runs in `group` when a caller asks not to wait.
pub fn Server::attach(self : Server, group : @async.TaskGroup[Unit]) -> Server {
  self.state.group = Some(group)
  self
}

///|
/// The same server, handing an authenticated caller `card` instead of the public one.
pub fn Server::with_extended_card(self : Server, card : AgentCard) -> Server {
  self.state.extended = Some(card)
  self
}

///|
/// The card this server publishes.
pub fn Server::card(self : Server) -> AgentCard {
  self.state.card
}

///|
/// The public card as the well-known document serves it.
pub fn Server::card_json(self : Server) -> Json {
  self.state.card.to_json()
}

///|
/// A fresh identifier, unique within this server and unlikely to collide with another's.
fn Server::mint(self : Server) -> String {
  self.state.minted[0] = self.state.minted[0] + 1L
  let stamp = self.state.clock.now_ms()
  "a2a-\{stamp}-\{self.state.minted[0]}"
}

///|
pub extend CallableExecutor with Executor::{execute, cancel}

///|
pub extend ServerConfig with Eq::{not_equal, equal}

///|
pub extend ServerConfig with @debug.Debug::{to_repr}
