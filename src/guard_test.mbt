// Tests for Wave A1 SOTA capabilities: MIME negotiation, Schema validation, DID/JWS card
// signing & verification, typed SecurityScheme & auth-required handshake, SSRF guard, DPoP
// replay protection, explicit Clock, ErrorClassified, @moonknob ServerConfig and AsyncTaskStore.

///|
test "negotiate: RFC 9110 media matching and mode intersection" {
  assert_true(@moona2a.match_media("text/*", "text/plain; charset=utf-8"))
  assert_true(@moona2a.match_media("*/*", "application/json"))
  assert_true(@moona2a.match_media("IMAGE/PNG", "image/png"))
  assert_false(@moona2a.match_media("image/*", "text/plain"))
  assert_eq(
    @moona2a.negotiate_modes(["application/json", "image/*"], [
      "image/png", "text/plain", "application/json",
    ]),
    ["application/json", "image/png"],
  )
  let card = @moona2a.AgentCard::new("bot", "d", "1.0", "https://a.example", [])
  assert_eq(
    @moona2a.resolve_output_modes(card, ["application/pdf"]),
    ([] : Array[String]),
  )
  assert_eq(@moona2a.legacy_card_path, "/.well-known/agent.json")
  assert_eq(@moona2a.card_path, "/.well-known/agent-card.json")
}

///|
test "negotiate: validate_data_part enforces JSON Schema via moonschema" {
  let schema : Json = {
    "type": "object",
    "required": ["count"],
    "properties": { "count": { "type": "integer", "minimum": 1 } },
  }
  let ok_part = @moona2a.Part::data({ "count": 3 })
  @moona2a.validate_data_part(ok_part, schema)
  let bad_part = @moona2a.Part::data({ "count": 0 })
  let mut refused = false
  @moona2a.validate_data_part(bad_part, schema) catch {
    @moona2a.Refused::ContentTypeNotSupported(_) => refused = true
    _ => fail("expected ContentTypeNotSupported")
  }
  assert_true(refused)
  @moona2a.validate_data_part(@moona2a.Part::text("ignored"), schema)
}

///|
test "guard: SSRF guard blocks loopback, private, metadata and non-http URLs" {
  @moona2a.validate_push_url("https://hooks.example.com/a2a")
  @moona2a.validate_push_url("http://93.184.216.34:8080/hook")
  for
    bad in [
      "http://127.0.0.1/hook", "http://169.254.169.254/latest/meta-data/", "http://10.0.0.1/internal",
      "http://172.16.5.4/internal", "http://192.168.1.10/internal", "http://localhost:8080/hook",
      "http://sub.localhost/hook", "http://metadata.google.internal/computeMetadata/v1/",
      "ftp://hooks.example.com/hook", "http://[::1]/hook",
    ] {
    let mut blocked = false
    @moona2a.validate_push_url(bad) catch {
      @moona2a.Refused::InvalidParams(_) => blocked = true
      _ => fail("expected InvalidParams for \{bad}")
    }
    assert_true(blocked)
  }
}

///|
test "guard: ReplayGuard rejects duplicate or stale DPoP jti within window" {
  let guard_ = @moona2a.ReplayGuard::new(max_skew_sec=60L)
  assert_true(guard_.accept("jti-1", 1000L, now_sec=1010L))
  assert_false(guard_.accept("jti-1", 1000L, now_sec=1020L))
  assert_false(guard_.accept("jti-stale", 900L, now_sec=1010L))
  assert_false(guard_.accept("jti-future", 1200L, now_sec=1010L))
  assert_false(guard_.accept("", 1000L, now_sec=1010L))
  // After advancing past skew window, old entry is evicted and accepted again.
  assert_true(guard_.accept("jti-1", 1200L, now_sec=1205L))
}

///|
test "did: did:web URL resolution, traversal rejection and did:key decode" {
  assert_eq(
    @moona2a.did_web_url("did:web:example.com"),
    Some("https://example.com/.well-known/did.json"),
  )
  assert_eq(
    @moona2a.did_web_url("did:web:example.com:agents:alpha"),
    Some("https://example.com/agents/alpha/did.json"),
  )
  assert_eq(@moona2a.did_web_url("did:web:example.com:..:secret"), None)
  assert_eq(@moona2a.did_web_url("did:other:abc"), None)
  let decoded = @moona2a.parse_did_key(
    "did:key:z6MkhaXgBZDvotDkL5257faiztiGiC2QtKLGpbnnEGta2doK",
  )
  assert_true(decoded is Some(bytes) && bytes.length() >= 32)
  assert_eq(@moona2a.parse_did_key("did:web:example.com"), None)
}

