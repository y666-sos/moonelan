///|
test "graph link vocabularies check the set, the entry and the effective language" {
  for
    link in [
      "<GROUP_REF_LINK REF_LINK_ID=\"l\" REFS=\"item\" CVE_REF=\"noun\">free</GROUP_REF_LINK>",
      "<CROSS_REF_LINK REF_LINK_ID=\"l\" REF1=\"item\" REF2=\"item\" CVE_REF=\"noun\"/>",
    ] {
    let xml = bilingual_file()
      .replace(old=" CVE_REF=\"noun\"", new="")
      .replace(old="<CVE_VALUE LANG_REF=\"zho\">名词</CVE_VALUE>", new="")
      .replace(
        old="</ANNOTATION_DOCUMENT>",
        new="<REF_LINK_SET LINK_SET_ID=\"links\" LANG_REF=\"zho\" CV_REF=\"terms\">" +
          link +
          "</REF_LINK_SET></ANNOTATION_DOCUMENT>",
      )
    let good = xml.replace(old="CVE_REF=", new="LANG_REF=\"eng\" CVE_REF=")
    let d = parse(good)
    file_validate_vocabularies(document_file(d))
    assert_true(write(d).contains("LANG_REF=\"eng\" CVE_REF=\"noun\""))
    for
      bad in [
        xml,
        good.replace(old=" CV_REF=\"terms\"", new=""),
        good.replace(old="CVE_REF=\"noun\"", new="CVE_REF=\"missing\""),
      ] {
      let f = parse_file(bad)
      try file_document(f) catch {
        Invalid(_) => ()
        other => raise other
      } noraise {
        _ => fail("graph accepted a broken link vocabulary binding")
      }
      try file_validate_vocabularies(f) catch {
        Invalid(_) => ()
        other => raise other
      } noraise {
        _ => fail("file CV check accepted a broken binding")
      }
    }
    let external = external_terms().replace(
      old="<EXTERNAL_REF ",
      new="<REF_LINK_SET LINK_SET_ID=\"links\" LANG_REF=\"eng\" CV_REF=\"terms\">" +
        link +
        "</REF_LINK_SET><EXTERNAL_REF ",
    )
    file_validate_vocabularies(document_file(parse(external)), resources=[
      parse_file(terms_resource()),
    ])
  }
}

///|
test "prefix declarations require literal URI references, including nested bindings" {
  let xml = external_terms()
  for
    uri in [
      " ", " x ", "bad%", "urn:two words", "http://h:bad/", "1:wrong", "urn:foo\\bar",
      "urn:a&#9;b", "urn:{foo}",
    ] {
    for tag in ["HEADER", "ANNOTATION_DOCUMENT", "TIER", "ANNOTATION_VALUE"] {
      let input = xml.replace(old="<\{tag}", new="<\{tag} xmlns:x=\"\{uri}\"")
      try parse_file(input) catch {
        Invalid(_) => ()
        other => raise other
      } noraise {
        _ => fail("accepted bad namespace URI")
      }
    }
  }
  let file = parse_file(xml)
  file.root.attributes.push(("xmlns:x", "urn:bad%0"))
  try write_file(file) catch {
    Invalid(_) => ()
    other => raise other
  } noraise {
    _ => fail("serialized bad namespace URI")
  }
  for uri in ["urn:a%20b", "http://[::1]/a", "local/path", "urn:aa?b=c&amp;d=e"] {
    let input = xml.replace(old="<HEADER", new="<HEADER xmlns:x=\"\{uri}\"")
    assert_eq(parse_file(write_file(parse_file(input))), parse_file(input))
    assert_eq(parse(input), parse(xml))
  }
}

///|
test "unused constraint spellings remain available as ordinary XML IDs" {
  for
    id in [
      "Time_Subdivision", "Symbolic_Association", "Included_In", "Symbolic_Subdivision",
    ] {
    let xml = external_terms().replace(
      old="ANNOTATION_ID=\"item\"",
      new="ANNOTATION_ID=\"\{id}\"",
    )
    let d = file_document(parse_file(xml))
    let f = document_file(d)
    assert_eq(annotation_id(file_document(f).tiers[0].annotations[0]), id)
    assert_true(!write_file(f).contains("STEREOTYPE=\"\{id}\""))
    assert_eq(write(parse(write(d))), write(d))
    let conflict = snapshot(d)
    conflict.types.push({ id: "other", constraint: parse_constraint(id), })
    try write(conflict) catch {
      Invalid(_) => ()
      other => raise other
    } noraise {
      _ => fail("used constraint was shadowed")
    }
    let declared = snapshot(d)
    declared.extensions.elements.push({
      name: "CONSTRAINT",
      attributes: [("STEREOTYPE", id)],
      text: "",
      children: [],
    })
    try validate(declared) catch {
      Invalid(_) => ()
      other => raise other
    } noraise {
      _ => fail("declared constraint was shadowed")
    }
  }
  let mixed = external_terms()
    .replace(old="EXT_REF_ID=\"ex\"", new="EXT_REF_ID=\"Included_In\"")
    .replace(old="EXT_REF=\"ex\"", new="EXT_REF=\"Included_In\"")
    .replace_all(old="\"start\"", new="\"Time_Subdivision\"")
    .replace(
      old="<CONTROLLED_VOCABULARY ",
      new="<CONSTRAINT STEREOTYPE=\"Symbolic_Association\"/><CONTROLLED_VOCABULARY ",
    )
  assert_eq(parse(write(parse(mixed))), parse(mixed))
}

