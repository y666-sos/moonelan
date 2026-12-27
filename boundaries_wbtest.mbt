///|
test "parent position cannot reorder peer tiers or their exported rows" {
  let d = sample_document()
  let parent = d.tiers[0]
  let labels = ["L", "Q", "R"]
  let siblings = labels.map(id => {
    ..d.tiers[1],
    id,
    annotations: [Reference("a" + id, "a1", None, id)],
  })
  let expected = ["speech", "L", "Q", "R"]
  for pos in 0..<4 {
    let tiers = siblings.copy()
    tiers.insert(pos, parent)
    let doc = { ..d, tiers, }
    assert_eq(tier_order(doc), expected)
    assert_eq(corpus_records(doc).map(r => r.tier), expected)
    let csv = to_csv(doc).split("\r\n").collect()
    guard @json.parse(to_json(doc)) is Object(obj) else { fail("object") }
    guard obj.get("rows") is Some(Array(rows)) else { fail("rows") }
    for i, name in expected {
      assert_true(csv[i + 1].has_prefix("\"" + name + "\","))
      guard rows[i] is Object(row) else { fail("row") }
      assert_eq(row.get("tier"), Some(@json.to_json(name)))
    }
    assert_eq(doc.tiers[pos].id, "speech")
  }
}

///|
test "model projections never reparse XML or share mutable metadata" {
  let text = String::make(262145, '&')
  let xml = edit_sample().replace(
    old=">noun<",
    new="><![CDATA[" + text + "]]><",
  )
  let limits = { ..default_limits(), input_units: xml.length(), }
  let file = parse_file(xml, limits~)
  let d = file_document(file, limits~)
  assert_eq(d, parse(xml, limits~))
  assert_eq(annotation_value(d.tiers[0].annotations[0]), text)
  let back = document_file(d)
  assert_eq(file_document(back), d)
  d.extensions.elements[0].attributes.clear()
  d.extensions.elements[2].children.clear()
  assert_eq(file_document(back), parse(xml))
  assert_eq(file, parse_file(xml))
  try
    parse_file(xml, limits={ ..limits, input_units: xml.length() - 1, })
  catch {
    Budget(_) => ()
    other => raise other
  } noraise {
    _ => fail("input budget not enforced")
  }
}

///|
test "entity expansion ceilings are budget errors, not malformed documents" {
  let escaped = String::make(262145, '&').replace_all(old="&", new="&amp;")
  let xml = edit_sample().replace(old=">noun<", new=">" + escaped + "<")
  try parse_file(xml, limits={ ..default_limits(), nodes: 500000, }) catch {
    Budget(_) => ()
    other => raise other
  } noraise {
    _ => fail("reader's entity limit was bypassed")
  }
}

///|
test "colon is invalid only in the processing instruction target" {
  let xml = edit_sample()
  for pi in ["<?:?>", "<?a:b x?>", "<?:a?>", "<?a:?>"] {
    for
      bad in [
        pi + xml,
        xml.replace(old=">noun<", new=">no" + pi + "un<"),
        xml + pi,
      ] {
      assert_true(!is_eaf_xml(bad))
      try parse_file(bad) catch {
        Xml(_) => ()
        other => raise other
      } noraise {
        _ => fail("file accepted PI")
      }
      try parse(bad) catch {
        Xml(_) => ()
        other => raise other
      } noraise {
        _ => fail("graph accepted PI")
      }
    }
  }
  let ok = "<?note urn:a:b?>" +
    xml.replace(old=">noun<", new=">no<!--<?a:b?>--><?note a:b?>un<")
  assert_eq(parse(ok), parse(xml))
  let literal = xml.replace(old=">noun<", new="><![CDATA[<?a:b?>]]><")
  assert_eq(annotation_value(parse(literal).tiers[0].annotations[0]), "<?a:b?>")
}

