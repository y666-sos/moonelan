///|
test "compaction and filtering retain evidence for tied unknown boundaries" {
  let input = split_with_idle_xml().replace(
    old="TIME_SLOT_REF1=\"p2\"",
    new="TIME_SLOT_REF1=\"unused\"",
  )
  let d = parse(input)
  for
    result in [compact(d), select_tiers(d, ["pieces"]), extract_roots(d, ["a"])] {
    assert_eq(result.times, d.times)
    assert_eq(annotation_timing(result, "c").start_ms, None)
    assert_eq(parse(write(result)), result)
    assert_eq(compact(result), result)
  }
  assert_eq(compact(parse(split_with_idle_xml())).times.length(), 4)
}

///|
test "removing unrelated data preserves both bookends of a forced tie" {
  let xml = split_with_idle_xml()
    .replace(
      old="TIME_SLOT_ID=\"unused\"/>",
      new="TIME_SLOT_ID=\"x\"/><TIME_SLOT TIME_SLOT_ID=\"y\"/>",
    )
    .replace(old="TIME_SLOT_REF2=\"p1\"", new="TIME_SLOT_REF2=\"x\"")
    .replace(old="TIME_SLOT_REF1=\"p2\"", new="TIME_SLOT_REF1=\"y\"")
  let d = parse(xml)
  let other = {
    ..d.tiers[0],
    id: "other",
    annotations: [Aligned("extra", "p1", "s1", "independent")],
  }
  let b = add_tier(d, other, Independent)
  for result in [remove_annotation(b, "extra"), remove_tier(b, "other")] {
    assert_eq(result.times, d.times)
    assert_eq(annotation_timing(result, "b").end_ms, None)
    assert_eq(annotation_timing(result, "c").start_ms, None)
    assert_eq(parse(write(result)), result)
  }
  assert_eq(b.tiers[2].annotations.length(), 1)
}

///|
test "missing alignability follows the constraint; explicit conflicts still fail" {
  for kind in ["Symbolic_Association", "Symbolic_Subdivision"] {
    let source =
      #|<ANNOTATION_DOCUMENT AUTHOR="" DATE="2026-01-01T00:00:00Z" VERSION="3.0"><HEADER/>
      #|<TIME_ORDER><TIME_SLOT TIME_SLOT_ID="s"/><TIME_SLOT TIME_SLOT_ID="t"/></TIME_ORDER>
      #|<TIER TIER_ID="a" LINGUISTIC_TYPE_REF="base"><ANNOTATION><ALIGNABLE_ANNOTATION ANNOTATION_ID="n" TIME_SLOT_REF1="s" TIME_SLOT_REF2="t"><ANNOTATION_VALUE/></ALIGNABLE_ANNOTATION></ANNOTATION></TIER>
      #|<TIER TIER_ID="b" PARENT_REF="a" LINGUISTIC_TYPE_REF="ref"><ANNOTATION><REF_ANNOTATION ANNOTATION_ID="child" ANNOTATION_REF="n"><ANNOTATION_VALUE/></REF_ANNOTATION></ANNOTATION></TIER>
      #|<LINGUISTIC_TYPE LINGUISTIC_TYPE_ID="base"/><LINGUISTIC_TYPE LINGUISTIC_TYPE_ID="ref" CONSTRAINTS="K"/><CONSTRAINT STEREOTYPE="K"/></ANNOTATION_DOCUMENT>
    let xml = source.replace_all(old="\"K\"", new="\"\{kind}\"")
    let d = file_document(parse_file(xml))
    assert_eq(reference_path(d, "child"), ["child", "n"])
    assert_eq(parse(write(d)), d)
    assert_eq(
      parse(
        xml.replace(old="CONSTRAINTS=", new="TIME_ALIGNABLE=\"0\" CONSTRAINTS="),
      ),
      d,
    )
    try
      parse(
        xml.replace(
          old="CONSTRAINTS=",
          new="TIME_ALIGNABLE=\"true\" CONSTRAINTS=",
        ),
      )
    catch {
      _ => ()
    } noraise {
      _ => fail("contradictory flag accepted")
    }
  }
}

