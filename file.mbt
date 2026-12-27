///|
/// Complete structured EAF 3.0 interchange document (annotation or CV resource).
/// Unlike Document this model does not impose time-aligned editing policies.
#derive(Debug, Eq)
pub(all) struct EafFile {
  root : Element
}

///|
pub extend EafFile with @debug.Debug::{to_repr}

///|
pub extend EafFile with Eq::{equal, not_equal}

///|
/// Some schema readers reject surrounding whitespace on dateTime values.
/// Normalize the typed root DATE, including on caller-built file models.
fn canonical_root_date(root : Element) -> Element {
  {
    ..root,
    attributes: root.attributes.map(fn(a) {
      if a.0 == "DATE" {
        (a.0, schema_token(a.1))
      } else {
        a
      }
    }),
  }
}

///|
/// Parse decoded XML, validate the full EAF 3.0 schema surface and references.
pub fn parse_file(
  text : String,
  limits~ : Limits = default_limits(),
) -> EafFile raise EafError {
  let file = EafFile::{ root: canonical_root_date(xml_tree(text, limits)), }
  validate_file(file, limits~)
  file
}

///|
/// Preserve every standard element, attribute, optional omission and text value.
/// XML formatting, entity spelling and comments are not data-model properties.
pub fn write_file(
  file : EafFile,
  limits~ : Limits = default_limits(),
) -> String raise EafError {
  validate_file(file, limits~)
  encode_root(canonical_root_date(file.root), limits)
}

///|
/// Explicit projection to the stricter millisecond-based editable graph model.
/// Unsupported graph policies do not make the interchange file malformed.
pub fn file_document(
  file : EafFile,
  limits~ : Limits = default_limits(),
) -> Document raise EafError {
  project_graph(file.root, limits, legacy=false)
}

///|
pub fn document_file(d : Document) -> EafFile raise EafError {
  default_limits().document_file(d)
}

///|
/// `document_file` with explicit limits for this operation and all nested checks.
pub fn Limits::document_file(
  limits : Limits,
  d : Document,
) -> EafFile raise EafError {
  ignore(validated_graph(d, limits))
  let file = EafFile::{ root: canonical_root_date(document_root(d)), }
  validate_file(file, limits~)
  file
}

///|
fn file_map(e : Element, f : (Element) -> Element) -> Element {
  f({
    ..e,
    attributes: e.attributes.copy(),
    children: e.children.map(fn(c) { file_map(c, f) }),
  })
}

///|
fn file_annotation(e : Element) -> Bool {
  e.name == "ALIGNABLE_ANNOTATION" || e.name == "REF_ANNOTATION"
}

///|
/// Transactional rename updates every matching XML IDREF and IDREFS token.
/// Text values, CV entry names and unrelated string attributes are untouched.
pub fn file_rename_annotation(
  file : EafFile,
  old : String,
  fresh : String,
) -> EafFile raise EafError {
  default_limits().file_rename_annotation(file, old, fresh)
}

///|
/// `file_rename_annotation` with explicit limits for this operation and all nested checks.
pub fn Limits::file_rename_annotation(
  limits : Limits,
  file : EafFile,
  old : String,
  fresh : String,
) -> EafFile raise EafError {
  validate_file(file, limits~)
  validate_xml_id(fresh)
  guard fresh == schema_token(fresh) else {
    raise Invalid("noncanonical new ID")
  }
  let found = Ref(false)
  let root = file_map(file.root, fn(e) {
    let is_annotation = file_annotation(e)
    let values = e.attributes.map(fn(pair) {
      let (name, value) = pair
      if is_annotation && name == "ANNOTATION_ID" && schema_token(value) == old {
        found.val = true
        (name, fresh)
      } else if schema_idref(name) {
        let refs = id_words(value)
        if refs.contains(old) {
          (
            name,
            refs.map(fn(id) { if id == old { fresh } else { id } }).join(" "),
          )
        } else {
          pair
        }
      } else {
        pair
      }
    })
    { ..e, attributes: values, }
  })
  guard found.val else { raise Invalid("missing: " + "annotation " + old) }
  let result = EafFile::{ root, }
  validate_file(result, limits~)
  result
}

///|
/// Set a free-text value without interpreting its time slots; clear CVE_REF.
/// Use file_select_cv to retain a checked controlled-vocabulary binding.
pub fn file_set_value(
  file : EafFile,
  id : String,
  value : String,
) -> EafFile raise EafError {
  default_limits().file_set_value(file, id, value)
}

