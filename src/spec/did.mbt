// W3C DID helpers (`did:web` / `did:key`) and JWS AgentCard signing & verification via `mooncred/jwt`.

///|
/// Convert a `did:web:...` identifier to its HTTPS DID document URL per W3C did:web method spec.
/// Rejects path traversal segments (`..`, `.`), empty segments, and malformed hosts.
pub fn did_web_url(did : StringView) -> String? {
  guard did.strip_prefix("did:web:") is Some(rest) else { return None }
  if rest.length() == 0 {
    return None
  }
  let parts : Array[String] = []
  for seg in rest.split(":") {
    let s = seg.to_owned()
    if s == "" || s == "." || s == ".." || s.contains("/") || s.contains("\\") {
      return None
    }
    parts.push(s)
  }
  if parts.length() == 0 {
    return None
  }
  let host = parts[0].replace_all(old="%3A", new=":")
  if host.contains("..") || host.contains(" ") || host.contains("@") {
    return None
  }
  if parts.length() == 1 {
    Some("https://\{host}/.well-known/did.json")
  } else {
    let path = parts[1:].iter().join("/")
    Some("https://\{host}/\{path}/did.json")
  }
}

///|
/// Decode a `did:key:z...` multibase base58btc identifier into its raw multicodec-prefixed key bytes.
pub fn parse_did_key(did : StringView) -> Bytes? {
  guard did.strip_prefix("did:key:z") is Some(encoded) else { return None }
  if encoded.length() == 0 {
    return None
  }
  let alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
  let digits : Array[Int32] = [0]
  let mut leading_zeros = 0
  let mut seen_nonzero = false
  for ch in encoded {
    let idx = alphabet.find(ch.to_string())
    guard idx is Some(val) else { return None }
    if !seen_nonzero && val == 0 {
      leading_zeros = leading_zeros + 1
      continue
    }
    seen_nonzero = true
    let mut carry = val
    for i = 0; i < digits.length(); i = i + 1 {
      let cur = digits[i] * 58 + carry
      digits[i] = cur % 256
      carry = cur / 256
    }
    while carry > 0 {
      digits.push(carry % 256)
      carry = carry / 256
    }
  }
  let out : Array[Byte] = []
  for _ in 0..<leading_zeros {
    out.push(b'\x00')
  }
  if seen_nonzero {
    for i = digits.length() - 1; i >= 0; i = i - 1 {
      out.push(digits[i].to_byte())
    }
  }
  if out.length() < 2 {
    None
  } else {
    Some(Bytes::from_array(out))
  }
}

///|
/// Deterministic canonical JSON representation of an `AgentCard` without its `signatures` field.
/// Keys are sorted lexicographically so signing and verification agree bit-for-bit.
pub fn canonical_card_json(card : AgentCard) -> Bytes {
  let unsigned = { ..card, signatures: None, }
  let text = @moonjson.dumps(canonicalize_json(unsigned.to_json()))
  Bytes::makei(text.length(), i => text[i].to_int().to_byte())
}

///|
fn canonicalize_json(value : Json) -> Json {
  match value {
    Object(map) => {
      let keys : Array[String] = []
      map.each((k, _) => keys.push(k))
      keys.sort()
      let out : Map[String, Json] = Map([])
      for k in keys {
        match map.get(k) {
          Some(v) => out[k] = canonicalize_json(v)
          None => ()
        }
      }
      Json::object(out)
    }
    Array(items) => Json::array(items.map(canonicalize_json))
    other => other
  }
}

///|
/// Sign `card` using `alg` and `signer`, attaching an RFC 7515 flattened JWS entry under
/// `card.signatures` (preserving any existing signatures).
pub fn sign_agent_card(
  card : AgentCard,
  alg : @jwt.Alg,
  signer : &@cspec.Signer,
  kid? : String,
) -> AgentCard raise @jwt.Refused {
  let payload = canonical_card_json(card)
  let extra : Map[String, Json] = Map([])
  match kid {
    Some(k) => extra["kid"] = Json::string(k)
    None => ()
  }
  let compact = @jwt.sign_bytes(payload[:], alg, signer, extra~)
  let parts : Array[String] = compact
    .split(".")
    .map(s => s.to_owned())
    .collect()
  let entry = Json::object({
    "protected": Json::string(parts[0]),
    "payload": Json::string(parts[1]),
    "signature": Json::string(parts[2]),
  })
  let list : Array[Json] = match card.signatures {
    Some(Array(existing)) => existing.copy()
    Some(single) => [single]
    None => []
  }
  list.push(entry)
  { ..card, signatures: Some(Json::array(list)), }
}

///|
fn compact_of_entry(entry : Json) -> String? {
  match entry {
    String(compact) => Some(compact)
    Object(fields) =>
      match fields.get("jws") {
        Some(String(compact)) => Some(compact)
        _ =>
          match
            (
              fields.get("protected"),
              fields.get("payload"),
              fields.get("signature"),
            ) {
            (Some(String(prot)), Some(String(payload)), Some(String(sig))) =>
              Some("\{prot}.\{payload}.\{sig}")
            _ => None
          }
      }
    _ => None
  }
}

///|
/// Verify that at least one JWS signature on `card.signatures` validly signs the canonical
/// representation of `card` against one of `checks`.
pub fn verify_agent_card(card : AgentCard, checks : Array[@jwt.Check]) -> Bool {
  if checks.length() == 0 {
    return false
  }
  let entries : Array[Json] = match card.signatures {
    Some(Array(items)) => items
    Some(single) => [single]
    None => return false
  }
  let expected = canonical_card_json(card)
  for entry in entries {
    guard compact_of_entry(entry) is Some(compact) else { continue }
    for check in checks {
      let ok = try {
        let verified = @jwt.verify_bytes(compact, check.alg, check.key)
        verified == expected
      } catch {
        _ => false
      }
      if ok {
        return true
      }
    }
  }
  false
}