///|
test "schema aliases are validated before graph projection, even on metadata" {
  let ns = "http://www.w3.org/2001/XMLSchema-instance"
  let original = split_with_idle_xml()
  let xml = original
    .replace(
      old="AUTHOR=",
      new="xmlns=\"\" xmlns:i=\"\{ns}\" i:noNamespaceSchemaLocation=\"eaf.xsd\" AUTHOR=",
    )
    .replace(old="<HEADER/>", new="<HEADER i:type=\"headType\"/>")
    .replace(
      old="<CONSTRAINT ",
      new="<CONSTRAINT xmlns:z=\"\{ns}\" z:type=\"constraintType\" ",
    )
  let f = parse_file(xml)
  assert_true(is_eaf_xml(xml))
  assert_eq(file_document(f), parse(original))
  assert_eq(parse(xml), parse(original))
  assert_eq(parse_file(write_file(f)), f)
  for
    invalid in [
      xml.replace(old="headType", new="timeType"),
      xml.replace_all(old=ns, new="urn:foreign"),
      xml.replace(old="z:type=", new="z:unknown="),
    ] {
    try parse(invalid) catch {
      _ => ()
    } noraise {
      _ => fail("ignored unsupported schema hint")
    }
  }
}

///|
test "typed whitespace collapses every character reference, not only the first" {
  let src = split_with_idle_xml()
    .replace(
      old="DATE=\"2026-01-01T00:00:00Z\"",
      new="DATE=\"&#xA;2026-01-01T00:00:00Z&#xA;\"",
    )
    .replace(old="TIME_VALUE=\"50\"", new="TIME_VALUE=\"&#9;50&#9;\"")
    .replace(old="ANNOTATION_ID=\"a\"", new="ANNOTATION_ID=\"&#13;a&#13;\"")
    .replace(
      old="</ANNOTATION_DOCUMENT>",
      new="<REF_LINK_SET LINK_SET_ID=\"L\"><GROUP_REF_LINK REF_LINK_ID=\"g\" REFS=\"&#9;a&#9;b&#9;c&#9;\"/></REF_LINK_SET></ANNOTATION_DOCUMENT>",
    )
  let f = file_rename_annotation(parse_file(src), "b", "renamed")
  let g = rename_annotation(parse(src), "b", "renamed")
  for output in [write_file(f), write(g)] {
    assert_true(output.contains("REFS=\"a renamed c\""))
    assert_eq(parse(output), g)
  }
  try parse_file(src.replace(old="&#9;50&#9;", new="&#9;5&#9;0&#9;")) catch {
    _ => ()
  } noraise {
    _ => fail("inner whitespace in number accepted")
  }
}

///|
test "schema instance QNames are canonical at both interchange boundaries" {
  let ns = "http://www.w3.org/2001/XMLSchema-instance"
  let original = split_with_idle_xml()
    .replace(old="AUTHOR=", new="xmlns:i=\"\{ns}\" AUTHOR=")
    .replace(old="<HEADER/>", new="<HEADER i:type=\"headType\"/>")
    .replace(
      old="<CONSTRAINT ",
      new="<CONSTRAINT xmlns:z=\"\{ns}\" z:type=\"constraintType\" ",
    )
  let padded = original
    .replace(old="headType", new=" &#x9;headType &#xD;")
    .replace(old="constraintType", new=" constraintType ")
  let file = parse_file(original)
  let f = parse_file(padded)
  assert_eq(f, file)
  assert_eq(write_file(f), write_file(file))
  let raw = file_map(file.root, fn(e) {
    {
      ..e,
      attributes: e.attributes.map(a => {
        if a.0 == "i:type" || a.0 == "z:type" {
          (a.0, " " + a.1 + " ")
        } else {
          a
        }
      }),
    }
  })
  assert_eq(write_file({ root: raw, }), write_file(file))
  assert_true(write_file({ root: raw, }).contains("i:type=\"headType\""))
  assert_eq(parse_file(write_file({ root: raw, })), file)
  assert_eq(parse(padded), parse(original))
}
