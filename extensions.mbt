///|
/// Standard EAF metadata retained as structured XML, not opaque source text.
#derive(Debug, Eq)
pub(all) struct Element {
  name : String
  attributes : Array[(String, String)]
  text : String
  children : Array[Element]
}

///|
/// Additional standard attributes belong to the identified model object.
#derive(Debug, Eq)
pub(all) struct ObjectAttributes {
  id : String
  values : Array[(String, String)]
}

///|
#derive(Debug, Eq)
pub(all) struct Extensions {
  elements : Array[Element]
  header_attributes : Array[(String, String)]
  header_elements : Array[Element]
  // Keyed by URL, in occurrence order per URL (including empty positions).
  media_attributes : Array[ObjectAttributes]
  tier_attributes : Array[ObjectAttributes]
  type_attributes : Array[ObjectAttributes]
  annotation_attributes : Array[ObjectAttributes]
}

///|
pub extend Element with @debug.Debug::{to_repr}

///|
pub extend Element with Eq::{equal, not_equal}

///|
pub extend ObjectAttributes with @debug.Debug::{to_repr}

///|
pub extend ObjectAttributes with Eq::{equal, not_equal}

///|
pub extend Extensions with @debug.Debug::{to_repr}

///|
pub extend Extensions with Eq::{equal, not_equal}

///|
pub fn empty_extensions() -> Extensions {
  {
    elements: [],
    header_attributes: [],
    header_elements: [],
    media_attributes: [],
    tier_attributes: [],
    type_attributes: [],
    annotation_attributes: [],
  }
}

///|
fn element_copy(e : Element) -> Element {
  // snapshot is also public on drafts, before any schema or depth checks.
  let result = { ..e, attributes: e.attributes.copy(), children: [], }
  let stack : Array[(Element, Element, Int32)] = [(e, result, 0)]
  while stack.pop() is Some((source, dest, i)) {
    if i >= source.children.length() {
      continue
    }
    stack.push((source, dest, i + 1))
    let child = source.children[i]
    let next = { ..child, attributes: child.attributes.copy(), children: [], }
    if child.children.is_empty() {
      dest.children.push(next)
      continue
    }
    // Manually constructed drafts can contain a back edge. Preserve it
    // within the copy, without ever sharing a mutable array with the source.
    let mut ancestor : Array[Element]? = None
    for frame in stack {
      if physical_equal(frame.0.children, child.children) {
        ancestor = Some(frame.1.children)
        break
      }
    }
    if ancestor is Some(children) {
      dest.children.push({ ..next, children, })
    } else {
      dest.children.push(next)
      stack.push((child, next, 0))
    }
  }
  result
}

///|
fn copy_attributes(xs : Array[ObjectAttributes]) -> Array[ObjectAttributes] {
  xs.map(fn(x) { { ..x, values: x.values.copy(), } })
}

///|
fn copy_extensions(e : Extensions) -> Extensions {
  {
    elements: e.elements.map(element_copy),
    header_attributes: e.header_attributes.copy(),
    header_elements: e.header_elements.map(element_copy),
    media_attributes: copy_attributes(e.media_attributes),
    tier_attributes: copy_attributes(e.tier_attributes),
    type_attributes: copy_attributes(e.type_attributes),
    annotation_attributes: copy_attributes(e.annotation_attributes),
  }
}

///|
fn attr(xs : Array[(String, String)], name : String) -> String? {
  for (key, value) in xs {
    if key == name {
      return Some(value)
    }
  }
  None
}

///|
fn object_attrs(
  xs : Array[ObjectAttributes],
  id : String,
) -> Array[(String, String)] {
  for x in xs {
    if x.id == id {
      return x.values
    }
  }
  []
}

///|
fn extra_attrs(n : Element, names : Array[String]) -> Array[(String, String)] {
  n.attributes.filter(fn(a) { names.contains(a.0) })
}

///|
/// Copy before projecting, including metadata. Only a validated 3.0 tree
/// may drop namespace declarations and schema-instance hints.
fn graph_element(n : Element, validated : Bool) -> Element {
  let attributes = []
  for (key, value) in n.attributes {
    if validated && (key == "xmlns" || key.contains(":")) {
      continue
    }
    attributes.push((key, graph_attribute(key, value)))
  }
  {
    ..n,
    attributes,
    children: n.children.map(c => graph_element(c, validated)),
  }
}

///|
/// The XML reader charges predefined (but not numeric) references against
/// one expansion limit across attributes and text. Only spend it when the
/// named form saves a unit. Each traversal gets a fresh allowance.
const NAMED_UNITS : Int32 = 262_144

