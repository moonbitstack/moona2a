///|
test "Clock::fixed formats deterministic ISO 8601 UTC timestamp" {
  let c = @moona2a.Clock::fixed(0L)
  assert_eq(c.timestamp(), "1970-01-01T00:00:00.000Z")
  let c2 = @moona2a.Clock::fixed(1700000000123L)
  assert_true(c2.timestamp().has_suffix(".123Z"))
}

///|
test "IdempotentStore deduplicates duplicate keys without overwriting" {
  let base = @moona2a.MemoryStore::new()
  let store = @moona2a.IdempotentStore::new(base)
  let t1 = @moona2a.Task::new("task-1", "ctx-1")
  let t2 = @moona2a.Task::new("task-2", "ctx-1")
  let first = store.put_once("msg-abc", t1)
  let second = store.put_once("msg-abc", t2)
  assert_eq(first.id, "task-1")
  assert_eq(second.id, "task-1")
  assert_eq(@moona2a.TaskStore::all(store).length(), 1)
  assert_true(store.find_by_key("missing") is None)
}

///|
test "sign_push_payload and verify_push_signature enforce HMAC and clock skew" {
  let secret : Bytes = b"top-secret-key"
  let body : Bytes = b"{\"task\":\"t1\"}"
  let ts = 1700000000L
  let sig = @moona2a.sign_push_payload(secret, ts, body)
  assert_eq(sig.length(), 64)
  assert_true(
    @moona2a.verify_push_signature(secret, ts, body, sig, now_sec=ts + 60L),
  )
  // Tampered body must be rejected
  assert_false(
    @moona2a.verify_push_signature(
      secret,
      ts,
      b"{\"task\":\"t2\"}",
      sig,
      now_sec=ts,
    ),
  )
  // Wrong secret must be rejected
  assert_false(
    @moona2a.verify_push_signature(b"wrong-key", ts, body, sig, now_sec=ts),
  )
  // Stale timestamp beyond max_skew_sec must be rejected
  assert_false(
    @moona2a.verify_push_signature(
      secret,
      ts,
      body,
      sig,
      now_sec=ts + 301L,
      max_skew_sec=300L,
    ),
  )
}

///|
test "sign_webhook_token and verify_webhook_token support key rotation and max_age" {
  let k1 = @token.Keys::new(b"webhook-secret-v1")
  let payload = b"{\"event\":\"task.done\"}"
  let tok = @moona2a.sign_webhook_token(payload, keys=k1, at=1000L)
  let got = @moona2a.verify_webhook_token(tok, keys=k1, max_age=60L, now=1030L)
  assert_eq(got, payload)
  // Rotated key set still verifies token signed under previous key
  let k2 = k1.rotate(b"webhook-secret-v2")
  let got2 = @moona2a.verify_webhook_token(tok, keys=k2, max_age=60L, now=1030L)
  assert_eq(got2, payload)
  // Wrong salt must be rejected
  let mut bad_salt = false
  let _ = @moona2a.verify_webhook_token(
    tok,
    keys=k1,
    salt="other-salt",
    now=1030L,
  ) catch {
    _ => {
      bad_salt = true
      b""
    }
  }
  assert_true(bad_salt)
  // Expired token must be rejected
  let mut expired = false
  let _ = @moona2a.verify_webhook_token(tok, keys=k1, max_age=60L, now=1061L) catch {
    @token.Expired => {
      expired = true
      b""
    }
    _ => b""
  }
  assert_true(expired)
}

///|
test "extract_card_jws_claims decodes compact and flattened JWS entries on AgentCard" {
  let empty_card = @moona2a.AgentCard::new(
    "echo",
    "Echo agent",
    "1.0.0",
    "https://agent.example/rpc",
    [],
  )
  assert_eq(@moona2a.extract_card_jws_claims(empty_card).length(), 0)
  let key = @jwt.mac(fn() {
    @hmac.Hmac::new(b"card-key", () => @sha2.Hasher::new(kind=@sha2.Sha256))
  })
  let jws1 = @jwt.sign(
    { "iss": Json::string("agent.example"), "sub": Json::string("echo") },
    @jwt.HS256,
    key,
  )
  let parts : Array[String] = jws1.split(".").map(v => v.to_owned()).collect()
  let sig_obj = Json::object({
    "protected": Json::string(parts[0]),
    "payload": Json::string(parts[1]),
    "signature": Json::string(parts[2]),
  })
  let signed_card = {
    ..empty_card,
    signatures: Some(Json::array([Json::string(jws1), sig_obj])),
  }
  let claims = @moona2a.extract_card_jws_claims(signed_card)
  assert_eq(claims.length(), 2)
  assert_eq(claims[0].get("iss"), Some(Json::string("agent.example")))
  assert_eq(claims[1].get("sub"), Some(Json::string("echo")))
  // Malformed signature object must fail with jwt.Shape
  let bad_card = {
    ..empty_card,
    signatures: Some(
      Json::array([Json::object({ "protected": Json::string("x") })]),
    ),
  }
  let mut bad = false
  let _ = @moona2a.extract_card_jws_claims(bad_card) catch {
    @jwt.Shape(_) => {
      bad = true
      []
    }
    _ => []
  }
  assert_true(bad)
}
