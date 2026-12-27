///|
/// Compare XML IDs, references and typed scalars in their value space.
/// In particular, do NOT trim string keys (tier, type, CV and entry IDs),
/// labels, AUTHOR or annotation text.
fn graph_attribute(key : String, value : String) -> String {
  match key {
    "DATE"
    | "TIME_ALIGNABLE"
    | "GRAPHIC_REFERENCES"
    | "TIME_VALUE"
    | "TIME_ORIGIN"
    | "TIME_SLOT_ID"
    | "ANNOTATION_ID"
    | "LANGUAGE_CODE"
    | "LANG_ID"
    | "STEREOTYPE"
    | "LEX_REF_ID"
    | "EXT_REF_ID"
    | "LINK_SET_ID"
    | "REF_LINK_ID" => schema_token(value)
    _ if schema_idref(key) => schema_token(value)
    _ => value
  }
}

///|
fn attribute(n : Element, key : String) -> String? {
  attr(n.attributes, key)
}

///|
fn required(n : Element, key : String) -> String raise EafError {
  match attribute(n, key) {
    Some(s) => {
      guard !s.is_empty() else {
        raise Invalid("empty required attribute \{key}")
      }
      s
    }
    None => raise Invalid("missing attribute \{key}")
  }
}

///|
/// QName has collapsed whitespace. Normalize it also on caller-built
/// files because some independent readers compare xsi:type literally.
/// Namespace declarations (including xmlns:type) are not instance fields.
fn instance_scalar(key : String, value : String) -> String {
  if key.has_suffix(":type") && key != "xmlns:type" {
    schema_token(value)
  } else {
    value
  }
}

///|
fn xml_tree(text : String, limits : Limits) -> Element raise EafError {
  guard limits.input_units > 0 && limits.nodes > 0 && limits.depth > 0 else {
    raise Budget("invalid XML limits")
  }
  guard text.length() <= limits.input_units else {
    raise Budget("XML input too large")
  }
  reject_dtd(text)
  let reader = @xml.Reader::from_string(text)
  let stack : Array[(Element, StringBuilder)] = []
  let roots : Array[Element] = []
  let mut count = 0
  while true {
    let ev = reader.read_event() catch {
      @xml.At(error=@xml.InvalidEntity("entity expansion limit exceeded"), ..) =>
        raise Budget("XML entity expansion limit exceeded")
      _ => raise Xml("malformed XML")
    }
    count += 1
    guard count <= limits.nodes else {
      raise Budget("XML node/event budget exceeded")
    }
    match ev.kind {
      @xml.Start(e) | @xml.Empty(e) => {
        guard !e.name.contains(":") else {
          raise Unsupported("namespaced EAF elements")
        }
        // A larger tier budget must not expose the recursive projection to
        // arbitrary XML nesting. Both supported EAF schemas are much shallower.
        guard stack.length() < limits.depth && stack.length() < 32 else {
          raise Budget("XML nesting too deep")
        }
        let n : Element = {
          name: e.name,
          attributes: e.attributes.map(a => {
            (a.name, instance_scalar(a.name, a.value))
          }),
          children: [],
          text: "",
        }
        if ev.kind is @xml.Start(_) {
          stack.push((n, StringBuilder()))
        } else if stack.is_empty() {
          roots.push(n)
        } else {
          stack[stack.length() - 1].0.children.push(n)
        }
      }
      @xml.End(_) => {
        guard stack.pop() is Some((open, content)) else {
          raise Xml("unexpected closing tag")
        }
        let n = { ..open, text: content.to_string(), }
        if stack.is_empty() {
          roots.push(n)
        } else {
          stack[stack.length() - 1].0.children.push(n)
        }
      }
      @xml.PI(target~, ..) => {
        guard !target.contains(":") else {
          raise Xml("colon in processing instruction target")
        }
      }
      @xml.Text(s) | @xml.CData(s) =>
        if !stack.is_empty() {
          stack[stack.length() - 1].1.write_string(s)
        } else {
          guard xml_space(s) else { raise Xml("text outside root") }
        }
      @xml.DocType(_) => raise Unsupported("DTD")
      @xml.Decl(encoding~, ..) =>
        match encoding {
          Some(enc) => {
            guard enc.to_lower() == "utf-8" else {
              raise Unsupported("XML encoding; supply decoded UTF-8")
            }
          }
          None => ()
        }
      @xml.Eof => break
      _ => ()
    }
  }
  guard roots.length() == 1 else { raise Invalid("expected one document root") }
  roots[0]
}

///|
fn attrs_only(n : Element, allowed : Array[String]) -> Unit raise EafError {
  for (name, _) in n.attributes {
    guard allowed.contains(name) else { raise Unsupported("attribute \{name}") }
  }
}

