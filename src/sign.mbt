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

///|
/// Mint a key-rotatable, timestamped webhook token via `mooncred/token`.
pub fn sign_webhook_token(
  payload : BytesView,
  keys~ : @token.Keys,
  salt~ : String = "a2a-push",
  at? : Int64,
) -> String {
  @token.sign(payload, keys~, salt~, at?)
}

///|
/// Verify a key-rotatable webhook token and return its original payload.
pub fn verify_webhook_token(
  tok : StringView,
  keys~ : @token.Keys,
  salt~ : String = "a2a-push",
  max_age? : Int64,
  now~ : Int64,
) -> Bytes raise @token.Refused {
  @token.verify(tok, keys~, salt~, max_age?, now~)
}

///|
fn extract_single_jws_claims(
  entry : Json,
) -> Map[String, Json] raise @jwt.Refused {
  match entry {
    String(compact) => @jwt.claims_unverified(compact)
    Object(fields) =>
      match fields.get("jws") {
        Some(String(compact)) => @jwt.claims_unverified(compact)
        _ =>
          match
            (
              fields.get("protected"),
              fields.get("payload"),
              fields.get("signature"),
            ) {
            (Some(String(prot)), Some(String(payload)), Some(String(sig))) =>
              @jwt.claims_unverified("\{prot}.\{payload}.\{sig}")
            _ =>
              raise @jwt.Shape(
                "AgentCard signature object requires `jws` or `protected`+`payload`+`signature`",
              )
          }
      }
    _ => raise @jwt.Shape("AgentCard signature entry must be string or object")
  }
}

///|
/// Decode unverified JWS claim sets carried in `card.signatures` via `mooncred/jwt`.
pub fn extract_card_jws_claims(
  card : AgentCard,
) -> Array[Map[String, Json]] raise @jwt.Refused {
  match card.signatures {
    None => []
    Some(String(compact)) => [@jwt.claims_unverified(compact)]
    Some(Array(items)) => {
      let out : Array[Map[String, Json]] = []
      for item in items {
        out.push(extract_single_jws_claims(item))
      }
      out
    }
    Some(Object(_) as obj) => [extract_single_jws_claims(obj)]
    Some(_) => raise @jwt.Shape("AgentCard signatures must be array or string")
  }
}