///|
fn write_reference(w : StringBuilder, c : Char, named : Ref[Int32]) -> Unit {
  if c == '&' {
    w.write_string("&#38;")
  } else if named.val > 0 {
    named.val -= 1
    w.write_string(if c == '<' { "&lt;" } else { "&gt;" })
  } else {
    w.write_string(if c == '<' { "&#60;" } else { "&#62;" })
  }
}

///|
/// Choose the cheaper delimiter. Whitespace needs references to survive
/// attribute normalization, but the unused quote and '>' can stay literal.
fn write_attribute(
  w : StringBuilder,
  value : String,
  named : Ref[Int32],
) -> Unit {
  let mut balance = 0
  for c in value {
    match c {
      '"' => balance += 1
      '\'' => balance -= 1
      _ => ()
    }
  }
  let quote = if balance > 0 { '\'' } else { '"' }
  w.write_char(quote)
  for c in value {
    match c {
      '&' | '<' => write_reference(w, c, named)
      '\t' => w.write_string("&#9;")
      '\n' => w.write_string("&#10;")
      '\r' => w.write_string("&#13;")
      '"' if quote == '"' => w.write_string("&#34;")
      '\'' if quote == '\'' => w.write_string("&#39;")
      _ => w.write_char(c)
    }
  }
  w.write_char(quote)
}

///|
/// A text run ends just before the '>' in a CDATA terminator, or at CR
/// or end of text. CDATA costs 12 units and one event. The plain alternative
/// costs extra events for references. Two adjacent plain runs must escape
/// the intervening '>'; join is the extra event cost (-1 for no join).
priv struct TextRun {
  extra : Int32
  refs : Int32
  short : Int32
  join : Int32
  // Is the entire last literal "]]"? It can become "&#93;]" and merge
  // with the next '>' instead of creating an extra event for "&gt;".
  bracket : Bool
  after_gt : Bool
}

///|
priv enum TextMode {
  Normal
  MinEvents(Array[TextRun])
  Compact(Array[Int32])
}

///|
const TEXT_SCALE : Int32 = 4096

///|
/// Compute the cheapest suffix at a given price per extra event. Only the
/// difference between following plain text and following CDATA matters.
/// Prices guide the search on large inputs; they never spend the budget.
fn text_profile(
  runs : Array[TextRun],
  price : Int32,
  discount : Int32,
) -> (Array[Int32], Array[Int32]) {
  let profile = Array::make(runs.length() + 1, 0)
  let mut delta = 0
  for i = runs.length() - 1; i >= 0; i = i - 1 {
    let r = runs[i]
    // Four or more escapes cannot beat a single CDATA wrapper.
    if r.refs >= 4 {
      delta = 0
      continue
    }
    let gain = (12 - 4 * r.refs) * TEXT_SCALE +
      discount * r.short -
      price * r.extra
    let joined = if r.join < 0 {
      gain
    } else {
      gain - (4 * TEXT_SCALE - discount) - price * r.join
    }
    let a = if r.bracket && delta < -(4 * TEXT_SCALE) {
      -(4 * TEXT_SCALE)
    } else {
      delta
    }
    let b = if r.after_gt && a < -(4 * TEXT_SCALE) {
      -(4 * TEXT_SCALE)
    } else {
      a
    }
    let first = gain + a
    let second = joined + b
    let ca = if first <= 0 { 0 } else if a == delta { 1 } else { 2 }
    let cb = if second <= 0 { 0 } else if b == delta { 1 } else { 2 }
    profile[i + 1] = ca + cb * 3
    delta = (if second > 0 { second } else { 0 }) -
      (if first > 0 { first } else { 0 })
  }
  let mut plain = false
  let names = Array::make(runs.length() + 1, 0)
  for i, r in runs {
    let join = if plain && r.join >= 0 { r.join } else { 0 }
    let choice = if plain { profile[i + 1] / 3 } else { profile[i + 1] % 3 }
    names[i + 1] = names[i] +
      (if choice > 0 {
        r.short + (if plain && r.join >= 0 { 1 } else { 0 })
      } else {
        0
      })
    plain = choice == 1
    profile[i + 1] = profile[i] + (if choice > 0 { r.extra + join } else { 0 })
  }
  (profile, names)
}

///|
/// Interpolate the cumulative event counts of two tied encodings. This
/// only positions the bounded search; the actual plan always uses whole
/// XML events and charges each name against the real remaining allowance.
fn blend_profile(
  low : (Array[Int32], Array[Int32]),
  high : (Array[Int32], Array[Int32]),
  part : Int32,
  total : Int32,
) -> (Array[Int32], Array[Int32]) {
  fn mix(a : Int32, b : Int32) -> Int32 {
    a + ((b - a).to_int64() * part.to_int64() / total.to_int64()).to_int()
  }
  (
    Array::makei(low.0.length(), i => mix(low.0[i], high.0[i])),
    Array::makei(low.1.length(), i => mix(low.1[i], high.1[i])),
  )
}