///|
/// `file_set_value` with explicit limits for this operation and all nested checks.
pub fn Limits::file_set_value(
  limits : Limits,
  file : EafFile,
  id : String,
  value : String,
) -> EafFile raise EafError {
  update_annotation_value(file, id, value, None, limits)
}

///|
fn update_annotation_value(
  file : EafFile,
  id : String,
  value : String,
  binding : (String, String)?,
  limits : Limits,
) -> EafFile raise EafError {
  validate_file(file, limits~)
  xml_text(value)
  let found = Ref(false)
  let root = file_map(file.root, fn(e) {
    if file_annotation(e) &&
      attr(e.attributes, "ANNOTATION_ID").map(schema_token) == Some(id) {
      found.val = true
      {
        ..e,
        attributes: match binding {
          None => e.attributes.filter(fn(p) { p.0 != "CVE_REF" })
          Some((entry, language)) => bound_attrs(e.attributes, entry, language)
        },
        children: e.children.map(fn(c) {
          if c.name == "ANNOTATION_VALUE" {
            { ..c, text: value, }
          } else {
            c
          }
        }),
      }
    } else {
      e
    }
  })
  guard found.val else { raise Invalid("missing: " + "annotation " + id) }
  let result = EafFile::{ root, }
  validate_file(result, limits~)
  result
}

///|
/// Change a slot's exact unsigned-32-bit value or keep it explicitly unaligned.
/// Frame units remain frame units; no hidden conversion to milliseconds occurs.
pub fn file_set_time(
  file : EafFile,
  id : String,
  value : Int64?,
) -> EafFile raise EafError {
  default_limits().file_set_time(file, id, value)
}

///|
/// `file_set_time` with explicit limits for this operation and all nested checks.
pub fn Limits::file_set_time(
  limits : Limits,
  file : EafFile,
  id : String,
  value : Int64?,
) -> EafFile raise EafError {
  validate_file(file, limits~)
  if value is Some(n) {
    guard n >= 0L && n <= 4294967295L else { raise Invalid("TIME_VALUE range") }
  }
  let found = Ref(false)
  let root = file_map(file.root, fn(e) {
    if e.name == "TIME_SLOT" &&
      attr(e.attributes, "TIME_SLOT_ID").map(schema_token) == Some(id) {
      found.val = true
      let attrs = e.attributes.filter(fn(pair) { pair.0 != "TIME_VALUE" })
      if value is Some(n) {
        attrs.push(("TIME_VALUE", n.to_string()))
      }
      { ..e, attributes: attrs, }
    } else {
      e
    }
  })
  guard found.val else { raise Invalid("missing: " + "time slot " + id) }
  let result = EafFile::{ root, }
  validate_file(result, limits~)
  result
}

///|
/// An empty entry map with EXT_REF denotes a resource request, even if the
/// vocabulary includes descriptions. CV_ID and CVE_ID are strings, not XML IDs.
priv struct FileVocabulary {
  external : Bool
  entries : Map[String, Element]
}

///|
priv struct VocabularyIndex {
  primary : Map[String, FileVocabulary]
  supplied : Map[String, Array[FileVocabulary]]
  languages : Map[String, Bool]
}

///|
fn index_vocabularies(
  file : EafFile,
  resources : Array[EafFile],
  limits : Limits,
) -> VocabularyIndex raise EafError {
  validate_file(file, limits~)
  let primary : Map[String, FileVocabulary] = Map([])
  let supplied : Map[String, Array[FileVocabulary]] = Map([])
  let languages = schema_key(file.root, ["LANGUAGE"], "LANG_ID")
  for i, source in [file] + resources {
    if i != 0 {
      validate_file(source, limits~)
      guard source.root.name == "CV_RESOURCE" else {
        raise Invalid("expected external CV_RESOURCE")
      }
    }
    check_vocabulary_sources(source.root.children)
    // In a standalone ECV the schema's IDREF alone does not establish ID kind.
    if source.root.name == "CV_RESOURCE" {
      let declared = schema_key(source.root, ["LANGUAGE"], "LANG_ID")
      for
        path in [
          ["CONTROLLED_VOCABULARY", "DESCRIPTION"],
          ["CONTROLLED_VOCABULARY", "CV_ENTRY_ML", "CVE_VALUE"],
        ] {
        for e in schema_select(source.root, path) {
          let lang = schema_token(attr(e.attributes, "LANG_REF").unwrap())
          guard declared.contains(lang) else {
            raise Invalid("undeclared resource language \{lang}")
          }
        }
      }
    }
    for cv in schema_select(source.root, ["CONTROLLED_VOCABULARY"]) {
      let id = attr(cv.attributes, "CV_ID").unwrap()
      let vocabulary = index_vocabulary(cv)
      if i == 0 {
        guard !primary.contains(id) else {
          raise Invalid("ambiguous vocabulary \{id}")
        }
        primary[id] = vocabulary
      } else {
        match supplied.get(id) {
          Some(items) => items.push(vocabulary)
          None => supplied[id] = [vocabulary]
        }
      }
    }
  }
  { primary, supplied, languages, }
}

