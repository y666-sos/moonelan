///|
/// Serialize the validated EAF subset without expanding ordinary XML literals.
/// Tier storage order and annotation values are preserved exactly.
pub fn write(d : Document) -> String raise EafError {
  default_limits().write(d)
}

///|
/// `write` with explicit limits for this operation and all nested checks.
pub fn Limits::write(limits : Limits, d : Document) -> String raise EafError {
  ignore(validated_graph(d, limits))
  encode_root(document_root(d), limits, graph=true)
}

///|
fn element(
  name : String,
  attributes : Array[(String, String)],
  children~ : Array[Element] = [],
  text~ : String = "",
) -> Element {
  { name, attributes, children, text, }
}

///|
/// Use the same independent tree for graph-to-file projection and XML
/// serialization. No intermediate XML or additional reader budgets.
fn document_root(d : Document) -> Element {
  let root = element("ANNOTATION_DOCUMENT", [
    ("AUTHOR", d.author),
    ("DATE", d.date),
    ("FORMAT", d.version),
    ("VERSION", d.version),
    ("xmlns:xsi", "http://www.w3.org/2001/XMLSchema-instance"),
    (
      "xsi:noNamespaceSchemaLocation",
      "http://www.mpi.nl/tools/elan/EAFv" + d.version + ".xsd",
    ),
  ])
  for e in d.extensions.elements {
    if e.name == "LICENSE" {
      root.children.push(element_copy(e))
    }
  }
  let header = element(
    "HEADER",
    [("TIME_UNITS", "milliseconds")] + d.extensions.header_attributes,
  )
  let groups = media_groups(d.extensions)
  let positions : Map[String, Int32] = Map([])
  for m in d.media {
    let extra = match groups.get(m.url) {
      None => []
      Some(group) => {
        let index = positions.get(m.url).unwrap_or(0)
        positions[m.url] = index + 1
        group[index].values
      }
    }
    header.children.push(
      element(
        "MEDIA_DESCRIPTOR",
        [
          ("MEDIA_URL", m.url),
          ("RELATIVE_MEDIA_URL", m.relative_url),
          ("MIME_TYPE", m.mime_type),
          ("TIME_ORIGIN", m.time_origin.to_string()),
        ] +
        extra,
      ),
    )
  }
  for e in d.extensions.header_elements {
    header.children.push(element_copy(e))
  }
  for (name, value) in d.properties {
    header.children.push(
      element(
        "PROPERTY",
        if name.is_empty() {
          []
        } else {
          [("NAME", name)]
        },
        text=value,
      ),
    )
  }
  root.children.push(header)
  let times = element("TIME_ORDER", [])
  for s in d.times {
    let attrs = [("TIME_SLOT_ID", s.id)]
    if s.milliseconds is Some(ms) {
      attrs.push(("TIME_VALUE", ms.to_string()))
    }
    times.children.push(element("TIME_SLOT", attrs))
  }
  root.children.push(times)
  for t in d.tiers {
    let attrs = [
      ("TIER_ID", t.id),
      ("LINGUISTIC_TYPE_REF", t.linguistic_type),
      ("PARTICIPANT", t.participant),
      ("ANNOTATOR", t.annotator),
    ]
    if t.parent is Some(p) {
      attrs.push(("PARENT_REF", p))
    }
    let tier = element(
      "TIER",
      attrs + object_attrs(d.extensions.tier_attributes, t.id),
    )
    for a in t.annotations {
      let (tag, aa) = match a {
        Aligned(id, lo, hi, _) =>
          (
            "ALIGNABLE_ANNOTATION",
            [
              ("ANNOTATION_ID", id),
              ("TIME_SLOT_REF1", lo),
              ("TIME_SLOT_REF2", hi),
            ],
          )
        Reference(id, target, previous, _) => {
          let aa = [("ANNOTATION_ID", id), ("ANNOTATION_REF", target)]
          if previous is Some(p) {
            aa.push(("PREVIOUS_ANNOTATION", p))
          }
          ("REF_ANNOTATION", aa)
        }
      }
      let annotation = element(
        tag,
        aa + object_attrs(d.extensions.annotation_attributes, annotation_id(a)),
        children=[element("ANNOTATION_VALUE", [], text=annotation_value(a))],
      )
      tier.children.push(element("ANNOTATION", [], children=[annotation]))
    }
    root.children.push(tier)
  }
  for t in d.types {
    let attrs = [
      ("LINGUISTIC_TYPE_ID", t.id),
      (
        "TIME_ALIGNABLE",
        if is_time_alignable(t.constraint) {
          "true"
        } else {
          "false"
        },
      ),
    ]
    if t.constraint != Independent {
      attrs.push(("CONSTRAINTS", constraint_name(t.constraint)))
    }
    root.children.push(
      element(
        "LINGUISTIC_TYPE",
        attrs + object_attrs(d.extensions.type_attributes, t.id),
      ),
    )
  }
  for name in ["LOCALE", "LANGUAGE"] {
    for e in d.extensions.elements {
      if e.name == name {
        root.children.push(element_copy(e))
      }
    }
  }
  let declared = d.extensions.elements.filter(fn(e) { e.name == "CONSTRAINT" })
  for e in declared {
    root.children.push(element_copy(e))
  }
  for
    c in [TimeSubdivision, IncludedIn, SymbolicAssociation, SymbolicSubdivision] {
    let name = constraint_name(c)
    // Unused declarations would reserve XML IDs after a save or projection.
    if d.types.any(fn(t) { t.constraint == c }) &&
      !declared.any(fn(e) { attr(e.attributes, "STEREOTYPE") == Some(name) }) {
      root.children.push(
        element("CONSTRAINT", [("STEREOTYPE", name), ("DESCRIPTION", name)]),
      )
    }
  }
  for
    name in [
      "CONTROLLED_VOCABULARY", "LEXICON_REF", "REF_LINK_SET", "EXTERNAL_REF",
    ] {
    for e in d.extensions.elements {
      if e.name == name {
        root.children.push(element_copy(e))
      }
    }
  }
  root
}