///|
fn event_profile(
  runs : Array[TextRun],
  capacity : Int32,
  discount : Int32,
) -> (Array[Int32], Array[Int32]) {
  let n = runs.length()
  let mut high = text_profile(runs, 0, discount)
  if high.0[n] <= capacity {
    return high
  }
  let mut lo = 0
  let mut hi = 13 * TEXT_SCALE
  let mut low = text_profile(runs, hi, discount)
  while lo + 1 < hi {
    let mid = (lo + hi) / 2
    let trial = text_profile(runs, mid, discount)
    if trial.0[n] > capacity {
      high = trial
      lo = mid
    } else {
      low = trial
      hi = mid
    }
  }
  blend_profile(low, high, capacity - low.0[n], high.0[n] - low.0[n])
}

///|
/// When the short-name allowance also binds, price its one-unit discount
/// separately. A uniform discount based on the average number of escapes
/// can steer every event into the wrong group of text runs.
fn text_center(
  runs : Array[TextRun],
  capacity : Int32,
  named : Int32,
) -> (Array[Int32], Array[Int32]) {
  let n = runs.length()
  if named == 0 {
    return event_profile(runs, capacity, 0)
  }
  let mut high = event_profile(runs, capacity, TEXT_SCALE)
  if high.1[n] <= named {
    return high
  }
  let mut low = event_profile(runs, capacity, 0)
  if low.1[n] >= named {
    return low
  }
  let mut lo = 0
  let mut hi = TEXT_SCALE
  while lo + 1 < hi {
    let mid = (lo + hi) / 2
    let trial = event_profile(runs, capacity, mid)
    if trial.1[n] > named {
      high = trial
      hi = mid
    } else {
      low = trial
      lo = mid
    }
  }
  blend_profile(low, high, named - low.1[n], high.1[n] - low.1[n])
}

///|
/// Fit whole events, not fractional savings/event. For each event count
/// keep both possible preceding encodings. In particular, a cheap one-event
/// escape must not preclude a better two-event choice later in the file.
/// Bound scratch space for large inputs by following the two price profiles
/// bracketing the budget, instead of a runs × event-limit matrix.
fn allocate_runs(
  runs : Array[TextRun],
  spare : Int32,
  named : Int32,
) -> Array[Int32] {
  let n = runs.length()
  let capacity = if spare > 0 { spare } else { 0 }
  if n == 0 {
    return []
  }
  let mut demand = 0
  for run in runs {
    if run.refs < 4 {
      demand += run.short + (if run.join >= 0 { 1 } else { 0 })
    }
  }
  let (profile, predicted) = text_center(runs, capacity, named)
  // A useful plain run can need at most three references and six extra
  // events. Keep neighbouring whole choices on both sides of a price tie.
  let scarce = named > 0 && demand > named
  let radius = if scarce { 12 } else { 31 }
  let width = if capacity < 2 * radius { capacity + 1 } else { 2 * radius + 1 }
  fn start(center : Int32, limit : Int32, size : Int32) -> Int32 {
    if center < size / 2 {
      0
    } else if center - size / 2 > limit - size + 1 {
      limit - size + 1
    } else {
      center - size / 2
    }
  }
  let base = profile.map(x => start(x, capacity, width))
  // Keep rival name counts near the predicted use. A prefix that is
  // shorter now may be worse once a later run needs those names. Bound
  // additional traceback space independently of caller-provided limits.
  let room = 8_000_000 / n / (2 * width)
  let bins = if !scarce || room < 2 { 1 } else if room > 32 { 32 } else { room }
  let lanes = if bins > named { named + 1 } else { bins }
  let states = 2 * width * lanes
  let trace = []
  let mut best = Array::make(states, (-1, 0))
  let mut next = best.copy()
  best[0] = (0, named)
  for i, r in runs {
    let target = if !scarce || i + 1 == n || predicted[i + 1] > named {
      named
    } else {
      predicted[i + 1]
    }
    let offset = start(target, named, lanes)
    let back = FixedArray::make(states, (0).to_uint16())
    trace.push(back)
    for k in 0..<states {
      next[k] = (-1, 0)
    }
    for k, (score, remaining) in best {
      if score < 0 {
        continue
      }
      let joined = k % 2 == 1 && r.join >= 0
      // 0 = CDATA, 1 = literal with escapes, 2 = escape final bracket.
      // Like CDATA, choice 2 breaks a potential terminator for the next run.
      let choices = if r.refs >= 4 {
        1
      } else if r.bracket || (joined && r.after_gt) {
        3
      } else {
        2
      }
      for choice in 0..<choices {
        let plain = choice != 0
        let extra = if plain {
          r.extra + (if joined { r.join } else { 0 })
        } else {
          0
        }
        let dest = k / (2 * lanes) + base[i] + extra - base[i + 1]
        if dest < 0 || dest >= width {
          continue
        }
        let refs = r.short + (if joined { 1 } else { 0 })
        let used = if !plain {
          0
        } else if remaining < refs {
          remaining
        } else {
          refs
        }
        let gain = if plain {
          12 - 4 * (r.refs + (if joined { 1 } else { 0 }) + choice / 2) + used
        } else {
          0
        }
        let pos = named - remaining + used - offset
        let lane = if pos < 0 {
          0
        } else if pos >= lanes {
          lanes - 1
        } else {
          pos
        }
        let idx = 2 * (dest * lanes + lane) + choice % 2
        let value = score + gain
        // At a band edge, favour savings that do not depend on taking
        // names away from the suffix. Compare actual lengths on the last step.
        let (prior, left) = next[idx]
        let ahead = named - remaining + used - target
        let before = named - left - target
        let rank = value - (if ahead > 0 { ahead } else { 0 })
        let old_rank = prior - (if before > 0 { before } else { 0 })
        if rank > old_rank ||
          (
            rank == old_rank &&
            (value > prior || (value == prior && remaining - used > left))
          ) {
          next[idx] = (value, remaining - used)
          back[idx] = (k + choice / 2 * states).to_uint16()
        }
      }
    }
    let old = best
    best = next
    next = old
  }
  let mut last = 0
  for k, result in best {
    if result.0 > best[last].0 {
      last = k
    }
  }
  if best[last].0 < 0 {
    return Array::make(n, 0)
  }
  let plan = []
  for i = n - 1; i >= 0; i = i - 1 {
    let prev = trace[i][last].to_int()
    plan.push(if prev >= states { 2 } else { last % 2 })
    last = prev % states
  }
  plan
}