///|
fn external_vocabulary(
  index : VocabularyIndex,
  cv : String,
  label : String,
) -> FileVocabulary raise EafError {
  match index.supplied.get(cv) {
    None => raise Invalid("\{label}: missing external CV resource")
    Some([one]) if !one.external => one
    Some([_]) => raise Invalid("\{label}: unresolved external CV resource")
    Some(_) => raise Invalid("\{label}: ambiguous external vocabulary")
  }
}

///|
fn vocabulary_entry(
  index : VocabularyIndex,
  cv : String,
  entry : String,
  context : String,
) -> Element raise EafError {
  let label = "\{context} CV_ID=\{cv} CVE_REF=\{entry}"
  let declared = match index.primary.get(cv) {
    None => raise Invalid("\{label}: missing vocabulary")
    Some(v) => v
  }
  let source = if declared.external {
    external_vocabulary(index, cv, label)
  } else {
    declared
  }
  match source.entries.get(entry) {
    None => raise Invalid("\{label}: missing entry")
    Some(e) => e
  }
}

///|
fn entry_values(
  entry : Element,
  language : String?,
  label : String,
) -> Array[String] raise EafError {
  let seen : Map[String, Bool] = Map([])
  let values = []
  for value in entry.children {
    let lang = schema_token(attr(value.attributes, "LANG_REF").unwrap())
    if language == None || language == Some(lang) {
      guard !seen.contains(lang) else {
        raise Invalid("\{label}: ambiguous entry language \{lang}")
      }
      seen[lang] = true
      values.push(value.text)
    }
  }
  guard !values.is_empty() else {
    raise Invalid("\{label}: missing entry language " + language.unwrap_or(""))
  }
  values
}

///|
/// Resolve a caller-supplied ECV resource by CV_ID, entry ID and language.
/// No URL fetching; unresolved external content is an explicit error.
pub fn file_cv_value(
  file : EafFile,
  cv_id : String,
  entry_id : String,
  language : String,
  resource~ : EafFile? = None,
) -> String raise EafError {
  default_limits().file_cv_value(file, cv_id, entry_id, language, resource~)
}

///|
/// `file_cv_value` with explicit limits for this operation and all nested checks.
pub fn Limits::file_cv_value(
  limits : Limits,
  file : EafFile,
  cv_id : String,
  entry_id : String,
  language : String,
  resource~ : EafFile? = None,
) -> String raise EafError {
  let index = index_vocabularies(
    file,
    match resource {
      Some(r) => [r]
      None => []
    },
    limits,
  )
  let entry = vocabulary_entry(index, cv_id, entry_id, "lookup")
  entry_values(entry, Some(language), "CV_ID=\{cv_id} CVE_REF=\{entry_id}")[0]
}

///|
/// Set a bound CV value and its IDs atomically, checking the tier's actual type.
pub fn file_select_cv(
  file : EafFile,
  id : String,
  entry_id : String,
  language : String,
  resource~ : EafFile? = None,
) -> EafFile raise EafError {
  default_limits().file_select_cv(file, id, entry_id, language, resource~)
}

