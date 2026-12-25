///|
#derive(Debug, Eq)
pub(all) struct VocabularyChoice {
  entry_id : String
  language : String
  value : String
  description : String
}

///|
pub extend VocabularyChoice with @debug.Debug::{to_repr}

///|
pub extend VocabularyChoice with Eq::{equal, not_equal}

///|
/// A resource can supply entry values, not fix a declaration. Resolve IDs
/// in their own document; generic document URLs and ECV links may identify
/// a vocabulary, whereas references to an individual entry may not.
fn check_vocabulary_sources(elements : Array[Element]) -> Unit raise EafError {
  let sources : Map[String, Bool] = Map([])
  for e in elements {
    if e.name == "EXTERNAL_REF" {
      let id = schema_token(attr(e.attributes, "EXT_REF_ID").unwrap())
      let kind = attr(e.attributes, "TYPE").unwrap()
      sources[id] = kind == "ecv" || kind == "resource_url"
    }
  }
  for cv in elements {
    if cv.name != "CONTROLLED_VOCABULARY" {
      continue
    }
    let id = attr(cv.attributes, "CV_ID").unwrap()
    let ext = attr(cv.attributes, "EXT_REF")
    if ext is Some(ref_id) {
      guard sources.get(schema_token(ref_id)) == Some(true) else {
        raise Invalid("CV_ID=\{id}: EXT_REF is not a vocabulary document")
      }
    }
    for entry in cv.children {
      if entry.name != "CV_ENTRY_ML" {
        continue
      }
      guard ext == None else {
        raise Invalid(
          "CV_ID=\{id}: external vocabulary also has internal entries",
        )
      }
      if attr(entry.attributes, "EXT_REF") is Some(ref_id) {
        guard sources.contains(schema_token(ref_id)) else {
          raise Invalid("CV_ID=\{id}: entry EXT_REF is not an EXTERNAL_REF")
        }
      }
    }
  }
}

///|
fn tier_vocabulary(d : Document, tier : Tier) -> Element? {
  let attrs = object_attrs(d.extensions.type_attributes, tier.linguistic_type)
  let id = attr(attrs, "CONTROLLED_VOCABULARY_REF")
  for e in d.extensions.elements {
    if e.name == "CONTROLLED_VOCABULARY" && attr(e.attributes, "CV_ID") == id {
      return Some(e)
    }
  }
  None
}

///|
fn choices(cv : Element) -> Array[VocabularyChoice] {
  let result : Array[VocabularyChoice] = []
  for entry in cv.children {
    if entry.name != "CV_ENTRY_ML" {
      continue
    }
    for value in entry.children {
      result.push({
        entry_id: attr(entry.attributes, "CVE_ID").unwrap(),
        language: attr(value.attributes, "LANG_REF").unwrap(),
        value: value.text,
        description: attr(value.attributes, "DESCRIPTION").unwrap_or(""),
      })
    }
  }
  result
}

///|
/// A graph has no loaded external resource. Keep bindings on unchanged text,
/// but never attest a new free-text value against an unavailable entry.
/// Internal vocabularies remain subject to strict validation instead.
fn detach_changed_external_values(
  before : Document,
  after : Document,
  ix : GraphIndex,
  ti : Int32,
) -> Document {
  let tier = before.tiers[ti]
  guard tier_vocabulary(before, tier) is Some(cv) &&
    attr(cv.attributes, "EXT_REF") != None else {
    return after
  }
  let changed : Map[String, Bool] = Map([])
  for a in after.tiers[ti].annotations {
    let id = annotation_id(a)
    if ix.annotations.get(id) is Some((owner, ai)) &&
      owner == ti &&
      annotation_value(tier.annotations[ai]) != annotation_value(a) {
      changed[id] = true
    }
  }
  if changed.is_empty() {
    return after
  }
  let metadata = []
  for record in after.extensions.annotation_attributes {
    if changed.contains(record.id) && attr(record.values, "CVE_REF") != None {
      let values = record.values.filter(fn(p) { p.0 != "CVE_REF" })
      if !values.is_empty() {
        metadata.push({ ..record, values, })
      }
    } else {
      metadata.push(record)
    }
  }
  {
    ..after,
    extensions: { ..after.extensions, annotation_attributes: metadata, },
  }
}