///|
/// CR needs a character reference to survive XML line normalization. Split
/// before the final '>' of a CDATA terminator, never inside a Unicode scalar.
fn write_text(
  w : StringBuilder,
  text : String,
  mode : TextMode,
  named : Ref[Int32],
) -> Int32 {
  let mut events = 0
  let mut previous_plain = false
  fn emit(
    run : StringView,
    special : Int32,
    terminal : Bool,
    after : Bool,
  ) -> Bool {
    if run.is_empty() {
      return false
    }
    events += 1
    let single = !terminal && special == 1 && run.length() == 1
    if !terminal && !after && special >= 4 {
      w.write_string("<![CDATA[")
      w.write_stringview(run)
      w.write_string("]]>")
      return false
    }
    if !terminal && !after && special == 0 {
      w.write_stringview(run)
      return true
    }
    if single {
      write_reference(w, if run == "<" { '<' } else { '&' }, named)
      return true
    }
    let choice = match mode {
      Normal =>
        if !terminal &&
          (
            special == 0 ||
            (
              special == 1 &&
              run.length() == text.length() &&
              run.has_prefix("<!DOCTYPE")
            )
          ) {
          1
        } else {
          0
        }
      MinEvents(runs) => {
        let mut pieces = 0
        let mut literal = false
        let mut short = 0
        for c in run {
          if c == '&' || c == '<' {
            pieces += 1
            literal = false
            if c == '<' {
              short += 1
            }
          } else if !literal {
            literal = true
            pieces += 1
          }
        }
        let join = if !after {
          -1
        } else if run.length() == 1 ||
          run[1:].has_prefix("<") ||
          run[1:].has_prefix("&") {
          0
        } else {
          1
        }
        let bracket = terminal &&
          (run == "]]" || run.has_suffix("&]]") || run.has_suffix("<]]"))
        let after_gt = terminal && after && run == ">]]"
        runs.push({
          extra: pieces - 1,
          refs: special,
          short,
          join,
          bracket,
          after_gt,
        })
        0
      }
      Compact(plan) => plan.pop().unwrap()
    }
    if choice != 0 {
      let escape = previous_plain && after
      if escape {
        write_reference(w, '>', named)
      }
      let content = if choice == 2 { run[:run.length() - 2] } else { run }
      let body = if escape { content[1:] } else { content }
      let mut literal = false
      for c in body {
        if c == '<' || c == '&' {
          write_reference(w, c, named)
          events += 1
          literal = false
        } else {
          w.write_char(c)
          if !literal {
            events += 1
          }
          literal = true
        }
      }
      if choice == 2 {
        w.write_string("&#93;]")
        events += 1 // The closing ']' shares its literal with the next '>'.
      }
      if !escape {
        events -= 1
      }
    } else {
      w.write_string("<![CDATA[")
      w.write_stringview(run)
      w.write_string("]]>")
    }
    choice == 1
  }
  let mut start = 0
  let mut pos = 0
  let mut brackets = 0
  let mut special = 0
  let mut after = false
  for ch in text {
    if ch == '\r' || (ch == '>' && brackets >= 2) {
      previous_plain = emit(text[start:pos], special, ch == '>', after)
      after = ch == '>'
      start = pos
      special = 0
      if ch == '\r' {
        w.write_string("&#13;")
        events += 1
        start += 1
      }
    }
    if ch == '&' || ch == '<' {
      special += 1
    }
    brackets = if ch == ']' { brackets + 1 } else { 0 }
    pos += if ch.to_int() > 0xffff { 2 } else { 1 }
  }
  ignore(emit(text[start:pos], special, false, after))
  events
}