///|
test "explicit limits follow deep graphs through nested edits queries and exports" {
  let limits = { ..default_limits(), depth: 33, }
  let base = parse(
    edit_sample().replace(old="REF=\"base\"", new="REF=\"spare\""),
  )
  let root = base.tiers[0]
  let d = {
    ..base,
    types: base.types +
    [{ id: "translation", constraint: SymbolicAssociation, }],
    tiers: [],
  }
  for i = 32; i > 0; i = i - 1 {
    let parent = if i == 1 { "speech" } else { "t" + (i - 1).to_string() }
    let target = if i == 1 { "a" } else { "a" + (i - 1).to_string() }
    d.tiers.push({
      ..root,
      id: "t" + i.to_string(),
      linguistic_type: "translation",
      parent: Some(parent),
      annotations: [Reference("a" + i.to_string(), target, None, "x")],
    })
  }
  d.tiers.push(root)
  let xml = limits.write(d)
  let f = parse_file(xml)
  let before = parse(xml, limits~)
  assert_eq(file_document(f, limits~), before)
  assert_eq(limits.document_file(before), f)
  try tier_order(before) catch {
    Budget(_) => ()
    other => raise other
  } noraise {
    _ => fail("implicit limit lost")
  }
  assert_eq(limits.tier_order(before)[32], "t32")
  assert_eq(limits.tier_ancestors(before, "t32").length(), 32)
  assert_eq(limits.annotation_timing(before, "a32").end_ms, Some(100L))
  assert_eq(limits.reference_path(before, "a32")[32], "a")
  assert_eq(limits.parent_annotation(before, "a32"), Some("a31"))
  assert_eq(limits.rows_between(before, 99, 101).length(), 33)
  assert_eq(limits.annotations_between(before, "t32", 99, 100).length(), 1)
  let bound = limits.set_controlled_value(before, "a", "n", "en")
  let selection = limits.select_tiers(bound, ["t32"])
  let sample = limits.extract_roots(selection, ["a"])
  let edit = limits.set_value(sample, "a32", "changed")
  assert_true(limits.to_json(edit).contains("changed"))
  assert_true(limits.to_csv(edit).contains("changed"))
  let shorter = limits.remove_annotation(edit, "a32")
  let restored = limits.insert_reference(
    shorter, "t32", "a32", "a31", "changed",
  )
  assert_eq(restored, edit)
  let trimmed = limits.remove_tier(restored, "t32")
  assert_eq(tier_order(trimmed).length(), 32)
  assert_eq(annotation_value(before.tiers[0].annotations[0]), "x")
  try
    limits.add_tier(
      before,
      { ..before.tiers[0], id: "extra", parent: Some("t32"), annotations: [], },
      SymbolicAssociation,
    )
  catch {
    Budget(_) => ()
    other => raise other
  } noraise {
    _ => fail("edit result exceeded depth")
  }
  assert_eq(before, parse(xml, limits~))
}

///|
test "file edits and vocabulary checks honor caller limits" {
  let file = parse_file(edit_sample())
  let limits = { ..default_limits(), nodes: 2, }
  try limits.file_set_time(file, "s1", Some(200)) catch {
    Budget(_) => ()
    other => raise other
  } noraise {
    _ => fail("too many nodes on time edit")
  }
  try limits.file_cv_value(file, "lex", "n", "en") catch {
    Budget(_) => ()
    other => raise other
  } noraise {
    _ => fail("too many nodes on vocabulary lookup")
  }
  try limits.file_validate_vocabularies(file) catch {
    Budget(_) => ()
    other => raise other
  } noraise {
    _ => fail("too many nodes on vocabulary validation")
  }
  assert_eq(file, parse_file(edit_sample()))
}

///|
test "dense XML literals survive file and graph writes without entity inflation" {
  let block = String::make(51000, '&').replace_all(old="&", new="a&")
  let text = block + "\r\n]]>\u{10000}]]>" + block
  let file = file_set_value(parse_file(edit_sample()), "a", text)
  assert_eq(parse_file(write_file(file)), file)
  let doc = file_document(file)
  assert_eq(parse(write(doc)), doc)
  assert_eq(annotation_value(doc.tiers[0].annotations[0]), text)
}

///|
test "default public operations remain usable as callbacks" {
  let encode : (Document) -> String raise EafError = write
  let lookup : (Document, String) -> Span raise EafError = resolve
  let doc = sample_document()
  assert_eq(lookup(parse(encode(doc)), "a2"), { start: 0L, end: 1000L, })
  assert_eq(encode(doc), default_limits().write(doc))
}