///|
fn structural(n : Element) -> Unit raise EafError {
  guard xml_space(n.text) else {
    raise Invalid("text outside ANNOTATION_VALUE or PROPERTY")
  }
}

///|
fn empty_content(n : Element) -> Unit raise EafError {
  guard n.text.is_empty() else { raise Invalid("text in empty element") }
}

///|
fn leaf(n : Element) -> Unit raise EafError {
  guard n.children.is_empty() else {
    raise Invalid("nested content in leaf element")
  }
}

///|
fn parse_milliseconds(s : String) -> Int64 raise EafError {
  // TIME_VALUE is unsigned. In particular, -0 must not become a valid slot
  // by passing through the signed TIME_ORIGIN parser first.
  let digits = schema_token(s).to_array()
  guard !digits.is_empty() else { raise Invalid("empty TIME_VALUE") }
  let mut value = 0L
  for digit in digits {
    guard digit.is_ascii_digit() else { raise Invalid("nondecimal TIME_VALUE") }
    value = value * 10L + (digit.to_int() - 48).to_int64()
    guard value <= 4294967295L else {
      raise Invalid("TIME_VALUE outside xsd:unsignedInt")
    }
  }
  value
}

///|
/// Public structural probe for editors that need root recognition before import.
pub fn is_eaf_xml(text : String) -> Bool {
  default_limits().is_eaf_xml(text)
}

///|
/// `is_eaf_xml` with explicit limits for this operation and all nested checks.
pub fn Limits::is_eaf_xml(limits : Limits, text : String) -> Bool {
  try {
    let n = xml_tree(text, limits)
    // Keep the lightweight root-only probe for legacy and incomplete inputs.
    // Nonstandard hint prefixes must resolve as actual schema annotations.
    ignore(checked_namespaces(n, Map([]), legacy=true)) catch {
      _ => validate_file({ root: n, }, limits~)
    }
    structural(n)
    n.name == "ANNOTATION_DOCUMENT"
  } catch {
    _ => false
  }
}

///|
fn parse_boolean(value : String) -> Bool raise EafError {
  match value {
    "true" | "1" => true
    "false" | "0" => false
    _ => raise Invalid("invalid boolean")
  }
}

///|
fn parse_signed_milliseconds(value : String) -> Int64 raise EafError {
  let cs = schema_token(value).to_array()
  guard !cs.is_empty() else { raise Invalid("empty signed time") }
  let negative = cs[0] == '-'
  let start = if negative || cs[0] == '+' { 1 } else { 0 }
  guard start < cs.length() else { raise Invalid("invalid signed time") }
  // Accumulate negatively so MIN_INT64 is representable without negation overflow.
  let limit = if negative {
    -9223372036854775808L
  } else {
    -9223372036854775807L
  }
  let mut n = 0L
  for i = start; i < cs.length(); i = i + 1 {
    guard cs[i].is_ascii_digit() else {
      raise Invalid("nondecimal signed time")
    }
    let digit = (cs[i].to_int() - 48).to_int64()
    guard n >= limit / 10L else { raise Invalid("signed time overflow") }
    n *= 10L
    guard n >= limit + digit else { raise Invalid("signed time overflow") }
    n -= digit
  }
  if negative {
    n
  } else {
    -n
  }
}

///|
fn xml_space(value : String) -> Bool {
  for c in value.to_array() {
    if c != ' ' && c != '\t' && c != '\r' && c != '\n' {
      return false
    }
  }
  true
}

///|
fn markup_at(cs : Array[Char], pos : Int32, token : Array[Char]) -> Bool {
  if pos + token.length() > cs.length() {
    return false
  }
  for i, c in token {
    if cs[pos + i] != c {
      return false
    }
  }
  true
}

///|
/// Refuse declarations BEFORE the XML reader can expand them, not literals in
/// comments, CDATA or processing instructions. Input is already size-budgeted.
fn reject_dtd(text : String) -> Unit raise EafError {
  let cs = text.to_array()
  let openers = ["<!--".to_array(), "<![CDATA[".to_array(), "<?".to_array()]
  let closers = ["-->".to_array(), "]]>".to_array(), "?>".to_array()]
  let dtd = "<!DOCTYPE".to_array()
  let entity = "<!ENTITY".to_array()
  let mut pos = 0
  while pos < cs.length() {
    let mut skipped = false
    for i, opener in openers {
      if markup_at(cs, pos, opener) {
        pos += opener.length()
        while pos < cs.length() && !markup_at(cs, pos, closers[i]) {
          pos += 1
        }
        guard pos < cs.length() else { raise Xml("unterminated XML literal") }
        pos += closers[i].length()
        skipped = true
        break
      }
    }
    if skipped {
      continue
    }
    guard !markup_at(cs, pos, dtd) && !markup_at(cs, pos, entity) else {
      raise Unsupported("DTD and entity declarations")
    }
    pos += 1
  }
}