///|
fn index_vocabulary(cv : Element) -> FileVocabulary {
  let entries : Map[String, Element] = Map([])
  for e in cv.children {
    if e.name == "CV_ENTRY_ML" {
      entries[attr(e.attributes, "CVE_ID").unwrap()] = e
    }
  }
  {
    entries,
    external: entries.is_empty() && attr(cv.attributes, "EXT_REF") != None,
  }
}

///|
/// Reference links inherit their set's language, but their description is
/// independent of the term. Annotations must also match the selected value.
fn validate_cv_binding(
  vocabularies : Map[String, FileVocabulary],
  cv_id : String?,
  owner : Array[(String, String)],
  attrs : Array[(String, String)],
  entry : String,
  text : String?,
) -> Unit raise EafError {
  guard cv_id is Some(id) && vocabularies.get(id) is Some(cv) else {
    raise Invalid("CVE_REF without vocabulary")
  }
  // External resources are retained; their contents cannot be verified offline.
  if cv.external {
    return
  }
  guard cv.entries.get(entry) is Some(item) else {
    raise Invalid("unknown vocabulary entry")
  }
  let language = match attr(attrs, "LANG_REF") {
    Some(lang) => Some(lang)
    None => attr(owner, "LANG_REF")
  }
  let values = entry_values(item, language, "CV_ID=\{id} CVE_REF=\{entry}")
  if text is Some(value) && !values.contains(value) {
    raise Invalid("vocabulary binding/value/language mismatch")
  }
}

///|
/// List actual internal entry values for a tier and language.
/// External vocabularies require the caller to load a trusted local resource first.
pub fn vocabulary_choices(
  d : Document,
  tier : String,
  language : String,
) -> Array[VocabularyChoice] raise EafError {
  validate(d)
  let ix = graph_index(d, default_limits())
  let ti = match ix.tiers.get(tier) {
    Some(i) => i
    None => raise Invalid("unknown tier")
  }
  let cv = match tier_vocabulary(d, d.tiers[ti]) {
    Some(cv) => cv
    None => raise Invalid("tier has no vocabulary")
  }
  guard attr(cv.attributes, "EXT_REF") == None else {
    raise Unsupported("external vocabulary contents not loaded")
  }
  choices(cv).filter(fn(c) { c.language == language })
}

///|
/// Select a vocabulary entry atomically, updating text, CVE_REF and LANG_REF.
pub fn set_controlled_value(
  d : Document,
  id : String,
  entry : String,
  language : String,
) -> Document raise EafError {
  validate(d)
  let ix = graph_index(d, default_limits())
  let (ti, ai) = match ix.annotations.get(id) {
    Some(pair) => pair
    None => raise Invalid("unknown annotation")
  }
  let selected = vocabulary_choices(d, d.tiers[ti].id, language).filter(fn(c) {
    c.entry_id == entry
  })
  guard selected.length() == 1 else {
    raise Invalid("unknown vocabulary entry/language")
  }
  let result = snapshot(d)
  let value = selected[0].value
  result.tiers[ti].annotations[ai] = match result.tiers[ti].annotations[ai] {
    Aligned(aid, lo, hi, _) => Aligned(aid, lo, hi, value)
    Reference(aid, target, previous, _) =>
      Reference(aid, target, previous, value)
  }
  let attrs = object_attrs(result.extensions.annotation_attributes, id).filter(fn(
    a,
  ) {
    a.0 != "CVE_REF" && a.0 != "LANG_REF"
  })
  attrs.push(("CVE_REF", entry))
  attrs.push(("LANG_REF", language))
  let metadata = result.extensions.annotation_attributes.filter(fn(x) {
    x.id != id
  })
  metadata.push({ id, values: attrs, })
  let result = {
    ..result,
    extensions: { ..result.extensions, annotation_attributes: metadata, },
  }
  validate(result)
  result
}
