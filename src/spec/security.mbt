// Strongly-typed A2A / OpenAPI 3.2 `SecurityScheme` algebra and `auth-required` step-up challenge.

///|
/// Strongly-typed security scheme advertised in `AgentCard.security_schemes`.
#derive(Eq, @debug.Debug)
pub(all) enum SecurityScheme {
  ApiKey(name~ : String, location~ : String, description~ : String?)
  HttpBearer(bearer_format~ : String?, description~ : String?)
  HttpAuth(scheme~ : String, bearer_format~ : String?, description~ : String?)
  OAuth2(flows~ : Json, oauth2_metadata_url~ : String?, description~ : String?)
  OpenIdConnect(url~ : String, description~ : String?)
  MutualTls(description~ : String?)
  Dpop(scheme~ : String, description~ : String?)
}

///|
/// Structured challenge carried when a task pauses in `TaskState::AuthRequired`.
#derive(Eq, @debug.Debug)
pub(all) struct AuthChallenge {
  scheme : String
  scopes : Array[String]
  realm : String?
  authorization_url : String?
  dpop_nonce : String?
}

///|
/// Construct a bearer or DPoP step-up challenge.
pub fn AuthChallenge::new(
  scheme : String,
  scopes? : Array[String],
  realm? : String,
  authorization_url? : String,
  dpop_nonce? : String,
) -> AuthChallenge {
  {
    scheme,
    scopes: scopes.unwrap_or([]),
    realm,
    authorization_url,
    dpop_nonce,
  }
}

///|
pub impl @json.ToJson for SecurityScheme with fn to_json(self) {
  let inner = object()
  match self {
    ApiKey(name~, location~, description~) => {
      inner["name"] = Json::string(name)
      inner["in"] = Json::string(location)
      put_str(inner, "description", description)
      Json::object({ "apiKeySecurityScheme": Json::object(inner) })
    }
    HttpBearer(bearer_format~, description~) => {
      inner["scheme"] = Json::string("Bearer")
      put_str(inner, "bearerFormat", bearer_format)
      put_str(inner, "description", description)
      Json::object({ "httpAuthSecurityScheme": Json::object(inner) })
    }
    HttpAuth(scheme~, bearer_format~, description~) => {
      inner["scheme"] = Json::string(scheme)
      put_str(inner, "bearerFormat", bearer_format)
      put_str(inner, "description", description)
      Json::object({ "httpAuthSecurityScheme": Json::object(inner) })
    }
    OAuth2(flows~, oauth2_metadata_url~, description~) => {
      inner["flows"] = flows
      put_str(inner, "oauth2MetadataUrl", oauth2_metadata_url)
      put_str(inner, "description", description)
      Json::object({ "oauth2SecurityScheme": Json::object(inner) })
    }
    OpenIdConnect(url~, description~) => {
      inner["openIdConnectUrl"] = Json::string(url)
      put_str(inner, "description", description)
      Json::object({ "openIdConnectSecurityScheme": Json::object(inner) })
    }
    MutualTls(description~) => {
      put_str(inner, "description", description)
      Json::object({ "mtlsSecurityScheme": Json::object(inner) })
    }
    Dpop(scheme~, description~) => {
      inner["scheme"] = Json::string(scheme)
      put_str(inner, "description", description)
      Json::object({ "dpopSecurityScheme": Json::object(inner) })
    }
  }
}