///|
test "link cleanup follows reverse chains without affecting independent cycles" {
  let d = parse(
    external_terms().replace(
      old="<EXTERNAL_REF ",
      new="<REF_LINK_SET LINK_SET_ID=\"links\"/><EXTERNAL_REF ",
    ),
  )
  let links = d.extensions.elements[2].children
  for i in 0..<2048 {
    let target = if i == 2047 { "item" } else { "l" + (i + 1).to_string() }
    links.push({
      name: "GROUP_REF_LINK",
      attributes: [
        ("REF_LINK_ID", "l" + i.to_string()),
        ("REFS", target + " " + target),
      ],
      text: "",
      children: [],
    })
  }
  for
    (id, refs) in [
      ("loopA", "loopB"),
      ("loopB", "loopA"),
      ("brokenA", "brokenB l0"),
      ("brokenB", "brokenA"),
    ] {
    links.push({
      name: "GROUP_REF_LINK",
      attributes: [("REF_LINK_ID", id), ("REFS", refs)],
      text: "",
      children: [],
    })
  }
  links.push({
    name: "CROSS_REF_LINK",
    attributes: [("REF_LINK_ID", "branch"), ("REF1", "l0"), ("REF2", "loopA")],
    text: "",
    children: [],
  })
  let kept = [links[2048], links[2049]]
  for
    clean in [
      remove_annotation(d, "item"),
      replace_annotations(d, "t", []),
      select_tiers(d, []),
      extract_roots(d, []),
      remove_tier(d, "t"),
    ] {
    assert_eq(clean.extensions.elements[2].children, kept)
    validate_file(document_file(clean))
  }
  assert_eq(links.length(), 2053)
  validate(d)
}

///|
test "public identifiers exclude forbidden XML characters at Unicode boundaries" {
  let original = parse(external_terms())
  for name in ["tier \u{FFFD}", "\u{10000}", "\u{10FFFF}", "层名 2"] {
    validate_identifier(name)
    let renamed = rename_tier(original, "t", name)
    assert_eq(parse(write(renamed)).tiers[0].id, name)
  }
  for
    name in ["\u{FFFE}", "x\u{FFFF}", "\u{0000}", "\u{001F}", "a\tb", "x&y", ""] {
    try validate_identifier(name) catch {
      Invalid(_) => ()
      other => raise other
    } noraise {
      _ => fail("accepted an unsafe XML identifier")
    }
    try rename_tier(original, "t", name) catch {
      Invalid(_) => ()
      other => raise other
    } noraise {
      _ => fail("accepted an unsafe tier name")
    }
  }
  assert_eq(original.tiers[0].id, "t")
}

///|
test "large tier depth overrides cannot bypass safe XML nesting" {
  let xml = StringBuilder()
  xml.write_string(
    "<ANNOTATION_DOCUMENT VERSION=\"3.0\" DATE=\"2026-01-01T00:00:00Z\" AUTHOR=\"\">",
  )
  for _ in 0..<8192 {
    xml.write_string("<TIER>")
  }
  for _ in 0..<8192 {
    xml.write_string("</TIER>")
  }
  xml.write_string("</ANNOTATION_DOCUMENT>")
  let text = xml.to_string()
  let limits = { ..default_limits(), depth: 10000, }
  try parse_file(text, limits~) catch {
    Budget(_) => ()
    other => raise other
  } noraise {
    _ => fail("file accepted deep XML")
  }
  try parse(text, limits~) catch {
    Budget(_) => ()
    other => raise other
  } noraise {
    _ => fail("graph accepted deep XML")
  }
  assert_true(!is_eaf_xml(text))
  assert_eq(parse(external_terms(), limits~), parse(external_terms()))
}

///|
test "snapshot copies nested draft metadata without recursion or aliasing" {
  let draft = empty_document()
  let mut node : Element = {
    name: "TIER",
    attributes: [],
    children: [],
    text: "leaf",
  }
  for _ in 0..<4096 {
    node = { ..node, children: [node], text: "", }
  }
  draft.extensions.elements.push(node)
  let copy = snapshot(draft)
  let mut cloned = copy.extensions.elements[0]
  for _ in 0..<4096 {
    let next = cloned.children[0]
    cloned.children.clear()
    assert_eq(node.children.length(), 1)
    let source = node.children[0]
    node.children.clear()
    node = source
    cloned = next
  }
  assert_eq(cloned.text, "leaf")
  cloned.attributes.push(("x", "y"))
  assert_true(node.attributes.is_empty())
  draft.extensions.elements.clear()
  node.children.push(node)
  draft.extensions.elements.push(node)
  let cycle = snapshot(draft).extensions.elements[0]
  assert_true(physical_equal(cycle.children, cycle.children[0].children))
  cycle.children.clear()
  assert_eq(node.children.length(), 1)
  node.children.clear()
}