///|
test "nested symbolic groups inherit parent chain order even after renaming" {
  let d = sample_document()
  d.types.push({ id: "split", constraint: SymbolicSubdivision, })
  let words = {
    ..d.tiers[1],
    id: "words",
    linguistic_type: "split",
    annotations: [
      Reference("w2", "a1", Some("w1"), "second"),
      Reference("w1", "a1", None, "first"),
    ],
  }
  let gloss = {
    ..d.tiers[1],
    parent: Some("words"),
    annotations: [
      Reference("g2", "w2", None, "g2"),
      Reference("g1", "w1", None, "g1"),
    ],
  }
  let morph = {
    ..words,
    id: "morph",
    parent: Some("words"),
    annotations: [
      Reference("m4", "w2", Some("m3"), "m4"),
      Reference("m2", "w1", Some("m1"), "m2"),
      Reference("m3", "w2", None, "m3"),
      Reference("m1", "w1", None, "m1"),
    ],
  }
  let doc = { ..d, tiers: [gloss, words, morph, d.tiers[0]], }
  let changed = rename_annotation(
    rename_annotation(rename_annotation(doc, "g1", "z1"), "m4", "b4"),
    "w1",
    "z9",
  )
  let expected = [
    "你好", "first", "second", "g1", "g2", "m1", "m2", "m3", "m4",
  ]
  for input in [doc, changed, parse(write(changed))] {
    assert_eq(corpus_rows(input).map(r => r.value), expected)
    assert_eq(corpus_records(input).map(r => r.value), expected)
    assert_eq(rows_between(input, 0L, 1000L).map(r => r.value), expected)
    let csv = to_csv(input).split("\r\n").collect()
    guard @json.parse(to_json(input)) is Object(obj) else { fail("json") }
    guard obj.get("rows") is Some(Array(rows)) else { fail("rows") }
    for i, v in expected {
      assert_true(csv[i + 1].has_suffix(",\"" + v + "\""))
      guard rows[i] is Object(row) else { fail("row") }
      assert_eq(row.get("value"), Some(@json.to_json(v)))
    }
  }
  let added = insert_reference(changed, "words", "w0", "a1", "head")
  let linked = insert_reference(added, "gloss", "zz", "w0", "g0")
  assert_eq(
    annotations_between(linked, "words", 0, 1000).map(annotation_value),
    ["head", "first", "second"],
  )
  assert_eq(
    annotations_between(linked, "gloss", 999, 1000).map(annotation_value),
    ["g0", "g1", "g2"],
  )
  assert_eq(annotations_between(linked, "morph", 0, 1).map(annotation_value), [
    "m1", "m2", "m3", "m4",
  ])
  assert_eq(annotations_between(linked, "words", 1000, 1001).length(), 0)
  assert_eq(corpus_records(linked).map(r => r.value), [
    "你好", "head", "first", "second", "g0", "g1", "g2", "m1", "m2", "m3", "m4",
  ])
}

///|
test "dense values split over many CDATA terminators stay readable under default budgets" {
  let pieces = String::make(45000, 'x')
  let text = pieces.replace_all(old="x", new="&&&&&&]]>")
  let source = edit_sample().replace(
    old=">noun<",
    new="><![CDATA[" +
      pieces.replace_all(old="x", new="&&&&&&]]]]><![CDATA[>") +
      "]]><",
  )
  let file = parse_file(source)
  let doc = file_document(file)
  assert_eq(annotation_value(doc.tiers[0].annotations[0]), text)
  assert_eq(parse_file(write_file(file)), file)
  assert_eq(parse(write(doc)), doc)
  for v in ["\r&\r", "\r\r'\"\r", "𐀀]]>\r\r]]>𐀀\r", "]]>", "a&b", "a&&b"] {
    let edited = set_value(sample_document(), "a1", v)
    assert_eq(annotation_value(parse(write(edited)).tiers[0].annotations[0]), v)
  }
}

