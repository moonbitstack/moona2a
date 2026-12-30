// Run the same TCK suite in-process across JSON-RPC, HTTP+JSON REST and gRPC codec bindings.

///|
struct RpcLoopback {
  server : @moona2a.Server
}

///|
priv struct FrameForward {
  out : &@moona2a.ReplySink
}

///|
impl @moona2a.ReplySink for FrameForward with fn reply(self, msg) {
  self.out.reply(msg)
}

///|
impl @moona2a.Transport for RpcLoopback with fn exchange(self, msg) {
  let raw = @moonjson.dumps(msg.to_json())
  match self.server.answer(raw) {
    Some(reply) =>
      @json.from_json(@moonjson.loads(reply, flavor=@moonjson.strict))
    None => fail("unexpected empty JSON-RPC reply")
  }
}

///|
impl @moona2a.Transport for RpcLoopback with fn stream(self, msg, out) {
  let raw = @moonjson.dumps(msg.to_json())
  self.server.answer_stream(raw, FrameForward::{ out, })
}

///|
impl @moona2a.Transport for RpcLoopback with fn discover(self) {
  self.server.card_json()
}

///|
struct GrpcLoopback {
  server : @moona2a.Server
}

///|
priv struct GrpcSink {
  id : @moonjrpc.Id
  reply_type : String
  out : &@moona2a.ReplySink
}

///|
impl @moona2a.EventSink for GrpcSink with fn emit(self, event) {
  let bytes = @grpc.encode(self.reply_type, event.to_json())
  let back = @grpc.decode(self.reply_type, bytes)
  self.out.reply(@moonjrpc.Message::Reply(id=self.id, result=back))
}

///|
impl @moona2a.Transport for GrpcLoopback with fn exchange(self, msg) {
  guard msg is Call(id~, name~, params~) else {
    raise @moona2a.Refused::InvalidRequest("expected call")
  }
  guard @moona2a.Method::from_name(name) is Some(rpc) else {
    raise @moona2a.Refused::UnsupportedOperation("unknown method: \{name}")
  }
  let (req_t, rep_t) = @grpc.types_of(rpc)
  let req_bytes = @grpc.encode(req_t, params.unwrap_or(Json::object({})))
  let req_json = @grpc.decode(req_t, req_bytes)
  try {
    let ans = self.server.invoke(rpc, params=req_json)
    let shown = if ans is Null { Json::object({}) } else { ans }
    let rep_bytes = @grpc.encode(rep_t, shown)
    let rep_json = @grpc.decode(rep_t, rep_bytes)
    @moonjrpc.Message::Reply(id~, result=rep_json)
  } catch {
    err => @moonjrpc.Message::Refusal(id~, failure=@moona2a.failure_of(err))
  }
}

///|
impl @moona2a.Transport for GrpcLoopback with fn stream(self, msg, out) {
  guard msg is Call(id~, name~, params~) else {
    raise @moona2a.Refused::InvalidRequest("expected call")
  }
  guard @moona2a.Method::from_name(name) is Some(rpc) else {
    raise @moona2a.Refused::UnsupportedOperation("unknown method: \{name}")
  }
  let (req_t, rep_t) = @grpc.types_of(rpc)
  let req_bytes = @grpc.encode(req_t, params.unwrap_or(Json::object({})))
  let req_json = @grpc.decode(req_t, req_bytes)
  self.server.invoke_stream(
    rpc,
    GrpcSink::{ id, reply_type: rep_t, out, },
    params=req_json,
  ) catch {
    err =>
      out.reply(
        @moonjrpc.Message::Refusal(id~, failure=@moona2a.failure_of(err)),
      )
  }
}

///|
impl @moona2a.Transport for GrpcLoopback with fn discover(self) {
  self.server.card_json()
}

///|
async test "tck: JSON-RPC loopback passes all conformance checks" {
  let server = @conformance.tck_server("http://tck.local")
  let report = @conformance.run_suite(
    "jsonrpc",
    @moona2a.Client::new(RpcLoopback::{ server, }),
  )
  assert_eq(report.passed, 10)
}

///|
async test "tck: gRPC protobuf loopback passes all conformance checks" {
  let server = @conformance.tck_server("http://tck.local")
  let report = @conformance.run_suite(
    "grpc",
    @moona2a.Client::new(GrpcLoopback::{ server, }),
  )
  assert_eq(report.passed, 10)
}

///|
async test "tck: HTTP+JSON REST card discovery serves both well-known paths" {
  let server = @conformance.tck_server("http://tck.local")
  let app = @asgi.to_asgi(server)
  for path in [@moona2a.card_path, @moona2a.legacy_card_path] {
    let mut status = 0
    let body : Array[Bytes] = []
    let scope = @spec.Http({
      http_version: "1.1",
      http_method: "GET",
      scheme: "http",
      path,
      raw_path: Some(@utf8.encode(path)),
      query_string: b"",
      root_path: "",
      headers: [],
      client: None,
      server: None,
      asgi: @moonasgi.AsgiVersion::http(),
      extensions: {
        tls: None,
        http_response_push: false,
        http_response_trailers: false,
        http_response_pathsend: false,
        http_response_zerocopysend: false,
        http_response_early_hint: false,
        http_response_debug: false,
        http_response_informational: false,
        websocket_http_response: false,
        webtransport: false,
        custom: Map([]),
      },
      state: Map([]),
    })
    let receive : @moonasgi.Receive = fn() {
      @spec.HttpRequest(body=b"", more_body=false)
    }
    let send : @moonasgi.Send = fn(ev) {
      match ev {
        @spec.HttpResponseStart(status=s, ..) => status = s
        @spec.HttpResponseBody(body=chunk, ..) => body.push(chunk)
        _ => ()
      }
    }
    app(scope, receive, send)
    assert_eq(status, 200)
    assert_true(body.length() > 0)
  }
}
