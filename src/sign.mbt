// Push webhook HMAC-SHA256 signing and constant-time timestamped verification.

///|
/// Lowercase hex encoding for raw digest bytes.
fn to_hex(bytes : Bytes) -> String {
  let digits = "0123456789abcdef"
  let out = StringBuilder()
  for i = 0; i < bytes.length(); i = i + 1 {
    let b = bytes[i].to_int()
    out.write_char(digits[(b >> 4) & 0xf].to_int().unsafe_to_char())
    out.write_char(digits[b & 0xf].to_int().unsafe_to_char())
  }
  out.to_string()
}

///|
/// Compute an HMAC-SHA256 signature over `timestamp_sec + "." + body`.
pub fn sign_push_payload(
  secret : BytesView,
  timestamp_sec : Int64,
  body : BytesView,
) -> String {
  let pstr = timestamp_sec.to_string() + "."
  let msg = Bytes::makei(pstr.length() + body.length(), i => {
    if i < pstr.length() {
      pstr[i].to_int().to_byte()
    } else {
      body[i - pstr.length()]
    }
  })
  let mac = @hmac.mac(secret, msg, () => @sha2.Hasher::new(kind=@sha2.Sha256))
  to_hex(mac)
}

///|
/// Constant-time comparison of two ASCII signature strings.
fn eq_const_time(a : String, b : String) -> Bool {
  if a.length() != b.length() {
    return false
  }
  let mut diff = 0
  for i = 0; i < a.length(); i = i + 1 {
    diff = diff | (a[i].to_int() ^ b[i].to_int())
  }
  diff == 0
}

///|
/// Verify an incoming webhook HMAC-SHA256 signature and reject stale or
/// far-future timestamps outside `max_skew_sec` (default 300s).
pub fn verify_push_signature(
  secret : BytesView,
  timestamp_sec : Int64,
  body : BytesView,
  signature : String,
  now_sec~ : Int64,
  max_skew_sec~ : Int64 = 300L,
) -> Bool {
  if max_skew_sec < 0L {
    return false
  }
  let skew = if now_sec >= timestamp_sec {
    now_sec - timestamp_sec
  } else {
    timestamp_sec - now_sec
  }
  if skew > max_skew_sec {
    return false
  }
  let expected = sign_push_payload(secret, timestamp_sec, body)
  eq_const_time(expected, signature)
}