///|
test "legacy schema hints require a valid namespace binding, independent of prefix" {
  let ns = "http://www.w3.org/2001/XMLSchema-instance"
  for version in ["2.8", "3.0"] {
    let root = "<ANNOTATION_DOCUMENT AUTHOR=\"a\" DATE=\"2026-01-01T00:00:00Z\" VERSION=\"" +
      version +
      "\" "
    let tail = "><HEADER/><TIME_ORDER/></ANNOTATION_DOCUMENT>"
    let hint = ":noNamespaceSchemaLocation=\"local.xsd\""
    for prefix in ["xsi", "alt", "前缀"] {
      let xml = root +
        prefix +
        hint +
        " xmlns:" +
        prefix +
        "=\"" +
        ns +
        "\"" +
        tail
      assert_true(is_eaf_xml(xml))
      assert_eq(parse(xml).version, version)
    }
    for
      binding in [
        "xsi" + hint,
        "xmlns:xsi=\"urn:vendor\" xsi" + hint,
        "xmlns:xsi=\"\"",
        "xmlns:xsi=\"http://www.w3.org/2000/xmlns/\"",
        "xmlns:i=\"" + ns + "\" xmlns:j=\"" + ns + "\" i" + hint + " j" + hint,
      ] {
      let bad = root + binding + tail
      assert_false(is_eaf_xml(bad))
      try parse(bad) catch {
        _ => ()
      } noraise {
        _ => fail("invalid schema hint accepted")
      }
    }
  }
}

///|
test "typed IDs use the XSD interchange profile, not arbitrary XML names or text" {
  let doc = sample_document()
  let file = document_file(doc)
  for
    id in ["中文1", "école", "a\u{0301}", "_a-1.2", "\u{9fa5}", "a\u{00B7}b"] {
    let new_doc = rename_annotation(doc, "a1", id)
    assert_eq(resolve(parse(write(new_doc)), id), { start: 0L, end: 1000L, })
    assert_eq(
      file_document(file_rename_annotation(file, "a1", id)),
      file_document(document_file(new_doc)),
    )
  }
  for
    id in [
      "a😀", "𐀀", "Ⅲ", "a\u{203F}", "a\u{200C}", "\u{9fa6}", "\u{0301}a",
    ] {
    try rename_annotation(doc, "a1", id) catch {
      Invalid(_) => ()
      other => raise other
    } noraise {
      _ => fail("graph accepted nonportable ID")
    }
    try file_rename_annotation(file, "a1", id) catch {
      Invalid(_) => ()
      other => raise other
    } noraise {
      _ => fail("file accepted nonportable ID")
    }
    let malformed = write_file(file).replace_all(
      old="\"a1\"",
      new="\"" + id + "\"",
    )
    try parse_file(malformed) catch {
      Invalid(_) => ()
      other => raise other
    } noraise {
      _ => fail("nonportable ID read")
    }
  }
  let text = set_value(
    rename_tier(doc, "speech", "发言😀"),
    "a1",
    "Ⅲ😀",
  )
  assert_eq(parse(write(text)).tiers[0], text.tiers[0])
  assert_eq(file, document_file(sample_document()))
}

///|
test "attribute delimiters and literal punctuation do not become unbounded entity expansions" {
  let doc = sample_document()
  for quote in ['\'', '"', '>'] {
    let author = String::make(262145, quote) + "\t\n\r\"'<>&𐀀"
    let edited = { ..doc, author, }
    let xml = write(edited)
    assert_true(xml.length() < 270000)
    assert_eq(parse(xml).author, author)
    let file = parse_file(xml)
    assert_eq(parse_file(write_file(file)), file)
  }
}

///|
test "short mixed values stay one event and carriage returns do not inflate plain runs" {
  let short = String::make(128, 'x').replace_all(
    old="x",
    new="<PROPERTY NAME=\"p\"><![CDATA[a&b]]></PROPERTY>",
  )
  let base = "<ANNOTATION_DOCUMENT VERSION=\"3.0\" DATE=\"2026-01-01T00:00:00Z\" AUTHOR=\"\"><HEADER>" +
    short +
    "</HEADER><TIME_ORDER/></ANNOTATION_DOCUMENT>"
  let limits = { ..default_limits(), nodes: 400, }
  let file = parse_file(base, limits~)
  assert_eq(parse_file(write_file(file), limits~), file)
  for literal in ["a&b", "<!DOCTYPE is only text", "<!DOCTYPE"] {
    let xml = base.replace_all(old="a&b", new=literal)
    let current = parse_file(xml, limits~)
    assert_eq(parse_file(write_file(current, limits~), limits~), current)
  }
  let v = "&&" +
    String::make(4096, 'x').replace_all(old="x", new="x\r") +
    "\r𐀀]]>"
  let doc = set_value(sample_document(), "a1", v)
  let out = write(doc)
  assert_true(out.length() < 28000)
  assert_eq(annotation_value(parse(out).tiers[0].annotations[0]), v)
}