///|
test "did: sign_agent_card and verify_agent_card detect any tampering" {
  let key = @jwt.mac(() => {
    @hmac.Hmac::new(b"test-card-signing-secret-key-32b", () => {
      @sha2.Hasher::new(kind=@sha2.Sha256)
    })
  })
  let card = @moona2a.AgentCard::new(
    "signed-agent",
    "verified",
    "1.0.0",
    "https://agent.example/rpc",
    [@moona2a.AgentSkill::new("s1", "S1", "d", ["t"])],
  )
  let signed = @moona2a.sign_agent_card(card, HS256, key, kid="k1")
  let checks = [@jwt.Check::new(HS256, key)]
  assert_true(@moona2a.verify_agent_card(signed, checks))
  let tampered = {
    ..signed,
    supported_interfaces: [
      @moona2a.AgentInterface::json_rpc(
        "https://evil.example/rpc",
        protocol_version="1.0",
      ),
    ],
  }
  assert_false(@moona2a.verify_agent_card(tampered, checks))
  assert_false(@moona2a.verify_agent_card(card, checks))
}

///|
test "security: SecurityScheme JSON roundtrip and auth-required step-up handshake" {
  let schemes : Array[@moona2a.SecurityScheme] = [
    ApiKey(name="x-api-key", location="header", description=Some("API key")),
    HttpBearer(bearer_format=Some("JWT"), description=None),
    OpenIdConnect(
      url="https://idp.example/.well-known/openid-configuration",
      description=None,
    ),
    MutualTls(description=Some("client cert")),
    Dpop(scheme="DPoP", description=Some("RFC 9449")),
  ]
  for scheme in schemes {
    let back : @moona2a.SecurityScheme = @json.from_json(scheme.to_json())
    assert_eq(back, scheme)
  }
  let clock = @moona2a.Clock::fixed(1700000000000L)
  let task = @moona2a.Task::new_at("t-auth", "c-auth", clock)
  let challenge = @moona2a.AuthChallenge::new(
    "DPoP",
    scopes=["tasks:write"],
    realm="a2a",
    dpop_nonce="nonce-1",
  )
  let paused = task.require_auth(challenge, clock)
  assert_true(paused.status.state == @moona2a.TaskState::AuthRequired)
  assert_true(paused.status.state.interrupted())
  let resumed = paused.resume_auth(clock)
  assert_true(resumed.status.state == @moona2a.TaskState::Working)
  let done = resumed.transition(@moona2a.TaskState::Completed, clock)
  let mut rejected = false
  try {
    let _ = done.transition(@moona2a.TaskState::Working, clock)
  } catch {
    @moona2a.Refused::UnsupportedOperation(_) => rejected = true
    _ => fail("expected UnsupportedOperation on terminal task")
  }
  assert_true(rejected)
}

///|
test "config: ServerConfig::resolve uses moonknob arbitration and ErrorClassified" {
  let base = @moona2a.ServerConfig::{
    history_limit: 5,
    page_size: 20,
    max_page_size: 80,
    refuse_unknown_media: false,
    allow_loopback_push: false,
  }
  let resolved = @moona2a.ServerConfig::resolve(
    config=base,
    page_size=40,
    refuse_unknown_media=true,
  )
  assert_eq(resolved.history_limit, 5)
  assert_eq(resolved.page_size, 40)
  assert_eq(resolved.max_page_size, 80)
  assert_true(resolved.refuse_unknown_media)
  let base_wins = @moona2a.ServerConfig::resolve(
    config=base,
    page_size=99,
    wins=Base,
  )
  assert_eq(base_wins.page_size, 20)
  assert_eq(
    @moona2a.Refused::TaskNotFound("x").error_class(),
    @moonward.ErrorClass::Refused,
  )
  assert_eq(
    @moona2a.Refused::InvalidAgentResponse("x").error_class(),
    @moonward.ErrorClass::Broken,
  )
}

