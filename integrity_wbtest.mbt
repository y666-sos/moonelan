///|
fn external_lexicon_xml() -> String {
  (
    #|<ANNOTATION_DOCUMENT AUTHOR="review" DATE="2026-01-01T00:00:00Z" VERSION="3.0">
    #|<HEADER/>
    #|<TIME_ORDER>
    #|<TIME_SLOT TIME_SLOT_ID="s0" TIME_VALUE="0"/>
    #|<TIME_SLOT TIME_SLOT_ID="s1" TIME_VALUE="100"/>
    #|</TIME_ORDER>
    #|<TIER TIER_ID="speech" LINGUISTIC_TYPE_REF="base">
    #|<ANNOTATION>
    #|<ALIGNABLE_ANNOTATION ANNOTATION_ID="a" TIME_SLOT_REF1="s0" TIME_SLOT_REF2="s1" CVE_REF="n" LANG_REF="en"><ANNOTATION_VALUE>noun</ANNOTATION_VALUE></ALIGNABLE_ANNOTATION>
    #|</ANNOTATION>
    #|</TIER>
    #|<LINGUISTIC_TYPE LINGUISTIC_TYPE_ID="base" CONTROLLED_VOCABULARY_REF="lex"/>
    #|<LANGUAGE LANG_ID="en"/>
    #|<CONTROLLED_VOCABULARY CV_ID="lex" EXT_REF="ex"/>
    #|<EXTERNAL_REF EXT_REF_ID="ex" TYPE="ecv" VALUE="https://example.org/lex.ecv"/>
    #|</ANNOTATION_DOCUMENT>
  )
}

///|
fn lexicon_resource_xml() -> String {
  (
    #|<CV_RESOURCE>
    #|<LANGUAGE LANG_ID="en"/>
    #|<CONTROLLED_VOCABULARY CV_ID="lex">
    #|<CV_ENTRY_ML CVE_ID="n">
    #|<CVE_VALUE LANG_REF="en">noun</CVE_VALUE>
    #|</CV_ENTRY_ML>
    #|</CONTROLLED_VOCABULARY>
    #|</CV_RESOURCE>
  )
}

///|
test "external vocabulary free edits discard only the changed binding" {
  let d = parse(external_lexicon_xml())
  let r = parse_file(lexicon_resource_xml())
  let same = [Aligned("a", "s0", "s1", "noun")]
  assert_eq(set_value(d, "a", "noun"), d)
  assert_eq(replace_annotations(d, "speech", same), d)
  let changed = [Aligned("a", "s0", "s1", "other")]
  for
    edited in [
      set_value(d, "a", "other"),
      replace_annotations(d, "speech", changed),
    ] {
    let xml = write(edited)
    assert_true(xml.contains("LANG_REF=\"en\""))
    assert_true(!xml.contains("CVE_REF="))
    file_validate_vocabularies(parse_file(xml), resources=[r])
  }
  assert_eq(d, parse(external_lexicon_xml()))
  assert_true(write(d).contains("CVE_REF=\"n\""))
}

///|
test "vocabulary operations require an EXTERNAL_REF target, not just any XML ID" {
  let r = parse_file(lexicon_resource_xml())
  for id in ["s0", "a", "en"] {
    let file = parse_file(
      external_lexicon_xml().replace(
        old="EXT_REF=\"ex\"",
        new="EXT_REF=\"\{id}\"",
      ),
    )
    try file_validate_vocabularies(file, resources=[r]) catch {
      Invalid(_) => ()
      _ => fail("wrong error")
    } noraise {
      _ => fail("accepted non-external reference")
    }
    try file_select_cv(file, "a", "n", "en", resource=Some(r)) catch {
      Invalid(_) => ()
      _ => fail("wrong error")
    } noraise {
      _ => fail("selected from an invalid declaration")
    }
  }
  let valid = parse_file(
    external_lexicon_xml().replace(old="EXT_REF=\"ex\"", new="EXT_REF=\" ex \""),
  )
  file_validate_vocabularies(valid, resources=[r])
}