///|
pub impl @json.FromJson for SecurityScheme with fn from_json(json, path) {
  let fields = as_object(json, path)
  if opt_object(fields, "apiKeySecurityScheme") is Some(o) {
    return ApiKey(
      name=need_str(o, "name", path.add_key("apiKeySecurityScheme")),
      location=pick_str(o, "in", "location").unwrap_or("header"),
      description=opt_str(o, "description"),
    )
  }
  if opt_object(fields, "httpAuthSecurityScheme") is Some(o) {
    let scheme = need_str(o, "scheme", path.add_key("httpAuthSecurityScheme"))
    let fmt = pick_str(o, "bearerFormat", "bearer_format")
    let desc = opt_str(o, "description")
    return if scheme.to_lower() == "bearer" {
      HttpBearer(bearer_format=fmt, description=desc)
    } else {
      HttpAuth(scheme~, bearer_format=fmt, description=desc)
    }
  }
  if opt_object(fields, "oauth2SecurityScheme") is Some(o) {
    return OAuth2(
      flows=o.get("flows").unwrap_or(Json::object({})),
      oauth2_metadata_url=pick_str(
        o, "oauth2MetadataUrl", "oauth2_metadata_url",
      ),
      description=opt_str(o, "description"),
    )
  }
  if opt_object(fields, "openIdConnectSecurityScheme") is Some(o) {
    return OpenIdConnect(
      url=need_str(
        o,
        "openIdConnectUrl",
        path.add_key("openIdConnectSecurityScheme"),
      ),
      description=opt_str(o, "description"),
    )
  }
  if opt_object(fields, "mtlsSecurityScheme") is Some(o) {
    return MutualTls(description=opt_str(o, "description"))
  }
  if opt_object(fields, "dpopSecurityScheme") is Some(o) {
    return Dpop(
      scheme=opt_str(o, "scheme").unwrap_or("DPoP"),
      description=opt_str(o, "description"),
    )
  }
  raise @json.JsonDecodeError((path, "unknown SecurityScheme variant"))
}

///|
pub impl @json.ToJson for AuthChallenge with fn to_json(self) {
  let fields = object()
  fields["scheme"] = Json::string(self.scheme)
  if self.scopes.length() > 0 {
    fields["scopes"] = strings(self.scopes)
  }
  put_str(fields, "realm", self.realm)
  put_str(fields, "authorizationUrl", self.authorization_url)
  put_str(fields, "dpopNonce", self.dpop_nonce)
  Json::object(fields)
}

///|
pub impl @json.FromJson for AuthChallenge with fn from_json(json, path) {
  let fields = as_object(json, path)
  {
    scheme: need_str(fields, "scheme", path),
    scopes: strs_or_empty(fields, "scopes"),
    realm: opt_str(fields, "realm"),
    authorization_url: pick_str(fields, "authorizationUrl", "authorization_url"),
    dpop_nonce: pick_str(fields, "dpopNonce", "dpop_nonce"),
  }
}

///|
/// Transition a non-terminal task into `AuthRequired` with a structured challenge message.
pub fn Task::require_auth(
  self : Task,
  challenge : AuthChallenge,
  clock : Clock,
) -> Task raise Refused {
  if self.status.state.terminal() {
    raise UnsupportedOperation(
      "cannot require auth on terminal task \{self.id}",
    )
  }
  let msg : Message = {
    message_id: "\{self.id}-auth",
    role: Agent,
    parts: [Part::data(challenge.to_json())],
    context_id: Some(self.context_id),
    task_id: Some(self.id),
    reference_task_ids: None,
    extensions: None,
    metadata: None,
  }
  {
    ..self,
    status: {
      state: AuthRequired,
      message: Some(msg),
      timestamp: Some(clock.timestamp()),
    },
  }
}

///|
/// Resume a task paused in `AuthRequired` (or `InputRequired`) back into `Working`.
pub fn Task::resume_auth(self : Task, clock : Clock) -> Task raise Refused {
  if !self.status.state.interrupted() {
    raise UnsupportedOperation(
      "task \{self.id} is not waiting on caller authorization",
    )
  }
  self.with_state_at(Working, clock)
}

///|
pub extend SecurityScheme with @json.ToJson::{to_json}

///|
pub extend SecurityScheme with @json.FromJson::{from_json}

///|
pub extend SecurityScheme with Eq::{not_equal, equal}

///|
pub extend SecurityScheme with @debug.Debug::{to_repr}

///|
pub extend AuthChallenge with @json.ToJson::{to_json}

///|
pub extend AuthChallenge with @json.FromJson::{from_json}

///|
pub extend AuthChallenge with Eq::{not_equal, equal}

///|
pub extend AuthChallenge with @debug.Debug::{to_repr}