///|
test "external resource checks survive removal of the last entry binding" {
  let before = parse_file(external_terms())
  let free = file_set_value(before, "item", "new")
  let resource = parse_file(terms_resource())
  let xml = write_file(free)
  assert_false(xml.contains("CVE_REF="))
  expect_binding_error(xml, [], ["terms", "missing external"])
  expect_binding_error(xml, [resource, resource], [
    "terms", "ambiguous external",
  ])
  let wrong = parse_file(
    terms_resource().replace(old="CV_ID=\"terms\"", new="CV_ID=\"other\""),
  )
  expect_binding_error(xml, [wrong], ["terms", "missing external"])
  file_validate_vocabularies(free, resources=[wrong, resource])
  file_validate_vocabularies(before, resources=[resource])
  assert_eq(before, parse_file(external_terms()))
}

///|
test "compact output fits sparse references and terminators without overspending events" {
  let prop = "<PROPERTY NAME=\"n\">a&amp;b</PROPERTY>"
  let head = "<ANNOTATION_DOCUMENT VERSION=\"3.0\" DATE=\"2026-01-01T00:00:00Z\" AUTHOR=\"\"><HEADER>"
  let tail = "</HEADER><TIME_ORDER/></ANNOTATION_DOCUMENT>"
  let mixed = "<PROPERTY NAME=\"n\">" +
    String::make(128, 'x').replace_all(old="x", new="]]&gt;") +
    "</PROPERTY>"
  let xml = head +
    String::make(128, 'x').replace_all(old="x", new=prop) +
    mixed +
    tail
  let limits = { ..default_limits(), input_units: xml.length(), nodes: 920, }
  let file = parse_file(xml, limits~)
  let saved = write_file(file, limits~)
  assert_true(saved.length() <= xml.length())
  assert_eq(parse_file(saved, limits~), file)
  let tight = { ..limits, input_units: 80, nodes: 525, }
  let compact = write_file(file, limits=tight)
  assert_eq(
    parse_file(compact, limits={ ..tight, input_units: compact.length(), }),
    file,
  )
  // Start with explicit constraint declarations so the complete graph is comparable.
  let declared = parse(write(sample_document()))
  let doc = set_value(declared, "a1", "a&b]]>😀<x]]>\r\n")
  assert_eq(parse(tight.write(doc)), doc)
}

///|
test "roundtrip: unused constraint names stay available to later edits" {
  let d = parse(external_terms())
  for saved in [parse(write(d)), file_document(document_file(d))] {
    assert_eq(
      saved.extensions.elements.length(),
      d.extensions.elements.length(),
    )
    for
      id in [
        "Time_Subdivision", "Included_In", "Symbolic_Association", "Symbolic_Subdivision",
      ] {
      let changed = rename_annotation(saved, "item", id)
      assert_eq(changed, rename_annotation(d, "item", id))
      assert_eq(parse(write(changed)), changed)
    }
  }
  let with_decl = parse(write(parse(edit_sample())))
  try rename_annotation(with_decl, "a", "Included_In") catch {
    Invalid(_) => ()
    other => raise other
  } noraise {
    _ => fail("explicit constraint ID was freed")
  }
}

///|
test "roundtrip: an attribute can use short references without consuming the next value's budget" {
  let less = String::make(262144, 'x').replace_all(old="x", new="&lt;")
  let xml = external_terms()
    .replace(old="demo", new=less + "&#60;")
    .replace(
      old="<HEADER/>",
      new="<HEADER><PROPERTY NAME=\"&#60;\">&#60;</PROPERTY><PROPERTY>&#38;</PROPERTY></HEADER>",
    )
  let limits = { ..default_limits(), input_units: xml.length() + 512, }
  let file = parse_file(xml, limits~)
  let doc = parse(xml, limits~)
  assert_eq(doc.author, String::make(262145, '<'))
  assert_eq(doc.properties, [("<", "<"), ("", "&")])
  assert_eq(parse_file(write_file(file, limits~), limits~), file)
  assert_eq(parse(limits.write(doc), limits~), doc)
}