///|
/// Only the graph writer adds these optional defaults. They can be inferred
/// from the graph on read. Never strip attributes from the file model.
fn graph_default(tag : String, key : String, value : String) -> Bool {
  match (tag, key) {
    (
      "ANNOTATION_DOCUMENT",
      "FORMAT"
      | "xmlns:xsi"
      | "xsi:noNamespaceSchemaLocation",
    )
    | ("HEADER", "TIME_UNITS")
    | ("LINGUISTIC_TYPE", "TIME_ALIGNABLE") => true
    ("MEDIA_DESCRIPTOR", "TIME_ORIGIN") => value == "0"
    ("MEDIA_DESCRIPTOR", "RELATIVE_MEDIA_URL")
    | ("TIER", "PARTICIPANT" | "ANNOTATOR") => value.is_empty()
    _ => false
  }
}

///|
/// Both callers validate the complete model before entering this traversal.
/// Names are checked by the EAF grammar; all values go through the encoders.
fn write_element(
  w : StringBuilder,
  e : Element,
  graph : Bool,
  mode : TextMode,
  named : Ref[Int32],
) -> Int32 {
  let paired = graph &&
    mode is Normal &&
    (match e.name {
      "HEADER" | "TIME_ORDER" | "TIER" | "ANNOTATION_VALUE" | "PROPERTY" => true
      _ => false
    })
  w.write_char('<')
  w.write_string(e.name)
  for (key, value) in e.attributes {
    if graph && mode is Compact(_) && graph_default(e.name, key, value) {
      continue
    }
    w.write_char(' ')
    w.write_string(key)
    w.write_char('=')
    write_attribute(w, instance_scalar(key, value), named)
  }
  if !paired && e.text.is_empty() && e.children.is_empty() {
    w.write_string("/>")
    return 1
  }
  w.write_char('>')
  let mut events = 2
  if !e.text.is_empty() {
    events += write_text(w, e.text, mode, named)
  }
  for child in e.children {
    events += write_element(w, child, graph, mode, named)
  }
  w.write_string("</")
  w.write_string(e.name)
  w.write_char('>')
  events
}

///|
/// Input limits are not output restrictions. Prefer a representation that
/// can be read back under the same limits without relaxing either one.
fn encode_root(
  root : Element,
  limits : Limits,
  graph~ : Bool = false,
) -> String {
  fn render(mode : TextMode) -> (String, Int32, Int32) {
    let named = Ref(NAMED_UNITS)
    let w = StringBuilder()
    let events = write_element(w, root, graph, mode, named) + 1 // EOF
    (w.to_string(), events, named.val)
  }
  let (xml, events, _) = render(Normal)
  if events <= limits.nodes && xml.length() <= limits.input_units {
    return xml
  }
  // Count from a self-closing baseline before trading spare events for
  // shorter text. A single document may be tight on both limits.
  let runs = []
  let (minimal, used, named) = render(MinEvents(runs))
  if minimal.length() <= limits.input_units {
    return minimal
  }
  let plan = allocate_runs(runs, limits.nodes - used, named)
  render(Compact(plan)).0
}

///|
fn check_attrs(
  xs : Array[(String, String)],
  allowed : Array[String],
  required : Array[String],
) -> Unit raise EafError {
  let seen : Map[String, Bool] = Map([])
  for (name, value) in xs {
    guard allowed.contains(name) else {
      raise Unsupported("metadata attribute \{name}")
    }
    guard !seen.contains(name) else {
      raise Invalid("duplicate metadata attribute")
    }
    seen[name] = true
    xml_text(value)
    check_uri_attribute(name, value)
  }
  for name in required {
    guard seen.contains(name) else {
      raise Invalid("missing metadata attribute \{name}")
    }
  }
}

