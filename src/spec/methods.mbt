// The methods an A2A endpoint answers.

///|
/// Every method of the JSON-RPC binding.
#derive(Eq, @debug.Debug)
pub(all) enum Method {
  SendMessage
  SendStreamingMessage
  GetTask
  ListTasks
  CancelTask
  SubscribeToTask
  CreatePushConfig
  GetPushConfig
  ListPushConfigs
  DeletePushConfig
  GetExtendedCard
}

///|
/// The name the method goes by on the wire: PascalCase, as section 9.1 requires.
pub fn Method::name(self : Method) -> String {
  match self {
    SendMessage => "SendMessage"
    SendStreamingMessage => "SendStreamingMessage"
    GetTask => "GetTask"
    ListTasks => "ListTasks"
    CancelTask => "CancelTask"
    SubscribeToTask => "SubscribeToTask"
    CreatePushConfig => "CreateTaskPushNotificationConfig"
    GetPushConfig => "GetTaskPushNotificationConfig"
    ListPushConfigs => "ListTaskPushNotificationConfigs"
    DeletePushConfig => "DeleteTaskPushNotificationConfig"
    GetExtendedCard => "GetExtendedAgentCard"
  }
}

///|
/// Every method of the protocol, in the order section 3.1 lists them.
pub fn Method::all() -> Array[Method] {
  [
    SendMessage,
    SendStreamingMessage,
    GetTask,
    ListTasks,
    CancelTask,
    SubscribeToTask,
    CreatePushConfig,
    GetPushConfig,
    ListPushConfigs,
    DeletePushConfig,
    GetExtendedCard,
  ]
}

///|
/// The method that goes by `name`, when it is one of the protocol's.
pub fn Method::from_name(name : String) -> Method? {
  Method::all().iter().find_first(candidate => candidate.name() == name)
}

///|
/// Whether the answer to this method is a stream of events rather than a single body.
pub fn Method::streams(self : Method) -> Bool {
  match self {
    SendStreamingMessage | SubscribeToTask => true
    _ => false
  }
}

///|
/// Whether `name` is one of the methods whose answer is a stream, for a transport that has to
/// decide before reading the whole request.
pub fn is_streaming_method(name : String) -> Bool {
  match Method::from_name(name) {
    Some(candidate) => candidate.streams()
    None => false
  }
}

///|
/// The parameters of a call as an object. A call with no parameters reads as an empty one, so a
/// method that needs nothing can still be called.
pub fn params_object(
  params : Json?,
) -> Map[String, Json] raise @moonjrpc.Failed {
  match params {
    Some(Object(fields)) => fields
    None => Map([])
    _ => raise InvalidParams("params must be an object").as_failed()
  }
}

///|
/// Read a request object out of a call's parameters. Parameters that do not decode are the
/// caller's mistake, so they come back as `InvalidParams` naming the path that would not read.
pub fn[A : @json.FromJson] decode(params : Json?) -> A raise @moonjrpc.Failed {
  let json = params.unwrap_or(Json::null())
  @json.from_json(json) catch {
    @json.JsonDecodeError((path, reason)) =>
      raise InvalidParams("\{path}: \{reason}").as_failed()
  }
}

///|
pub extend Method with Eq::{not_equal, equal}

///|
pub extend Method with @debug.Debug::{to_repr}
