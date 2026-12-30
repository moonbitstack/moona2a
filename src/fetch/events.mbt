// What the two HTTP transports share: the headers of a request, the card, and the events of a
// streamed answer read as they arrive.

///|
fn merge_headers(
  base : Array[(String, String)],
  overlay : Array[(String, String)],
) -> Array[(String, String)] {
  let headers = base.copy()
  for pair in overlay {
    let name = pair.0.to_lower()
    let mut placed = false
    for i in 0..<headers.length() {
      if headers[i].0.to_lower() == name {
        headers[i] = pair
        placed = true
        break
      }
    }
    if !placed {
      headers.push(pair)
    }
  }
  headers
}

///|
/// The headers of one request: what the protocol asks for, then what the host supplies for this
/// moment, then what this one call asked for. A name that appears twice is sent once, with the
/// last value, so a per-call `traceparent` cannot leave an older one beside it on the wire.
fn headers_for(
  extra : () -> Array[(String, String)],
  own : Array[(String, String)],
  per_call : Array[(String, String)],
) -> Array[(String, String)] {
  merge_headers(merge_headers(own, extra()), per_call)
}

///|
/// Read the agent's card from its well-known address.
async fn card_of(
  client : @moonfetch.Client,
  path : String,
  headers : Array[(String, String)],
) -> Json {
  let response = client.get(path, headers~)
  @moonjson.loads(response.text(), flavor=@moonjson.strict) catch {
    _ => raise WrongShape("the card is not JSON")
  }
}

///|
/// Hand each server-sent event of `stream` to `each` as soon as the blank line that ends it
/// arrives, rather than when the response does.
async fn each_event(
  stream : @moonfetch.Stream,
  each : async (@sse.Event) -> Unit,
) -> Unit {
  let parser = @sse.Parser::new()
  while stream.next() is Some(Data(bytes)) {
    for event in parser.push_bytes(bytes[:]) {
      each(event)
    }
  }
  for event in parser.finish() {
    each(event)
  }
}

///|
/// Whether a response is a stream of events rather than one body.
fn is_event_stream(content_type : String?) -> Bool {
  match content_type {
    Some(value) => value.contains("text/event-stream")
    None => false
  }
}
