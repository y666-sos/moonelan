///|
fn edit_sample() -> String {
  (
    #|<ANNOTATION_DOCUMENT AUTHOR="test" DATE="2026-01-01T00:00:00Z" VERSION="3.0"><HEADER/><TIME_ORDER><TIME_SLOT TIME_SLOT_ID="s0" TIME_VALUE="0"/><TIME_SLOT TIME_SLOT_ID="s1" TIME_VALUE="100"/></TIME_ORDER>
    #|<TIER TIER_ID="speech" LINGUISTIC_TYPE_REF="base"><ANNOTATION><ALIGNABLE_ANNOTATION ANNOTATION_ID="a" TIME_SLOT_REF1="s0" TIME_SLOT_REF2="s1"><ANNOTATION_VALUE>noun</ANNOTATION_VALUE></ALIGNABLE_ANNOTATION></ANNOTATION></TIER>
    #|<LINGUISTIC_TYPE LINGUISTIC_TYPE_ID="base"/><LINGUISTIC_TYPE LINGUISTIC_TYPE_ID="spare" CONTROLLED_VOCABULARY_REF="lex" GRAPHIC_REFERENCES="true"/><LANGUAGE LANG_ID="en"/><CONSTRAINT STEREOTYPE="Included_In" DESCRIPTION="retained"/>
    #|<CONTROLLED_VOCABULARY CV_ID="lex"><CV_ENTRY_ML CVE_ID="n"><CVE_VALUE LANG_REF="en">noun</CVE_VALUE></CV_ENTRY_ML></CONTROLLED_VOCABULARY></ANNOTATION_DOCUMENT>
  )
}

///|
fn add_notes(d : Document) -> Document raise EafError {
  add_tier(
    d,
    {
      id: "notes",
      linguistic_type: "sym",
      parent: Some("speech"),
      participant: "",
      annotator: "",
      annotations: [Reference("r", "a", None, "note")],
    },
    SymbolicAssociation,
  )
}

///|
test "replacing annotations keeps metadata on a declared but unused type" {
  let d = parse(edit_sample())
  let b = replace_annotations(d, "speech", d.tiers[0].annotations)
  assert_eq(b, d)
  let t = {
    ..d.tiers[0],
    id: "later",
    linguistic_type: "spare",
    annotations: [],
  }
  assert_eq(
    vocabulary_choices(add_tier(b, t, Independent), "later", "en").length(),
    1,
  )
}

///|
test "compact drops metadata only with its owner and can be reopened" {
  let d = parse(edit_sample())
  let b = compact(d)
  validate(b)
  assert_eq(b.types.length(), 1)
  assert_true(b.extensions.type_attributes.is_empty())
  assert_eq(file_document(document_file(b)), b)
  assert_eq(d.extensions.type_attributes.length(), 1)
}

///|
test "writing new tiers completes partial constraint declarations once" {
  let d = add_notes(parse(edit_sample()))
  let f = document_file(d)
  let decls = schema_select(f.root, ["CONSTRAINT"])
  assert_eq(decls.length(), 2)
  assert_eq(attr(decls[0].attributes, "DESCRIPTION"), Some("retained"))
  assert_eq(
    attr(decls[1].attributes, "STEREOTYPE"),
    Some("Symbolic_Association"),
  )
  assert_eq(document_file(file_document(f)), f)
}

///|
test "duplicate constraint declarations cannot pass direct graph parsing" {
  let xml = edit_sample().replace(
    old="<CONSTRAINT ",
    new="<CONSTRAINT STEREOTYPE=\"Included_In\"/><CONSTRAINT ",
  )
  try parse(xml) catch {
    Invalid(_) => ()
    other => raise other
  } noraise {
    _ => fail("duplicate declaration")
  }
}

///|
test "media sources stay with each occurrence even if URLs coincide" {
  for sources in [["A", ""], ["", "B"], ["A", "B"], ["", ""]] {
    let mut header = "<HEADER>"
    for i, source in sources {
      let extra = if source.is_empty() {
        ""
      } else {
        " EXTRACTED_FROM=\"\{source}\""
      }
      header += "<MEDIA_DESCRIPTOR MEDIA_URL=\"file:///same.wav\" MIME_TYPE=\"audio/wav\" TIME_ORIGIN=\"\{i}\"\{extra}/>"
    }
    let d = parse(
      edit_sample().replace(old="<HEADER/>", new=header + "</HEADER>"),
    )
    let edited = rename_annotation(d, "a", "renamed")
    let output = document_file(edited)
    let media = schema_select(output.root, ["HEADER", "MEDIA_DESCRIPTOR"])
    assert_eq(
      media.map(fn(m) { attr(m.attributes, "EXTRACTED_FROM").unwrap_or("") }),
      sources,
    )
    assert_eq(file_document(output), edited)
  }
}