///|
fn partial_chain_xml() -> String {
  (
    #|<ANNOTATION_DOCUMENT AUTHOR="review" DATE="2026-01-01T00:00:00Z" VERSION="3.0">
    #|<HEADER/>
    #|<TIME_ORDER>
    #|<TIME_SLOT TIME_SLOT_ID="s0" TIME_VALUE="0"/>
    #|<TIME_SLOT TIME_SLOT_ID="mid"/>
    #|<TIME_SLOT TIME_SLOT_ID="s1" TIME_VALUE="100"/>
    #|</TIME_ORDER>
    #|<TIER TIER_ID="speech" LINGUISTIC_TYPE_REF="base">
    #|<ANNOTATION>
    #|<ALIGNABLE_ANNOTATION ANNOTATION_ID="a" TIME_SLOT_REF1="s0" TIME_SLOT_REF2="mid"><ANNOTATION_VALUE>noun</ANNOTATION_VALUE></ALIGNABLE_ANNOTATION>
    #|</ANNOTATION>
    #|<ANNOTATION>
    #|<ALIGNABLE_ANNOTATION ANNOTATION_ID="b" TIME_SLOT_REF1="mid" TIME_SLOT_REF2="s1"><ANNOTATION_VALUE>noun</ANNOTATION_VALUE></ALIGNABLE_ANNOTATION>
    #|</ANNOTATION>
    #|</TIER>
    #|<LINGUISTIC_TYPE LINGUISTIC_TYPE_ID="base"/>
    #|</ANNOTATION_DOCUMENT>
  )
}

///|
test "unaligned positive spans must fit the remaining whole milliseconds" {
  let d = parse(partial_chain_xml())
  for end in [0L, 1L] {
    try retime(d, [{ id: "s1", milliseconds: Some(end), }]) catch {
      _ => ()
    } noraise {
      _ => fail("unfillable retiming")
    }
  }
  for scale in [100, 101] {
    try resample(d, 1, scale) catch {
      _ => ()
    } noraise {
      _ => fail("unfillable resampling")
    }
  }
  let tight = resample(d, 1, 50)
  assert_eq(tight.times[1].milliseconds, None)
  let filled = retime(tight, [{ id: "mid", milliseconds: Some(1L), }])
  assert_eq(resolve(filled, "b"), { start: 1, end: 2, })
  assert_eq(d, parse(partial_chain_xml()))
}

///|
test "chains respect both unsigned bounds without inventing times" {
  let d = parse(partial_chain_xml())
  for (lo, hi) in [(None, Some(1L)), (Some(4294967294L), None)] {
    try
      retime(d, [
        { id: "s0", milliseconds: lo, },
        { id: "s1", milliseconds: hi, },
      ])
    catch {
      _ => ()
    } noraise {
      _ => fail("outside unsigned bounds")
    }
  }
  for (lo, hi) in [(None, Some(2L)), (Some(4294967293L), None), (None, None)] {
    let ok = retime(d, [
      { id: "s0", milliseconds: lo, },
      { id: "s1", milliseconds: hi, },
    ])
    assert_eq(ok.times[1].milliseconds, None)
  }
}

///|
fn split_with_idle_xml() -> String {
  (
    #|<ANNOTATION_DOCUMENT AUTHOR="review" DATE="2026-01-01T00:00:00Z" VERSION="3.0">
    #|<HEADER/>
    #|<TIME_ORDER>
    #|<TIME_SLOT TIME_SLOT_ID="s0" TIME_VALUE="0"/>
    #|<TIME_SLOT TIME_SLOT_ID="p1" TIME_VALUE="50"/>
    #|<TIME_SLOT TIME_SLOT_ID="unused"/>
    #|<TIME_SLOT TIME_SLOT_ID="p2" TIME_VALUE="50"/>
    #|<TIME_SLOT TIME_SLOT_ID="s1" TIME_VALUE="100"/>
    #|</TIME_ORDER>
    #|<TIER TIER_ID="speech" LINGUISTIC_TYPE_REF="base">
    #|<ANNOTATION>
    #|<ALIGNABLE_ANNOTATION ANNOTATION_ID="a" TIME_SLOT_REF1="s0" TIME_SLOT_REF2="s1"><ANNOTATION_VALUE>noun</ANNOTATION_VALUE></ALIGNABLE_ANNOTATION>
    #|</ANNOTATION>
    #|</TIER>
    #|<TIER TIER_ID="pieces" LINGUISTIC_TYPE_REF="child" PARENT_REF="speech">
    #|<ANNOTATION>
    #|<ALIGNABLE_ANNOTATION ANNOTATION_ID="b" TIME_SLOT_REF1="s0" TIME_SLOT_REF2="p1"><ANNOTATION_VALUE>noun</ANNOTATION_VALUE></ALIGNABLE_ANNOTATION>
    #|</ANNOTATION>
    #|<ANNOTATION>
    #|<ALIGNABLE_ANNOTATION ANNOTATION_ID="c" TIME_SLOT_REF1="p2" TIME_SLOT_REF2="s1"><ANNOTATION_VALUE>noun</ANNOTATION_VALUE></ALIGNABLE_ANNOTATION>
    #|</ANNOTATION>
    #|</TIER>
    #|<LINGUISTIC_TYPE LINGUISTIC_TYPE_ID="base"/>
    #|<LINGUISTIC_TYPE LINGUISTIC_TYPE_ID="child" TIME_ALIGNABLE="true" CONSTRAINTS="Time_Subdivision"/>
    #|<CONSTRAINT STEREOTYPE="Time_Subdivision"/>
    #|</ANNOTATION_DOCUMENT>
  )
}

