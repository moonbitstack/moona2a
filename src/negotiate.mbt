// RFC 9110 media type matching, mode negotiation and JSON Schema validation for DataPart payloads.

///|
/// A media type without its parameters (such as `;charset=utf-8`), trimmed and lowercased.
fn bare_media(text : StringView) -> String {
  text.split(";").head().unwrap_or(text).trim().to_owned().to_lower()
}

///|
/// Whether `pattern` (exact, `type/*`, or `*/*`) matches `candidate` per RFC 9110 §8.3.1.
pub fn match_media(pattern : StringView, candidate : StringView) -> Bool {
  let pat = bare_media(pattern)
  let cand = bare_media(candidate)
  if pat == "" || cand == "" {
    return false
  }
  if pat == "*/*" || cand == "*/*" || pat == cand {
    return true
  }
  let pat_family = match pat.split("/").head() {
    Some(kind) if pat.contains("/") => "\{kind}/*"
    _ => pat
  }
  let cand_family = match cand.split("/").head() {
    Some(kind) if cand.contains("/") => "\{kind}/*"
    _ => cand
  }
  pat == cand_family || cand == pat_family
}

///|
/// Intersect caller `accepted` output media ranges with agent `offered` modes, preserving caller
/// preference order and removing duplicates.
pub fn negotiate_modes(
  accepted : Array[String],
  offered : Array[String],
) -> Array[String] {
  if accepted.length() == 0 {
    return offered.copy()
  }
  let out : Array[String] = []
  for want in accepted {
    let want_bare = bare_media(want)
    for offer in offered {
      let offer_bare = bare_media(offer)
      if match_media(want_bare, offer_bare) {
        let chosen = if offer_bare.contains("*") && !want_bare.contains("*") {
          want_bare
        } else {
          offer_bare
        }
        if !out.contains(chosen) {
          out.push(chosen)
        }
      }
    }
  }
  out
}

///|
/// Resolve negotiated output modes against a card (optionally scoped to a specific `skill_id`).
pub fn resolve_output_modes(
  card : AgentCard,
  accepted : Array[String],
  skill_id? : String,
) -> Array[String] {
  let offered = match skill_id {
    Some(id) => {
      let mut found : Array[String]? = None
      for skill in card.skills {
        if skill.id == id {
          found = Some(
            if skill.output_modes.length() > 0 {
              skill.output_modes
            } else {
              card.default_output_modes
            },
          )
          break
        }
      }
      found.unwrap_or(card.default_output_modes)
    }
    None => card.output_modes()
  }
  negotiate_modes(accepted, offered)
}

///|
/// Validate a `DataPart` payload against a JSON Schema document using `@moonschema`.
/// Non-data parts pass through unchanged.
pub fn validate_data_part(
  part : Part,
  schema_json : Json,
) -> Unit raise Refused {
  guard part.content is Data(payload) else { return }
  let schema = @moonschema.Schema::new(schema_json) catch {
    err => raise InvalidParams("invalid data schema: \{err}")
  }
  let faults = schema.faults(payload)
  if faults.length() > 0 {
    let first = faults[0]
    raise ContentTypeNotSupported(
      "data part failed schema at \{first.at}: \{first.message}",
    )
  }
}
