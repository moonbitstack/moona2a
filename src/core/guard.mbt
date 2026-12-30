// SSRF guard for webhook push URLs (via `moonurl` + `moonip`), JWKS/JWT push verification,
// and explicit-clock DPoP `jti` replay protection.

///|
/// Validate that a webhook push URL uses `http`/`https` and does not target loopback, private,
/// link-local (including cloud metadata `169.254.169.254`), unspecified, or multicast addresses.
pub fn validate_push_url(
  url : StringView,
  allow_loopback~ : Bool = false,
) -> Unit raise Refused {
  let parsed = @moonurl.Url::decode(url) catch {
    _ => raise @spec.InvalidParams("invalid push url: \{url}")
  }
  let scheme = match parsed.scheme {
    Some(s) => s.to_lower()
    None => raise @spec.InvalidParams("push url scheme must be http or https")
  }
  if scheme != "http" && scheme != "https" {
    raise @spec.InvalidParams("push url scheme must be http or https")
  }
  let raw_host = match parsed.host {
    Some(h) => h.to_lower()
    None => raise @spec.InvalidParams("push url requires a host")
  }
  let host = raw_host
    .strip_prefix("[")
    .unwrap_or(raw_host)
    .strip_suffix("]")
    .unwrap_or(raw_host)
  if host == "" ||
    host == "metadata.google.internal" ||
    (!allow_loopback && (host == "localhost" || host.has_suffix(".localhost"))) {
    raise @spec.InvalidParams(
      "push url targets a forbidden local or metadata host",
    )
  }
  let maybe_ip : @moonip.Addr? = Some(@moonip.Addr::parse(host)) catch {
    _ => None
  }
  match maybe_ip {
    Some(addr) => {
      if allow_loopback && addr.is_loopback() {
        return
      }
      if addr.is_loopback() ||
        addr.is_private() ||
        addr.is_link_local() ||
        addr.is_unspecified() ||
        addr.is_multicast() ||
        addr.is_reserved() {
        raise @spec.InvalidParams(
          "push url IP \{addr} is blocked by SSRF guard",
        )
      }
    }
    None => ()
  }
}

///|
/// Bounded replay-protection cache for RFC 9449 DPoP / webhook `jti` values under an explicit clock.
pub struct ReplayGuard {
  seen : Map[String, Int64]
  max_skew_sec : Int64
}

///|
/// Create a replay guard retaining `jti` entries within `max_skew_sec` (default 300s).
pub fn ReplayGuard::new(max_skew_sec~ : Int64 = 300L) -> ReplayGuard {
  { seen: Map([]), max_skew_sec, }
}

///|
/// Check and record `(jti, iat_sec)` at `now_sec`. Returns `false` if stale, too far in the
/// future, empty, or already seen within the active window.
pub fn ReplayGuard::accept(
  self : ReplayGuard,
  jti : String,
  iat_sec : Int64,
  now_sec~ : Int64,
) -> Bool {
  if jti == "" || self.max_skew_sec < 0L {
    return false
  }
  let skew = if now_sec >= iat_sec {
    now_sec - iat_sec
  } else {
    iat_sec - now_sec
  }
  if skew > self.max_skew_sec {
    return false
  }
  let stale : Array[String] = []
  self.seen.each((k, ts) => {
    let age = if now_sec >= ts { now_sec - ts } else { ts - now_sec }
    if age > self.max_skew_sec {
      stale.push(k)
    }
  })
  for k in stale {
    self.seen.remove(k)
  }
  if self.seen.contains(jti) {
    return false
  }
  self.seen[jti] = iat_sec
  true
}

///|
/// Verify a push webhook JWT against a JWKS (`@jwk.Set`) using explicit `now_sec` and `checks`.
/// Rejects tokens whose `kid` is absent from the JWKS when a `kid` header is declared.
pub fn verify_push_jwt(
  tok : StringView,
  jwks : @jwk.Set,
  checks : Array[@jwt.Check],
  now_sec~ : Int64,
  leeway~ : Int64 = 60L,
) -> Map[String, Json] raise @jwt.Refused {
  let hdr = @jwt.header(tok)
  match hdr.get("kid") {
    Some(String(kid)) => if jwks.by_id(kid) is None { raise @jwt.Signature }
    _ => ()
  }
  let mut last_err : @jwt.Refused = @jwt.Signature
  for check in checks {
    try {
      return @jwt.verify(
        tok,
        check.alg,
        check.key,
        now=@jwt.At(now_sec),
        leeway~,
      )
    } catch {
      err => last_err = err
    }
  }
  raise last_err
}

///|
/// Adapter exposing `ReplayGuard` as `@jwt.ReplayStore` for RFC 9449 DPoP proof verification.
priv struct ReplayGuardAdapter {
  guard_ : ReplayGuard
  now_sec : Int64
}

///|
impl @jwt.ReplayStore for ReplayGuardAdapter with fn check_and_mark(
  self,
  jti,
  iat_sec,
) {
  self.guard_.accept(jti, iat_sec.unwrap_or(self.now_sec), now_sec=self.now_sec)
}

///|
/// Create an RFC 9449 DPoP proof for an outgoing webhook push notification.
pub fn prove_push_dpop(
  htm~ : String = "POST",
  htu~ : String,
  alg~ : @jwt.Alg,
  signer~ : &@cspec.Signer,
  pub_jwk~ : @jwk.Jwk,
  iat_sec~ : Int64,
  jti~ : String,
  access_token? : String,
  nonce? : String,
) -> String raise @dpop.Refused {
  @dpop.prove(
    htm~,
    htu~,
    alg~,
    signer~,
    pub_jwk~,
    iat=iat_sec,
    jti~,
    access_token?,
    nonce?,
  )
}

///|
/// Verify an incoming RFC 9449 DPoP proof on a push webhook delivery against `verifier`,
/// explicit clock `now_sec`, optional `expected_jkt`, `access_token`, `expected_nonce`,
/// and optional `ReplayGuard` to reject replayed `jti` values within the active window.
pub fn verify_push_dpop(
  proof : StringView,
  htm~ : String = "POST",
  htu~ : String,
  alg~ : @jwt.Alg,
  verifier~ : &@cspec.Verifier,
  now_sec~ : Int64,
  max_age? : Int64,
  expected_jkt? : String,
  access_token? : String,
  expected_nonce? : String,
  replay? : ReplayGuard,
) -> @dpop.DpopProof raise @dpop.Refused {
  match replay {
    Some(guard_) =>
      @dpop.verify_proof(
        proof,
        htm~,
        htu~,
        alg~,
        verifier~,
        now=now_sec,
        max_age?,
        expected_jkt?,
        access_token?,
        expected_nonce?,
        replay=ReplayGuardAdapter::{ guard_, now_sec, },
      )
    None =>
      @dpop.verify_proof(
        proof,
        htm~,
        htu~,
        alg~,
        verifier~,
        now=now_sec,
        max_age?,
        expected_jkt?,
        access_token?,
        expected_nonce?,
      )
  }
}