///|
test "time windows only require known endpoints on the selected tier" {
  let draft =
    #|<TIER TIER_ID="draft" LINGUISTIC_TYPE_REF="base"><ANNOTATION><ALIGNABLE_ANNOTATION ANNOTATION_ID="b" TIME_SLOT_REF1="s1" TIME_SLOT_REF2="s2"><ANNOTATION_VALUE/></ALIGNABLE_ANNOTATION></ANNOTATION></TIER>
  let xml = edit_sample().replace(
    old="</TIME_ORDER>",
    new="<TIME_SLOT TIME_SLOT_ID=\"s2\"/></TIME_ORDER>" + draft,
  )
  let d = add_notes(parse(xml))
  for tier in ["speech", "notes"] {
    assert_eq(annotations_between(d, tier, 10, 20).length(), 1)
    assert_eq(annotations_between(d, tier, 100, 101).length(), 0)
  }
  try annotations_between(d, "draft", 10, 20) catch {
    Invalid(_) => ()
    other => raise other
  } noraise {
    _ => fail("unknown time was silently dropped")
  }
}

///|
fn terms_resource() -> String {
  (
    #|<CV_RESOURCE><LANGUAGE LANG_ID="eng"/><CONTROLLED_VOCABULARY CV_ID="terms"><CV_ENTRY_ML CVE_ID="noun"><CVE_VALUE LANG_REF="eng">noun</CVE_VALUE></CV_ENTRY_ML></CONTROLLED_VOCABULARY></CV_RESOURCE>
  )
}

///|
fn external_terms() -> String {
  (
    #|<ANNOTATION_DOCUMENT AUTHOR="demo" VERSION="3.0" DATE="2026-01-01T00:00:00Z"><HEADER/><TIME_ORDER><TIME_SLOT TIME_SLOT_ID="start"/><TIME_SLOT TIME_SLOT_ID="end"/></TIME_ORDER>
    #|<TIER TIER_ID="t" LINGUISTIC_TYPE_REF="kind" LANG_REF="eng"><ANNOTATION><ALIGNABLE_ANNOTATION ANNOTATION_ID="item" TIME_SLOT_REF1="start" TIME_SLOT_REF2="end" CVE_REF="noun"><ANNOTATION_VALUE>noun</ANNOTATION_VALUE></ALIGNABLE_ANNOTATION></ANNOTATION></TIER>
    #|<LINGUISTIC_TYPE LINGUISTIC_TYPE_ID="kind" CONTROLLED_VOCABULARY_REF="terms"/><LANGUAGE LANG_ID="eng"/><CONTROLLED_VOCABULARY CV_ID="terms" EXT_REF="ex"/><EXTERNAL_REF EXT_REF_ID="ex" TYPE="ecv" VALUE="terms.ecv"/></ANNOTATION_DOCUMENT>
  )
}

///|
fn expect_binding_error(
  xml : String,
  resources : Array[EafFile],
  parts : Array[String],
) -> Unit raise {
  let f = parse_file(xml)
  try file_validate_vocabularies(f, resources~) catch {
    Invalid(message) =>
      for part in parts {
        assert_true(message.contains(part), msg=message)
      }
    other => raise other
  } noraise {
    _ => fail("accepted invalid binding")
  }
}

///|
test "CV diagnostics locate the affected binding and identify the cause" {
  let xml = external_terms()
  let r = parse_file(terms_resource())
  file_validate_vocabularies(parse_file(xml), resources=[r])
  let fields = ["item", "terms", "noun"]
  expect_binding_error(xml, [], fields + ["missing external"])
  expect_binding_error(xml, [r, r], fields + ["ambiguous external"])
  expect_binding_error(
    xml.replace(old="CVE_REF=\"noun\"", new="CVE_REF=\"other\""),
    [r],
    ["item", "terms", "other", "missing entry"],
  )
  expect_binding_error(
    xml.replace(old=">noun<", new=">wrong<"),
    [r],
    fields + ["text mismatch"],
  )
}

///|
test "reference links check CV owner, resource, entry and inherited language but not free text" {
  let r = parse_file(terms_resource())
  for
    link in [
      "<CROSS_REF_LINK REF_LINK_ID=\"link\" REF1=\"item\" REF2=\"item\" CVE_REF=\"noun\">related</CROSS_REF_LINK>",
      "<GROUP_REF_LINK REF_LINK_ID=\"link\" REFS=\"item item\" CVE_REF=\"noun\"/>",
    ] {
    let xml = external_terms()
      .replace(old=" CVE_REF=\"noun\"", new="")
      .replace(
        old="<EXTERNAL_REF ",
        new="<REF_LINK_SET LINK_SET_ID=\"links\" CV_REF=\"terms\" LANG_REF=\"eng\">" +
          link +
          "</REF_LINK_SET><EXTERNAL_REF ",
      )
    file_validate_vocabularies(parse_file(xml), resources=[r])
    expect_binding_error(xml, [], ["link", "missing external"])
    expect_binding_error(
      xml.replace(old="CVE_REF=\"noun\"", new="CVE_REF=\"ghost\""),
      [r],
      ["link", "missing entry"],
    )
    expect_binding_error(xml.replace(old=" CV_REF=\"terms\"", new=""), [r], [
      "link", "without",
    ])
    expect_binding_error(
      xml.replace(old=" CV_REF=\"terms\"", new=" CV_REF=\"ghost\""),
      [r],
      ["link", "ghost"],
    )
  }
}