///|
test "equal subdivision anchors coincide across unused unaligned slots" {
  let xml = split_with_idle_xml()
  let d = parse(xml)
  assert_eq(d.times[2].milliseconds, None)
  assert_eq(parse(write(d)), d)
  try retime(d, [{ id: "p2", milliseconds: Some(51L), }]) catch {
    _ => ()
  } noraise {
    _ => fail("real gap was lost")
  }
}

///|
test "graph import honors EAF 3.0 structural validation before projection" {
  for
    xml in [
      partial_chain_xml().replace(old="AUTHOR=\"review\"", new=""),
      partial_chain_xml()
      .replace(old="<HEADER/>", new="")
      .replace(old="</TIME_ORDER>", new="</TIME_ORDER><HEADER/>"),
      partial_chain_xml().replace(
        old="AUTHOR=",
        new="xsi:noNamespaceSchemaLocation=\"a\" AUTHOR=",
      ),
    ] {
    try parse(xml) catch {
      _ => ()
    } noraise {
      _ => fail("accepted malformed EAF 3.0")
    }
  }
}

///|
test "graph projection collapses typed XML whitespace but keeps string data" {
  let padded = external_lexicon_xml()
    .replace(old="\"s0\"", new="\" s0 \"")
    .replace(old="\"en\"", new="\" en \"")
    .replace(old="\"ex\"", new="\" ex \"")
    .replace(
      old="LINGUISTIC_TYPE_ID=",
      new="TIME_ALIGNABLE=\" true \" LINGUISTIC_TYPE_ID=",
    )
    .replace(old="\"review\"", new="\"  review  \"")
    .replace(old=">noun<", new="> noun <")
  let f = parse_file(padded)
  let d = file_document(f)
  assert_eq(d, parse(padded))
  assert_eq(d.author, "  review  ")
  assert_eq(annotation_value(d.tiers[0].annotations[0]), " noun ")
  assert_eq(d.times[0].id, "s0")
  let roundtrip = parse(write(d))
  assert_eq(roundtrip.tiers, d.tiers)
  assert_eq(
    roundtrip.extensions.annotation_attributes,
    d.extensions.annotation_attributes,
  )
  assert_eq(parse(write(roundtrip)), roundtrip)
}

///|
test "dateTime outer whitespace writes interoperable dates on both roots" {
  let date = "2026-01-01T00:00:00Z"
  let padded = "DATE=\" &#x9;" + date + "  \""
  for
    xml in [
      partial_chain_xml().replace(old="DATE=\"" + date + "\"", new=padded),
      lexicon_resource_xml().replace(
        old="<CV_RESOURCE>",
        new="<CV_RESOURCE " + padded + ">",
      ),
    ] {
    let file = parse_file(xml)
    let out = write_file(file)
    assert_true(out.contains("DATE=\"" + date + "\""))
    assert_eq(parse_file(out), file)
  }
}