///|
test "roundtrip: self-closing empty graph elements fit the original event budget" {
  let props = String::make(512, 'x').replace_all(old="x", new="<PROPERTY/>")
  let xml = external_terms().replace(
    old="<HEADER/>",
    new="<HEADER>" + props + "</HEADER>",
  )
  let limits = { ..default_limits(), nodes: 560, }
  let doc = parse(xml, limits~)
  assert_eq(doc.properties.length(), 512)
  assert_eq(parse(limits.write(doc), limits~), doc)
}

///|
test "roundtrip: graph defaults and text encoding share the size and event budgets" {
  let props = String::make(32, 'x').replace_all(
    old="x",
    new="<PROPERTY/>" + "<PROPERTY>a&amp;b</PROPERTY>",
  )
  let xml = external_terms().replace(
    old="<HEADER/>",
    new="<HEADER>" + props + "</HEADER>",
  )
  let limits = { ..default_limits(), nodes: 224, input_units: xml.length(), }
  let d = parse(xml, limits~)
  let output = limits.write(d)
  assert_true(output.length() <= xml.length())
  assert_eq(parse(output, limits~), d)
}

///|
test "roundtrip: competing XML encodings cannot starve later properties" {
  let dense = "<PROPERTY><![CDATA[a&&b]]></PROPERTY>"
  let head = "<ANNOTATION_DOCUMENT AUTHOR=\"\" DATE=\"2026-01-01T00:00:00Z\" VERSION=\"3.0\"><HEADER>"
  let tail = "</HEADER><TIME_ORDER/></ANNOTATION_DOCUMENT>"
  for value in ["&lt;x", "a&amp;b", "]]&gt;", "]]&gt;&#13;", "&lt;!DOCTYPE"] {
    let cheap = "<PROPERTY>" + value + "</PROPERTY>"
    let cost = if value == "a&amp;b" || value == "]]&gt;&#13;" { 5 } else { 4 }
    for pair in [dense + cheap, cheap + dense] {
      let xml = head +
        String::make(48, 'x').replace_all(old="x", new=pair) +
        tail
      let lim = {
        ..default_limits(),
        input_units: xml.length(),
        nodes: (3 + cost) * 48 + 6,
      }
      let f = parse_file(xml, limits=lim)
      let d = parse(xml, limits=lim)
      assert_eq(parse_file(write_file(f, limits=lim), limits=lim), f)
      assert_eq(parse(lim.write(d), limits=lim), d)
    }
  }
}

///|
test "roundtrip: allocate whole events, including adjacent CDATA boundaries" {
  let head = "<ANNOTATION_DOCUMENT AUTHOR=\"\" DATE=\"2026-01-01T00:00:00Z\" VERSION=\"3.0\"><HEADER>"
  let tail = "</HEADER><TIME_ORDER/></ANNOTATION_DOCUMENT>"
  let one = "<PROPERTY><![CDATA[&a]]></PROPERTY>"
  let two = "<PROPERTY>a&lt;b</PROPERTY>"
  for
    (props, events) in [
      (one + two, 14),
      (two + one, 14),
      ("<PROPERTY>&#93;]>x</PROPERTY>", 10),
      ("<PROPERTY>&lt;&#93;]>x</PROPERTY>", 11),
      ("<PROPERTY>]]&gt;&#93;]>x</PROPERTY>", 12),
      ("<PROPERTY>]]<![CDATA[>a&]]></PROPERTY>", 10),
      ("<PROPERTY>]]&gt;&amp;x</PROPERTY>", 12),
      ("<PROPERTY>]]<![CDATA[>]]]]>></PROPERTY>", 11),
    ] {
    let xml = head + props + tail
    let lim = { ..default_limits(), input_units: xml.length(), nodes: events, }
    let f = parse_file(xml, limits=lim)
    let d = parse(xml, limits=lim)
    let saved = write_file(f, limits=lim)
    assert_true(saved.length() <= lim.input_units, msg=props + " => " + saved)
    assert_eq(parse_file(saved, limits=lim), f)
    assert_eq(parse(lim.write(d), limits=lim), d)
  }
}