///|
fn metadata_shape(
  e : Element,
  version : String,
  depth : Int32,
  limits : Limits,
  count : Ref[Int32],
) -> Unit raise EafError {
  guard depth <= limits.depth else { raise Budget("metadata depth") }
  count.val += 1
  guard count.val <= limits.nodes else { raise Budget("metadata nodes") }
  let (allowed, required, children, textual) = match e.name {
    "LICENSE" => (["LICENSE_URL"], [], [], true)
    "CONSTRAINT" => (["STEREOTYPE", "DESCRIPTION"], ["STEREOTYPE"], [], false)
    "LINKED_FILE_DESCRIPTOR" =>
      (
        [
          "LINK_URL", "RELATIVE_LINK_URL", "MIME_TYPE", "TIME_ORIGIN", "ASSOCIATED_WITH",
        ],
        ["LINK_URL", "MIME_TYPE"],
        [],
        false,
      )
    "LOCALE" =>
      (
        ["LANGUAGE_CODE", "COUNTRY_CODE", "VARIANT"],
        ["LANGUAGE_CODE"],
        [],
        false,
      )
    "LANGUAGE" =>
      (["LANG_ID", "LANG_DEF", "LANG_LABEL"], ["LANG_ID"], [], false)
    "CONTROLLED_VOCABULARY" =>
      (["CV_ID", "EXT_REF"], ["CV_ID"], ["DESCRIPTION", "CV_ENTRY_ML"], false)
    "DESCRIPTION" => (["LANG_REF"], ["LANG_REF"], [], true)
    "CV_ENTRY_ML" => (["CVE_ID", "EXT_REF"], ["CVE_ID"], ["CVE_VALUE"], false)
    "CVE_VALUE" => (["LANG_REF", "DESCRIPTION"], ["LANG_REF"], [], true)
    "LEXICON_REF" =>
      (
        [
          "LEX_REF_ID", "NAME", "TYPE", "URL", "LEXICON_ID", "LEXICON_NAME", "DATCAT_ID",
          "DATCAT_NAME",
        ],
        ["LEX_REF_ID", "NAME", "TYPE", "URL", "LEXICON_ID", "LEXICON_NAME"],
        [],
        false,
      )
    "EXTERNAL_REF" =>
      (
        ["EXT_REF_ID", "TYPE", "VALUE"],
        ["EXT_REF_ID", "TYPE", "VALUE"],
        [],
        false,
      )
    "REF_LINK_SET" => {
      guard version == "3.0" else {
        raise Unsupported("reference links require EAF 3.0")
      }
      (
        ["LINK_SET_ID", "LINK_SET_NAME", "EXT_REF", "LANG_REF", "CV_REF"],
        ["LINK_SET_ID"],
        ["CROSS_REF_LINK", "GROUP_REF_LINK"],
        false,
      )
    }
    "CROSS_REF_LINK" =>
      (
        [
          "REF_LINK_ID", "REF_LINK_NAME", "EXT_REF", "LANG_REF", "CVE_REF", "REF_TYPE",
          "REF1", "REF2", "DIRECTIONALITY",
        ],
        ["REF_LINK_ID", "REF1", "REF2"],
        [],
        true,
      )
    "GROUP_REF_LINK" =>
      (
        [
          "REF_LINK_ID", "REF_LINK_NAME", "EXT_REF", "LANG_REF", "CVE_REF", "REF_TYPE",
          "REFS",
        ],
        ["REF_LINK_ID", "REFS"],
        [],
        true,
      )
    _ => raise Unsupported("metadata element \{e.name}")
  }
  check_attrs(e.attributes, allowed, required)
  xml_text(e.text)
  guard textual ||
    (if children.is_empty() { e.text.is_empty() } else { xml_space(e.text) }) else {
    raise Invalid("text in structural metadata")
  }
  let mut entries_started = false
  for child in e.children {
    guard children.contains(child.name) else {
      raise Invalid("metadata child placement")
    }
    if e.name == "CONTROLLED_VOCABULARY" {
      if child.name == "CV_ENTRY_ML" {
        entries_started = true
      } else {
        guard !entries_started else {
          raise Invalid("vocabulary description follows entries")
        }
      }
    }
    metadata_shape(child, version, depth + 1, limits, count)
  }
  if e.name == "CV_ENTRY_ML" {
    guard !e.children.is_empty() else {
      raise Invalid("empty multilingual vocabulary entry")
    }
  }
  if e.name == "EXTERNAL_REF" {
    guard ["iso12620", "ecv", "cve_id", "lexen_id", "resource_url"].contains(
      attr(e.attributes, "TYPE").unwrap(),
    ) else {
      raise Invalid("external reference type")
    }
  }
  if attr(e.attributes, "DIRECTIONALITY") is Some(direction) {
    guard ["undirected", "unidirectional", "bidirectional"].contains(direction) else {
      raise Invalid("reference link direction")
    }
  }
  if attr(e.attributes, "TIME_ORIGIN") is Some(value) {
    ignore(parse_signed_milliseconds(value))
  }
}

