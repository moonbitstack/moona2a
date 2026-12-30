// JSON-RPC / binding-agnostic dispatch for `Server`: `answer`, `answer_stream`, `invoke`,
// `invoke_stream`, version negotiation and extension gating.

///|
/// Answer one body of JSON-RPC, as a body. The answer is `None` when the body was a notification
/// and nothing goes back.
///
/// `extensions` are the extension URIs the caller declared for this request — the values of the
/// `A2A-Extensions` header, in the JSON-RPC binding. An extension the card requires that is not
/// among them is refused.
pub async fn Server::answer(
  self : Server,
  body : StringView,
  extensions? : Array[String],
  version? : String,
  headers? : Array[(String, String)],
) -> String? {
  let table = self.table(
    extensions.unwrap_or([]),
    version,
    headers.unwrap_or([]),
  )
  table.body(body)
}

///|
/// Answer one body of JSON-RPC, handing every reply to `out` as it is ready. A streaming method
/// produces one reply per event; everything else produces exactly one.
pub async fn Server::answer_stream(
  self : Server,
  body : StringView,
  out : &ReplySink,
  extensions? : Array[String],
  version? : String,
  headers? : Array[(String, String)],
) -> Unit {
  let request = @moonjson.loads(body, flavor=@moonjson.strict) catch {
    _ => {
      out.reply(@moonjrpc.Message::unreadable()) catch {
        _ => ()
      }
      return
    }
  }
  let message : @moonjrpc.Message = @json.from_json(request) catch {
    _ => {
      out.reply(@moonjrpc.Message::invalid(request)) catch {
        _ => ()
      }
      return
    }
  }
  match message {
    Call(id~, name~, params~) =>
      if Method::from_name(name) is Some(rpc) && rpc.streams() {
        let broadcast : Broadcast = { id, out, }
        self.invoke_stream(
          rpc,
          broadcast,
          params?,
          extensions?,
          version?,
          headers?,
        ) catch {
          error =>
            out.reply(
              @moonjrpc.Message::Refusal(id~, failure=failure_of(error)),
            ) catch {
              _ => ()
            }
        }
      } else {
        let answer = self
          .table(extensions.unwrap_or([]), version, headers.unwrap_or([]))
          .answer(message)
        match answer {
          Some(reply) => out.reply(reply) catch { _ => () }
          None => ()
        }
      }
    Notice(..) | Reply(_) | Refusal(_) => ()
  }
}

///|
/// The method this request asks for, so a transport can decide whether its answer is a stream
/// before reading the whole body.
pub fn request_method(body : StringView) -> String? {
  let request = @moonjson.loads(body, flavor=@moonjson.strict) catch {
    _ => return None
  }
  match request {
    Object(fields) =>
      match fields.get("method") {
        Some(String(name)) => Some(name)
        _ => None
      }
    _ => None
  }
}

///|
/// The table of methods the non-streaming side answers.
fn Server::table(
  self : Server,
  extensions : Array[String],
  version : String?,
  headers : Array[(String, String)],
) -> @moonjrpc.Methods {
  let methods = @moonjrpc.Methods::new()
  for
    rpc in [
      @spec.SendMessage,
      @spec.CancelTask,
      @spec.GetTask,
      @spec.ListTasks,
      @spec.CreatePushConfig,
      @spec.GetPushConfig,
      @spec.ListPushConfigs,
      @spec.DeletePushConfig,
      @spec.GetExtendedCard,
    ] {
    methods.call(rpc.name(), async fn(params) {
      self.invoke(rpc, params?, extensions~, version?, headers~)
    })
  }
  methods
}

///|
/// Answer one call of `rpc` as any binding hands it over: the parameters are the JSON form of
/// the request message and the result is the JSON form of the reply.
pub async fn Server::invoke(
  self : Server,
  rpc : Method,
  params? : Json,
  extensions? : Array[String],
  version? : String,
  headers? : Array[(String, String)],
) -> Json raise @moonjrpc.Failed {
  self.enter(extensions.unwrap_or([]), version)
  match rpc {
    @spec.SendMessage => self.on_send(params, headers.unwrap_or([]))
    @spec.CancelTask => self.on_cancel(params)
    @spec.GetTask => self.on_get(params)
    @spec.ListTasks => self.on_list(params)
    @spec.CreatePushConfig => self.on_push_create(params)
    @spec.GetPushConfig => self.on_push_get(params)
    @spec.ListPushConfigs => self.on_push_list(params)
    @spec.DeletePushConfig => self.on_push_delete(params)
    @spec.GetExtendedCard => self.on_extended_card(params)
    SendStreamingMessage | SubscribeToTask =>
      raise @spec.UnsupportedOperation("\{rpc.name()} answers with a stream").as_failed()
  }
}

///|
/// Answer a streaming method, handing each event to `out` as it happens: `SendStreamingMessage`
/// works the message, `SubscribeToTask` joins a running task.
pub async fn Server::invoke_stream(
  self : Server,
  rpc : Method,
  out : &EventSink,
  params? : Json,
  extensions? : Array[String],
  version? : String,
  headers? : Array[(String, String)],
) -> Unit raise @moonjrpc.Failed {
  try {
    self.enter(extensions.unwrap_or([]), version)
    match rpc {
      SendStreamingMessage => {
        let request : SendMessageRequest = decode(params)
        let prepared = self.prepare(request)
        self.remember_inline_push(prepared.task, prepared.configuration.push)
        self.work(prepared, out, headers.unwrap_or([])) |> ignore
      }
      SubscribeToTask => self.follow(params, out)
      _ =>
        raise @spec.UnsupportedOperation("\{rpc.name()} answers with one reply").as_failed()
    }
  } catch {
    error => raise @moonjrpc.Failed(failure_of(error))
  }
}

///|
/// The check every method makes before doing anything else: the version this interface serves, and
/// the extensions the card requires.
fn Server::enter(
  self : Server,
  extensions : Array[String],
  version : String?,
) -> Unit raise @moonjrpc.Failed {
  self.accept_version(version)
  self.gate(extensions)
}

///|
/// Serve the version the caller asked for, or refuse. Section 3.6.2: an empty value means 0.3, and
/// patch numbers do not count when versions are compared.
fn Server::accept_version(
  self : Server,
  version : String?,
) -> Unit raise @moonjrpc.Failed {
  ignore(self)
  let asked = match version {
    None => return
    Some(text) => if text == "" { "0.3" } else { text }
  }
  if major_minor(asked) != protocol_version {
    raise @spec.VersionNotSupported(asked).as_failed()
  }
}

///|
/// The `Major.Minor` part of a version string, which is all that negotiation looks at.
fn major_minor(version : String) -> String {
  guard version.find(".") is Some(first) else { return version }
  let rest = version.exact_view(start=first + 1, end=version.length())
  guard rest.find(".") is Some(second) else { return version }
  version.exact_view(start=0, end=first + 1 + second).to_owned()
}