///|
/// `file_select_cv` with explicit limits for this operation and all nested checks.
pub fn Limits::file_select_cv(
  limits : Limits,
  file : EafFile,
  id : String,
  entry_id : String,
  language : String,
  resource~ : EafFile? = None,
) -> EafFile raise EafError {
  validate_file(file, limits~)
  let mut type_id : String? = None
  for tier in schema_select(file.root, ["TIER"]) {
    for wrapper in tier.children {
      for a in wrapper.children {
        if attr(a.attributes, "ANNOTATION_ID").map(schema_token) == Some(id) {
          type_id = attr(tier.attributes, "LINGUISTIC_TYPE_REF")
        }
      }
    }
  }
  let tid = match type_id {
    Some(t) => t
    None => raise Invalid("missing: " + "annotation " + id)
  }
  let mut cv_id : String? = None
  for t in schema_select(file.root, ["LINGUISTIC_TYPE"]) {
    if attr(t.attributes, "LINGUISTIC_TYPE_ID") == Some(tid) {
      cv_id = attr(t.attributes, "CONTROLLED_VOCABULARY_REF")
    }
  }
  let cv = match cv_id {
    Some(c) => c
    None => raise Invalid("tier has no CV binding")
  }
  let value = limits.file_cv_value(file, cv, entry_id, language, resource~)
  update_annotation_value(file, id, value, Some((entry_id, language)), limits)
}

///|
fn validate_binding(
  index : VocabularyIndex,
  owner : Element,
  node : Element,
  cv : String?,
) -> Unit raise EafError {
  let entry_id = match attr(node.attributes, "CVE_REF") {
    None => return
    Some(id) => id
  }
  let annotation = file_annotation(node)
  let key = if annotation { "ANNOTATION_ID" } else { "REF_LINK_ID" }
  let id = schema_token(attr(node.attributes, key).unwrap())
  let context = "\{key}=\{id}"
  let cv_id = match cv {
    Some(value) => value
    None => raise Invalid("\{context} CVE_REF=\{entry_id} without vocabulary")
  }
  let entry = vocabulary_entry(index, cv_id, entry_id, context)
  let label = "\{context} CV_ID=\{cv_id} CVE_REF=\{entry_id}"
  let language = match attr(node.attributes, "LANG_REF") {
    Some(value) => Some(schema_token(value))
    None => attr(owner.attributes, "LANG_REF").map(schema_token)
  }
  if language is Some(lang) {
    guard index.languages.contains(lang) else {
      raise Invalid("\{label}: undeclared language \{lang}")
    }
  }
  let values = entry_values(entry, language, label)
  // A link's text is an independent description, not an ANNOTATION_VALUE.
  if annotation && !values.contains(node.children[0].text) {
    raise Invalid("\{label}: text mismatch")
  }
}

///|
/// Validate annotation and reference-link CVE_REF bindings beyond the schema.
/// No resource is fetched implicitly. Internal entries take precedence.
pub fn file_validate_vocabularies(
  file : EafFile,
  resources~ : Array[EafFile] = [],
) -> Unit raise EafError {
  default_limits().file_validate_vocabularies(file, resources~)
}

///|
/// `file_validate_vocabularies` with explicit limits for this operation and all nested checks.
pub fn Limits::file_validate_vocabularies(
  limits : Limits,
  file : EafFile,
  resources~ : Array[EafFile] = [],
) -> Unit raise EafError {
  let index = index_vocabularies(file, resources, limits)
  let bindings : Map[String, String] = Map([])
  for t in schema_select(file.root, ["LINGUISTIC_TYPE"]) {
    if attr(t.attributes, "CONTROLLED_VOCABULARY_REF") is Some(cv) {
      bindings[attr(t.attributes, "LINGUISTIC_TYPE_ID").unwrap()] = cv
    }
  }
  for tier in schema_select(file.root, ["TIER"]) {
    let cv = bindings.get(attr(tier.attributes, "LINGUISTIC_TYPE_REF").unwrap())
    for wrapper in tier.children {
      validate_binding(index, tier, wrapper.children[0], cv)
    }
  }
  for group in schema_select(file.root, ["REF_LINK_SET"]) {
    let cv = attr(group.attributes, "CV_REF")
    for link in group.children {
      validate_binding(index, group, link, cv)
    }
    if cv is Some(name) {
      guard index.primary.contains(name) else {
        raise Invalid("unknown link set CV_REF=\{name}")
      }
    }
  }
  // Preserve detailed binding diagnostics above. Even when the last CVE_REF
  // was detached, a declared external vocabulary still needs a unique source.
  for cv, declared in index.primary {
    if declared.external {
      ignore(external_vocabulary(index, cv, "CV_ID=\{cv}"))
    }
  }
}