///|
fn id_words(value : String) -> Array[String] {
  value
  .replace_all(old="\t", new=" ")
  .replace_all(old="\n", new=" ")
  .replace_all(old="\r", new=" ")
  .split(" ")
  .map(fn(s) { s.to_owned() })
  .filter(fn(s) { !s.is_empty() })
  .collect()
}

///|
fn register_id(ids : Map[String, Bool], id : String) -> Unit raise EafError {
  validate_xml_id(id)
  guard !ids.contains(id) else { raise Invalid("XML ID collision in metadata") }
  ids[id] = true
}

///|
fn check_reference(
  attrs : Array[(String, String)],
  key : String,
  targets : Map[String, Bool],
  many~ : Bool = false,
) -> Unit raise EafError {
  if attr(attrs, key) is Some(value) {
    let refs = if many { id_words(value) } else { [value] }
    guard !refs.is_empty() else { raise Invalid("empty metadata reference") }
    for reference in refs {
      guard targets.contains(reference) else {
        raise Invalid("unresolved metadata reference \{key}")
      }
    }
  }
}

///|
fn media_groups(e : Extensions) -> Map[String, Array[ObjectAttributes]] {
  let groups : Map[String, Array[ObjectAttributes]] = Map([])
  for x in e.media_attributes {
    match groups.get(x.id) {
      Some(group) => group.push(x)
      None => groups[x.id] = [x]
    }
  }
  groups
}

///|
fn validate_object_attrs(
  xs : Array[ObjectAttributes],
  targets : Map[String, Bool],
  allowed : Array[String],
) -> Unit raise EafError {
  let seen : Map[String, Bool] = Map([])
  for x in xs {
    guard targets.contains(x.id) && !seen.contains(x.id) else {
      raise Invalid("orphan or duplicate object metadata")
    }
    seen[x.id] = true
    check_attrs(x.values, allowed, [])
  }
}