///|
test "roundtrip: short names and events are both shared across text runs" {
  let names = String::make(262138, 'x').replace_all(old="x", new="&lt;")
  let head = "<ANNOTATION_DOCUMENT AUTHOR=\"" +
    names +
    "\" DATE=\"2026-01-01T00:00:00Z\" VERSION=\"3.0\"><HEADER>"
  let tail = "</HEADER><TIME_ORDER/></ANNOTATION_DOCUMENT>"
  let content = [
    "<![CDATA[<<<]]>", "<![CDATA[<<&]]>", "x&#38;x", "x&#38;x&#38;x", "x&#38;x&lt;x",
    "&#38;x&#38;x", "x&lt;x&lt;x",
  ]
  for direction in [false, true] {
    let content = if direction {
      Array::makei(content.length(), i => content[content.length() - i - 1])
    } else {
      content
    }
    let xml = head +
      "<PROPERTY>" +
      content.join("</PROPERTY><PROPERTY>") +
      "</PROPERTY>" +
      tail
    let lim = { ..default_limits(), input_units: xml.length(), nodes: 45, }
    let f = parse_file(xml, limits=lim)
    let saved = write_file(f, limits=lim)
    assert_eq(parse_file(saved, limits=lim), f)
    let doc = parse(xml, limits=lim)
    assert_eq(parse(lim.write(doc), limits=lim), doc)
  }
}

///|
test "roundtrip: exact default input and event ceilings with one short reference left" {
  fn copies(n : Int32, s : String) -> String {
    String::make(n, 'x').replace_all(old="x", new=s)
  }
  let xml = "<ANNOTATION_DOCUMENT AUTHOR=\"" +
    copies(262143, "&lt;") +
    String::make(450818, 'a') +
    "\" VERSION=\"3.0\" DATE=\"2026-01-01T00:00:00Z\"><HEADER>" +
    copies(21, "<PROPERTY><![CDATA[<<<]]></PROPERTY>") +
    copies(21, "<PROPERTY>a&#38;&#38;b</PROPERTY>") +
    "<PROPERTY>" +
    copies(99803, "&#13;") +
    "</PROPERTY></HEADER><TIME_ORDER/></ANNOTATION_DOCUMENT>"
  assert_eq(xml.length(), default_limits().input_units)
  try parse_file(xml, limits={ ..default_limits(), nodes: 99999, }) catch {
    Budget(_) => ()
    other => raise other
  } noraise {
    _ => fail("fixture no longer reaches the event ceiling")
  }
  let f = parse_file(xml)
  let d = parse(xml)
  assert_eq(parse_file(write_file(f)), f)
  assert_eq(parse(write(d)), d)
}

///|
test "text planning: compare competing escape groups to exhaustive whole-run choices" {
  // Encoding <<< in plain text uses two extra events and only saves
  // units for names that are still available. Encoding a&&b in plain text
  // uses three extra events and always saves four units.
  let lt : TextRun = {
    extra: 2,
    refs: 3,
    short: 3,
    join: -1,
    bracket: false,
    after_gt: false,
  }
  let amp = { ..lt, extra: 3, refs: 2, short: 0, }
  for
    (n, named, cap) in [
      (105, 0, 210),
      (105, 1, 315),
      (105, 105, 315),
      (105, 210, 210),
      (105, 210, 420),
      (105, 315, 315),
      (4096, 4096, 12288),
    ] {
    for order in [true, false] {
      let runs = Array::makei(n * 2, i => {
        if (i < n) == order {
          lt
        } else {
          amp
        }
      })
      let plan = allocate_runs(runs, cap, named)
      let mut x = 0
      let mut y = 0
      for r in runs {
        if plan.pop().unwrap() == 1 {
          if r.short == 3 {
            x += 1
          } else {
            y += 1
          }
        }
      }
      assert_true(2 * x + 3 * y <= cap)
      let saved = 4 * y + (if 3 * x > named { named } else { 3 * x })
      let mut optimum = 0
      for a in 0..<(n + 1) {
        // For fixed a, every additional b saves exactly four units.
        if 2 * a > cap {
          break
        }
        let room = (cap - 2 * a) / 3
        let b = if room > n { n } else { room }
        let units = 4 * b + (if 3 * a > named { named } else { 3 * a })
        if units > optimum {
          optimum = units
        }
      }
      assert_eq(saved, optimum)
    }
  }
}