///|
async test "astore: MemoryAsyncStore CAS, cursor pagination and event log replay" {
  let store = @moona2a.MemoryAsyncStore::new()
  let clock = @moona2a.Clock::fixed(1700000000000L)
  let t1 = @moona2a.Task::new_at("t1", "c1", clock)
  assert_true(store.cas(t1, expected_version=0L))
  assert_false(store.cas(t1, expected_version=0L))
  assert_eq(store.version("t1"), 1L)
  let t1_work = t1.transition(@moona2a.TaskState::Working, clock)
  assert_true(store.cas(t1_work, expected_version=1L))
  assert_eq(store.version("t1"), 2L)
  let c1 = store.append_event("t1", @moona2a.StreamEvent::TaskSnapshot(t1))
  let c2 = store.append_event(
    "t1",
    @moona2a.StreamEvent::StatusChange(
      @moona2a.TaskStatusUpdate::of("t1", "c1", @moona2a.TaskState::Working),
    ),
  )
  assert_eq(c1, 1L)
  assert_eq(c2, 2L)
  let replayed = store.read_events("t1", after_cursor=1L)
  assert_eq(replayed.length(), 1)
  assert_eq(replayed[0].0, 2L)
  let t2 = @moona2a.Task::new_at(
    "t2",
    "c1",
    @moona2a.Clock::fixed(1700000001000L),
  )
  store.put(t2)
  let p1 = store.list({ ..@moona2a.ListTasksQuery::all(), page_size: Some(1), })
  assert_eq(p1.tasks.length(), 1)
  assert_eq(p1.total_size, 2)
  assert_eq(p1.next_page_token, "1")
  let p2 = store.list({
    ..@moona2a.ListTasksQuery::all(),
    page_size: Some(1),
    page_token: Some("1"),
  })
  assert_eq(p2.tasks.length(), 1)
  assert_eq(p2.next_page_token, "")
}

///|
test "guard: prove_push_dpop and verify_push_dpop enforce RFC 9449 and replay window" {
  let seed = Bytes::make(32, b'\x42')
  let sk = @ed25519.PrivateKey::new(seed[:])
  let pk = sk.public()
  let pub_jwk = @jwk.Jwk::of_x509_key(@x509.Key::Ed25519(pk))
  let proof_tok = @moona2a.prove_push_dpop(
    htu="https://hooks.example.com/a2a?x=1#frag",
    alg=@jwt.Alg::EdDSA,
    signer=sk,
    pub_jwk~,
    iat_sec=1000L,
    jti="push-jti-1",
    access_token="push-at-secret",
    nonce="push-nonce-1",
  )
  let replay = @moona2a.ReplayGuard::new(max_skew_sec=60L)
  let verified = @moona2a.verify_push_dpop(
    proof_tok[:],
    htu="https://hooks.example.com/a2a",
    alg=@jwt.Alg::EdDSA,
    verifier=pk,
    now_sec=1010L,
    expected_jkt=pub_jwk.thumbprint(),
    access_token="push-at-secret",
    expected_nonce="push-nonce-1",
    replay~,
  )
  assert_eq(verified.htm, "POST")
  assert_eq(verified.htu, "https://hooks.example.com/a2a")
  assert_eq(verified.jti, "push-jti-1")
  // Replaying the same jti within the window must be rejected.
  let mut replayed = false
  ignore(
    @moona2a.verify_push_dpop(
      proof_tok[:],
      htu="https://hooks.example.com/a2a",
      alg=@jwt.Alg::EdDSA,
      verifier=pk,
      now_sec=1015L,
      replay~,
    ),
  ) catch {
    @dpop.Replay(..) => replayed = true
    _ => fail("expected Replay error")
  }
  assert_true(replayed)
  // Mismatched URI must be rejected.
  let mut uri_err = false
  ignore(
    @moona2a.verify_push_dpop(
      proof_tok[:],
      htu="https://evil.example.com/a2a",
      alg=@jwt.Alg::EdDSA,
      verifier=pk,
      now_sec=1015L,
    ),
  ) catch {
    @dpop.UriMismatch(..) => uri_err = true
    _ => fail("expected UriMismatch error")
  }
  assert_true(uri_err)
}