///|
fn validate_extensions(
  d : Document,
  ix : GraphIndex,
  ids : Map[String, Bool],
  limits : Limits,
) -> Unit raise EafError {
  let e = d.extensions
  check_attrs(e.header_attributes, ["MEDIA_FILE"], [])
  let languages : Map[String, Bool] = Map([])
  let locales : Map[String, Bool] = Map([])
  let external : Map[String, Bool] = Map([])
  let lexicons : Map[String, Bool] = Map([])
  let vocabularies : Map[String, Bool] = Map([])
  let bindings : Map[String, FileVocabulary] = Map([])
  let link_targets : Map[String, Bool] = Map([])
  let tiers : Map[String, Bool] = Map([])
  let types : Map[String, Bool] = Map([])
  let constraints : Map[String, Bool] = Map([])
  for id, _ in ix.annotations {
    link_targets[id] = true
  }
  for t in d.tiers {
    tiers[t.id] = true
  }
  for t in d.types {
    types[t.id] = true
  }
  let count = Ref(0)
  for node in e.header_elements {
    guard node.name == "LINKED_FILE_DESCRIPTOR" else {
      raise Invalid("header metadata placement")
    }
    metadata_shape(node, d.version, 1, limits, count)
  }
  for node in e.elements {
    guard [
      "LICENSE", "CONSTRAINT", "LOCALE", "LANGUAGE", "CONTROLLED_VOCABULARY", "LEXICON_REF",
      "REF_LINK_SET", "EXTERNAL_REF",
    ].contains(node.name) else {
      raise Invalid("root metadata placement")
    }
    metadata_shape(node, d.version, 1, limits, count)
    let (key, target) = match node.name {
      "CONSTRAINT" => {
        let id = attr(node.attributes, "STEREOTYPE").unwrap()
        guard parse_constraint(id) != Independent && !constraints.contains(id) else {
          raise Invalid("empty or duplicate constraint declaration")
        }
        constraints[id] = true
        continue
      }
      "LANGUAGE" => ("LANG_ID", languages)
      "LOCALE" => ("LANGUAGE_CODE", locales)
      "EXTERNAL_REF" => ("EXT_REF_ID", external)
      "LEXICON_REF" => ("LEX_REF_ID", lexicons)
      "REF_LINK_SET" => ("LINK_SET_ID", Map([]))
      "CONTROLLED_VOCABULARY" => {
        let id = attr(node.attributes, "CV_ID").unwrap()
        guard !id.is_empty() && !vocabularies.contains(id) else {
          raise Invalid("duplicate or empty vocabulary ID")
        }
        vocabularies[id] = true
        bindings[id] = index_vocabulary(node)
        continue
      }
      _ => continue
    }
    let id = attr(node.attributes, key).unwrap()
    register_id(ids, id)
    target[id] = true
    if node.name == "REF_LINK_SET" {
      for link in node.children {
        let id = attr(link.attributes, "REF_LINK_ID").unwrap()
        register_id(ids, id)
        link_targets[id] = true
      }
    }
  }
  let counts : Map[String, Int32] = Map([])
  for m in d.media {
    counts[m.url] = counts.get(m.url).unwrap_or(0) + 1
  }
  for url, attrs in media_groups(e) {
    guard counts.get(url) == Some(attrs.length()) else {
      raise Invalid("orphan or ambiguous media metadata")
    }
    for x in attrs {
      check_attrs(x.values, ["EXTRACTED_FROM"], [])
    }
  }
  validate_object_attrs(e.tier_attributes, tiers, [
    "DEFAULT_LOCALE", "EXT_REF", "LANG_REF",
  ])
  validate_object_attrs(e.type_attributes, types, [
    "CONTROLLED_VOCABULARY_REF", "EXT_REF", "LEXICON_REF", "GRAPHIC_REFERENCES",
  ])
  let annotations : Map[String, Bool] = Map([])
  for id, _ in ix.annotations {
    annotations[id] = true
  }
  validate_object_attrs(e.annotation_attributes, annotations, [
    "EXT_REF", "LANG_REF", "CVE_REF", "SVG_REF",
  ])
  for x in e.tier_attributes {
    check_reference(x.values, "DEFAULT_LOCALE", locales)
    check_reference(x.values, "LANG_REF", languages)
    check_reference(x.values, "EXT_REF", external)
  }
  for x in e.type_attributes {
    check_reference(x.values, "CONTROLLED_VOCABULARY_REF", vocabularies)
    check_reference(x.values, "LEXICON_REF", lexicons)
    check_reference(x.values, "EXT_REF", external)
    if attr(x.values, "GRAPHIC_REFERENCES") is Some(value) {
      ignore(parse_boolean(value))
    }
  }
  for x in e.annotation_attributes {
    check_reference(x.values, "LANG_REF", languages)
    check_reference(x.values, "EXT_REF", external, many=true)
    let (ti, ai) = ix.annotations.get(x.id).unwrap()
    if attr(x.values, "SVG_REF") != None {
      guard d.tiers[ti].annotations[ai] is Aligned(_, _, _, _) else {
        raise Invalid("SVG_REF on reference annotation")
      }
    }
    if attr(x.values, "CVE_REF") is Some(entry) {
      let tier = d.tiers[ti]
      let kind = object_attrs(e.type_attributes, tier.linguistic_type)
      validate_cv_binding(
        bindings,
        attr(kind, "CONTROLLED_VOCABULARY_REF"),
        object_attrs(e.tier_attributes, tier.id),
        x.values,
        entry,
        Some(annotation_value(tier.annotations[ai])),
      )
    }
  }
  check_vocabulary_sources(e.elements)
  for node in e.elements {
    check_reference(
      node.attributes,
      "EXT_REF",
      external,
      many=node.name == "REF_LINK_SET",
    )
    check_reference(node.attributes, "LANG_REF", languages)
    check_reference(node.attributes, "CV_REF", vocabularies)
    if node.name == "CONTROLLED_VOCABULARY" {
      let entries : Map[String, Bool] = Map([])
      let descriptions : Map[String, Bool] = Map([])
      for child in node.children {
        check_reference(child.attributes, "EXT_REF", external)
        if child.name == "DESCRIPTION" {
          check_reference(child.attributes, "LANG_REF", languages)
          let language = attr(child.attributes, "LANG_REF").unwrap()
          guard !descriptions.contains(language) else {
            raise Invalid("duplicate vocabulary description language")
          }
          descriptions[language] = true
        } else {
          let entry = attr(child.attributes, "CVE_ID").unwrap()
          guard !entry.is_empty() && !entries.contains(entry) else {
            raise Invalid("duplicate vocabulary entry")
          }
          entries[entry] = true
          let seen : Map[String, Bool] = Map([])
          for value in child.children {
            check_reference(value.attributes, "LANG_REF", languages)
            let lang = attr(value.attributes, "LANG_REF").unwrap()
            guard !seen.contains(lang) else {
              raise Invalid("duplicate vocabulary entry language")
            }
            seen[lang] = true
          }
        }
      }
    }
    if node.name == "REF_LINK_SET" {
      for link in node.children {
        check_reference(link.attributes, "EXT_REF", external, many=true)
        check_reference(link.attributes, "LANG_REF", languages)
        if attr(link.attributes, "CVE_REF") is Some(entry) {
          validate_cv_binding(
            bindings,
            attr(node.attributes, "CV_REF"),
            node.attributes,
            link.attributes,
            entry,
            None,
          )
        }
        check_reference(link.attributes, "REF1", link_targets)
        check_reference(link.attributes, "REF2", link_targets)
        check_reference(link.attributes, "REFS", link_targets, many=true)
      }
    }
  }
}
