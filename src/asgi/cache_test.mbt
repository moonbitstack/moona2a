// Tests for dual .well-known discovery paths, ETag 304 conditional requests and moonknob Options.

///|
async fn get_path(
  app : @moonasgi.AsgiApp,
  path : String,
  headers~ : Array[(String, String)] = [],
) -> (Int32, Array[(String, String)], Bytes) {
  let scope = scope_of("GET", path, headers)
  let mut sent_req = false
  let receive : @moonasgi.Receive = fn() {
    if sent_req {
      @spec.HttpDisconnect
    } else {
      sent_req = true
      @spec.HttpRequest(body=b"", more_body=false)
    }
  }
  let mut status = 0
  let out_headers : Array[(String, String)] = []
  let mut body = b""
  let send : @moonasgi.Send = fn(msg) {
    match msg {
      @spec.HttpResponseStart(status=s, headers=h, ..) => {
        status = s
        for pair in h {
          out_headers.push(pair)
        }
      }
      @spec.HttpResponseBody(body=b, ..) => body = body.add(b)
      _ => ()
    }
  }
  app(scope, receive, send)
  (status, out_headers, body)
}

///|
async test "asgi: serves both .well-known paths and returns 304 on matching ETag" {
  let exec = @moona2a.CallableExecutor::new(run=fn(_ctx, _out) { () }, stop=fn(
    _id,
  ) {
    ()
  })
  let card = @moona2a.AgentCard::new(
    "dual",
    "test",
    "1.0.0",
    "http://example.com",
    [],
  )
  let server = @moona2a.Server::new(exec, card)
  let opts = @asgi.Options::resolve(cache_seconds=120)
  assert_eq(opts.cache_seconds, 120)
  let app = @asgi.to_asgi(server, options=opts)
  let (s1, h1, b1) = get_path(app, @moona2a.card_path)
  let (s2, _, b2) = get_path(app, @moona2a.legacy_card_path)
  assert_eq(s1, 200)
  assert_eq(s2, 200)
  assert_eq(b1, b2)
  let mut etag = ""
  for pair in h1 {
    if pair.0 == "etag" {
      etag = pair.1
    }
  }
  assert_true(etag != "")
  let (s3, _, b3) = get_path(app, @moona2a.card_path, headers=[
    ("If-None-Match", etag),
  ])
  assert_eq(s3, 304)
  assert_eq(b3.length(), 0)
  let (s4, _, _) = get_path(app, @moona2a.legacy_card_path, headers=[
    ("if-none-match", "W/\{etag}"),
  ])
  assert_eq(s4, 304)
}