///|
test "internal vocabulary does not compete with unrelated external resources" {
  let r = parse_file(terms_resource())
  let file = parse_file(bilingual_file().replace(old=">名词<", new=">noun<"))
  file_validate_vocabularies(file, resources=[r, r])
}

///|
test "a resource language must refer to LANGUAGE rather than any XML ID" {
  let bad = terms_resource()
    .replace(old="<LANGUAGE LANG_ID=\"eng\"/>", new="")
    .replace(
      old="</CV_RESOURCE>",
      new="<EXTERNAL_REF EXT_REF_ID=\"eng\" TYPE=\"ecv\" VALUE=\"res\"/></CV_RESOURCE>",
    )
  let r = parse_file(bad)
  try file_cv_value(r, "terms", "noun", "eng") catch {
    Invalid(_) => ()
    other => raise other
  } noraise {
    _ => fail("wrong ID kind")
  }
  expect_binding_error(external_terms(), [r], ["language"])
}

///|
test "file grammar rejects whitespace in empty types and invalid URI references" {
  for
    xml in [
      edit_sample().replace(
        old="LANG_ID=\"en\"/>",
        new="LANG_ID=\"en\">&#10;</LANGUAGE>",
      ),
      edit_sample().replace(
        old="<HEADER/>",
        new="<LICENSE LICENSE_URL=\"%m1\"/><HEADER/>",
      ),
    ] {
    try parse_file(xml) catch {
      Invalid(_) => ()
      other => raise other
    } noraise {
      _ => fail("accepted invalid file")
    }
  }
}

///|
test "URI authority distinguishes user info and bracketed hosts" {
  for
    uri in [
      "//u[a]@h", "//host:2147483648", "a[b]", "x?%yy", "//user@user@host",
    ] {
    let xml = edit_sample().replace(
      old="<HEADER/>",
      new="<LICENSE LICENSE_URL=\"\{uri}\"/><HEADER/>",
    )
    try parse_file(xml) catch {
      Invalid(_) => ()
      other => raise other
    } noraise {
      _ => fail("accepted \{uri}")
    }
  }
  for
    uri in [
      "//user@[::1]:80/a", "file:a#x[y]", "urn:example:x", "../声音%20file", "",
    ] {
    let xml = edit_sample().replace(
      old="<HEADER/>",
      new="<LICENSE LICENSE_URL=\"\{uri}\"/><HEADER/>",
    )
    let file = parse_file(xml)
    assert_eq(parse_file(write_file(file)), file)
  }
}

///|
test "time slots reject signs but media time origins remain signed" {
  for value in ["+0", "-0", "-0000", " +4294967295 ", "+1"] {
    let xml = edit_sample().replace(
      old="TIME_VALUE=\"0\"",
      new="TIME_VALUE=\"\{value}\"",
    )
    try parse_file(xml) catch {
      Invalid(_) => ()
      other => raise other
    } noraise {
      _ => fail("accepted signed slot \{value}")
    }
    try parse(xml) catch {
      Invalid(_) => ()
      other => raise other
    } noraise {
      _ => fail("projected signed slot \{value}")
    }
    let media = edit_sample().replace(
      old="<HEADER/>",
      new="<HEADER><MEDIA_DESCRIPTOR MEDIA_URL=\"track.wav\" MIME_TYPE=\"audio/wav\" TIME_ORIGIN=\"\{value}\"/></HEADER>",
    )
    validate_file(document_file(parse(media)))
  }
  assert_eq(parse_milliseconds("  0004294967295 "), 4294967295L)
}

///|
test "hand-built duplicate URL metadata must identify each occurrence" {
  let xml = edit_sample().replace(
    old="<HEADER/>",
    new="<HEADER><MEDIA_DESCRIPTOR MEDIA_URL=\"track.wav\" MIME_TYPE=\"audio/wav\" EXTRACTED_FROM=\"source\"/></HEADER>",
  )
  let d = parse(xml)
  let ambiguous = { ..d, media: [d.media[0], d.media[0]], }
  try write(ambiguous) catch {
    Invalid(_) => ()
    other => raise other
  } noraise {
    _ => fail("guessed a source location")
  }
  validate(d)
}

///|
test "removing an annotation preserves type declarations until explicit compaction" {
  let d = parse(edit_sample())
  let b = remove_annotation(d, "a")
  assert_eq(b.times.length(), 0)
  assert_eq(b.types, d.types)
  assert_eq(b.extensions.type_attributes, d.extensions.type_attributes)
  let saved = file_document(document_file(b))
  let t = { ..saved.tiers[0], id: "later", linguistic_type: "spare", }
  let reused = add_tier(saved, t, Independent)
  assert_eq(vocabulary_choices(reused, "later", "en").length(), 1)
  assert_eq(compact(b).types.length(), 1)
  assert_eq(d, parse(edit_sample()))
}