///|
test "editing a reference releases its binding without touching other entries" {
  let child =
    #|<TIER TIER_ID="tags" LINGUISTIC_TYPE_REF="tag" PARENT_REF="speech">
    #|<ANNOTATION><REF_ANNOTATION ANNOTATION_ID="tag1" ANNOTATION_REF="a" CVE_REF="n"><ANNOTATION_VALUE>noun</ANNOTATION_VALUE></REF_ANNOTATION></ANNOTATION>
    #|</TIER>
    #|<LINGUISTIC_TYPE LINGUISTIC_TYPE_ID="tag" CONTROLLED_VOCABULARY_REF="lex" TIME_ALIGNABLE="false" CONSTRAINTS="Symbolic_Association"/>
  let xml = external_lexicon_xml()
    .replace(old="<LINGUISTIC_TYPE ", new=child + "<LINGUISTIC_TYPE ")
    .replace(
      old="<CONTROLLED_VOCABULARY ",
      new="<CONSTRAINT STEREOTYPE=\"Symbolic_Association\"/><CONTROLLED_VOCABULARY ",
    )
  let d = parse(xml)
  let r = parse_file(lexicon_resource_xml())
  let bound = d.extensions.annotation_attributes
  assert_eq(bound.length(), 2)
  let next = [Reference("tag1", "a", None, "other")]
  for
    edited in [
      set_value(d, "tag1", "other"),
      replace_annotations(d, "tags", next),
    ] {
    assert_eq(edited.extensions.annotation_attributes, [bound[0]])
    file_validate_vocabularies(parse_file(write(edited)), resources=[r])
  }
  assert_eq(d, parse(xml))
}

///|
test "an external entry cannot point its EXT_REF at a language in its own resource" {
  let file = parse_file(external_lexicon_xml())
  let resource = parse_file(
    lexicon_resource_xml().replace(old="CVE_ID=", new="EXT_REF=\"en\" CVE_ID="),
  )
  try file_validate_vocabularies(file, resources=[resource]) catch {
    Invalid(_) => ()
    _ => fail("unexpected error")
  } noraise {
    _ => fail("accepted language as EXTERNAL_REF")
  }
}

///|
test "parallel spans share a millisecond and unused slots cost no time" {
  let d = parse(partial_chain_xml())
  let other = {
    ..d.tiers[0],
    id: "parallel",
    annotations: [Aligned("c", "s0", "s1", "x")],
  }
  let doc = add_tier(d, other, Independent)
  let tight = resample(doc, 1, 50)
  let times = [
    tight.times[0],
    { id: "idle", milliseconds: None, },
    tight.times[1],
    tight.times[2],
  ]
  validate({ ..tight, times, })
}

///|
test "vocabulary sources distinguish document links from entry identifiers" {
  let resource = parse_file(lexicon_resource_xml())
  for kind in ["cve_id", "lexen_id", "iso12620"] {
    let xml = external_lexicon_xml().replace(
      old="TYPE=\"ecv\"",
      new="TYPE=\"\{kind}\"",
    )
    let file = parse_file(xml)
    try file_cv_value(file, "lex", "n", "en", resource=Some(resource)) catch {
      Invalid(_) => ()
      _ => fail("unexpected error")
    } noraise {
      _ => fail("resolved a document from an unrelated entry identifier")
    }
    try parse(xml) catch {
      _ => ()
    } noraise {
      _ => fail("accepted non-document link")
    }
  }
  let generic = external_lexicon_xml().replace(
    old="TYPE=\"ecv\"",
    new="TYPE=\"resource_url\"",
  )
  file_validate_vocabularies(parse_file(generic), resources=[resource])
  ignore(parse(generic))
}

///|
test "offline verification cannot silently pick inline entries over an external source" {
  let xml = external_lexicon_xml().replace(
    old="EXT_REF=\"ex\"/>",
    new="EXT_REF=\"ex\"><CV_ENTRY_ML CVE_ID=\"n\"><CVE_VALUE LANG_REF=\"en\">noun</CVE_VALUE></CV_ENTRY_ML></CONTROLLED_VOCABULARY>",
  )
  let file = parse_file(xml)
  assert_eq(parse_file(write_file(file)), file)
  try file_validate_vocabularies(file) catch {
    Invalid(_) => ()
    _ => fail("unexpected error")
  } noraise {
    _ => fail("accepted ambiguous sources")
  }
  try parse(xml) catch {
    _ => ()
  } noraise {
    _ => fail("accepted ambiguous graph vocabulary")
  }
}
