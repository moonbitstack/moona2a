// Agent extensions, capabilities and skill descriptors carried inside an `AgentCard`.

///|
/// A protocol extension an agent speaks (A2A `AgentExtension`).
#derive(Eq, @debug.Debug)
pub(all) struct AgentExtension {
  uri : String
  description : String?
  required : Bool
  params : Json?
}

///|
/// What optional parts of the protocol an agent does (A2A `AgentCapabilities`).
#derive(Eq, @debug.Debug)
pub(all) struct AgentCapabilities {
  streaming : Bool
  push_notifications : Bool
  extended_agent_card : Bool
  extensions : Array[AgentExtension]
}

///|
/// An agent that streams, sends push notifications and serves no extended card.
pub fn AgentCapabilities::streaming_and_push() -> AgentCapabilities {
  {
    streaming: true,
    push_notifications: true,
    extended_agent_card: false,
    extensions: [],
  }
}

///|
/// An agent that answers in a single body and sends nothing out of band.
pub fn AgentCapabilities::plain() -> AgentCapabilities {
  {
    streaming: false,
    push_notifications: false,
    extended_agent_card: false,
    extensions: [],
  }
}

///|
/// One thing an agent is good at (A2A `AgentSkill`).
#derive(Eq, @debug.Debug)
pub(all) struct AgentSkill {
  id : String
  name : String
  description : String
  tags : Array[String]
  examples : Array[String]
  input_modes : Array[String]
  output_modes : Array[String]
}

///|
/// A skill named and described, tagged with `tags`, with no examples or modes of its own.
pub fn AgentSkill::new(
  id : String,
  name : String,
  description : String,
  tags : Array[String],
) -> AgentSkill {
  {
    id,
    name,
    description,
    tags,
    examples: [],
    input_modes: [],
    output_modes: [],
  }
}

///|
pub impl @json.ToJson for AgentExtension with fn to_json(self) {
  let fields = object()
  fields["uri"] = Json::string(self.uri)
  put_str(fields, "description", self.description)
  if self.required {
    fields["required"] = Json::boolean(true)
  }
  put_json(fields, "params", self.params)
  Json::object(fields)
}

///|
pub impl @json.FromJson for AgentExtension with fn from_json(json, path) {
  let fields = as_object(json, path)
  {
    uri: need_str(fields, "uri", path),
    description: opt_str(fields, "description"),
    required: opt_bool(fields, "required").unwrap_or(false),
    params: fields.get("params"),
  }
}

///|
pub impl @json.ToJson for AgentCapabilities with fn to_json(self) {
  let fields = object()
  // Each flag is written even when false: a client reads absence as "not supported", but a card
  // that says `false` out loud saves the reader from guessing.
  fields["streaming"] = Json::boolean(self.streaming)
  fields["pushNotifications"] = Json::boolean(self.push_notifications)
  fields["extendedAgentCard"] = Json::boolean(self.extended_agent_card)
  if self.extensions.length() > 0 {
    fields["extensions"] = Json::array(
      self.extensions.map(AgentExtension::to_json),
    )
  }
  Json::object(fields)
}

///|
pub impl @json.FromJson for AgentCapabilities with fn from_json(json, path) {
  let fields = as_object(json, path)
  {
    streaming: opt_bool(fields, "streaming").unwrap_or(false),
    push_notifications: opt_bool(fields, "pushNotifications").unwrap_or(false),
    extended_agent_card: opt_bool(fields, "extendedAgentCard").unwrap_or(false),
    extensions: read_opt_array(
      fields,
      "extensions",
      path,
      AgentExtension::from_json,
    ).unwrap_or([]),
  }
}

///|
pub impl @json.ToJson for AgentSkill with fn to_json(self) {
  let fields = object()
  fields["id"] = Json::string(self.id)
  fields["name"] = Json::string(self.name)
  fields["description"] = Json::string(self.description)
  fields["tags"] = strings(self.tags)
  if self.examples.length() > 0 {
    fields["examples"] = strings(self.examples)
  }
  if self.input_modes.length() > 0 {
    fields["inputModes"] = strings(self.input_modes)
  }
  if self.output_modes.length() > 0 {
    fields["outputModes"] = strings(self.output_modes)
  }
  Json::object(fields)
}

///|
pub impl @json.FromJson for AgentSkill with fn from_json(json, path) {
  let fields = as_object(json, path)
  {
    id: need_str(fields, "id", path),
    name: need_str(fields, "name", path),
    description: need_str(fields, "description", path),
    tags: strs_or_empty(fields, "tags"),
    examples: strs_or_empty(fields, "examples"),
    input_modes: strs_or_empty(fields, "inputModes"),
    output_modes: strs_or_empty(fields, "outputModes"),
  }
}

///|
pub extend AgentExtension with @json.ToJson::{to_json}

///|
pub extend AgentCapabilities with @json.ToJson::{to_json}

///|
pub extend AgentSkill with @json.ToJson::{to_json}

///|
pub extend AgentExtension with @json.FromJson::{from_json}

///|
pub extend AgentCapabilities with @json.FromJson::{from_json}

///|
pub extend AgentSkill with @json.FromJson::{from_json}

///|
pub extend AgentExtension with Eq::{not_equal, equal}

///|
pub extend AgentCapabilities with Eq::{not_equal, equal}

///|
pub extend AgentSkill with Eq::{not_equal, equal}

///|
pub extend AgentExtension with @debug.Debug::{to_repr}

///|
pub extend AgentCapabilities with @debug.Debug::{to_repr}

///|
pub extend AgentSkill with @debug.Debug::{to_repr}
