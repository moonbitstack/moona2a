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
