///|
fn bilingual_file() -> String {
  (
    #|<ANNOTATION_DOCUMENT AUTHOR="demo" VERSION="3.0" DATE="2026-01-01T00:00:00Z"><HEADER/><TIME_ORDER><TIME_SLOT TIME_SLOT_ID="start"/><TIME_SLOT TIME_SLOT_ID="end"/></TIME_ORDER>
    #|<TIER TIER_ID="t" LINGUISTIC_TYPE_REF="kind" LANG_REF="eng"><ANNOTATION><ALIGNABLE_ANNOTATION ANNOTATION_ID="item" TIME_SLOT_REF1="start" TIME_SLOT_REF2="end" CVE_REF="noun"><ANNOTATION_VALUE>名词</ANNOTATION_VALUE></ALIGNABLE_ANNOTATION></ANNOTATION></TIER>
    #|<LINGUISTIC_TYPE LINGUISTIC_TYPE_ID="kind" CONTROLLED_VOCABULARY_REF="terms"/><LANGUAGE LANG_ID="eng"/><LANGUAGE LANG_ID="zho"/>
    #|<CONTROLLED_VOCABULARY CV_ID="terms"><CV_ENTRY_ML CVE_ID="noun"><CVE_VALUE LANG_REF="eng">noun</CVE_VALUE><CVE_VALUE LANG_REF="zho">名词</CVE_VALUE></CV_ENTRY_ML></CONTROLLED_VOCABULARY></ANNOTATION_DOCUMENT>
  )
}

///|
test "file CV bindings inherit the tier language unless explicitly overridden" {
  let input = parse_file(bilingual_file())
  try file_validate_vocabularies(input) catch {
    Invalid(_) => ()
    other => raise other
  } noraise {
    _ => fail("accepted text for a different language from the tier")
  }
  let selected = file_select_cv(input, "item", "noun", "zho")
  file_validate_vocabularies(parse_file(write_file(selected)))
  let unqualified = parse_file(
    bilingual_file().replace(
      old=" LANG_REF=\"eng\"><ANNOTATION>",
      new="><ANNOTATION>",
    ),
  )
  file_validate_vocabularies(unqualified)
  assert_eq(input, parse_file(bilingual_file()))
}

///|
test "a CV selection cannot depend on duplicate language value order" {
  for extra in ["noun", "other"] {
    let input = parse_file(
      bilingual_file().replace(
        old="</CV_ENTRY_ML>",
        new="<CVE_VALUE LANG_REF=\"eng\">\{extra}</CVE_VALUE></CV_ENTRY_ML>",
      ),
    )
    let original = write_file(input)
    try file_select_cv(input, "item", "noun", "eng") catch {
      Invalid(_) => ()
      other => raise other
    } noraise {
      _ => fail("ambiguous selection silently used the first value")
    }
    assert_eq(write_file(input), original)
    assert_eq(file_cv_value(input, "terms", "noun", "zho"), "名词")
  }
}

///|
test "mixed-case UTF-8 encoding declarations are equivalent" {
  let input = parse_file(file_fixture())
  for encoding in ["Utf-8", "uTf-8", "UTF-8", "utf-8"] {
    let declared = "<?xml version=\"1.0\" encoding=\"\{encoding}\"?>" +
      file_fixture()
    assert_eq(parse_file(declared), input)
  }
  try
    parse_file("<?xml version=\"1.0\" encoding=\"UTF-16\"?>" + file_fixture())
  catch {
    _ => ()
  } noraise {
    _ => fail("non-UTF-8 declaration accepted")
  }
}

///|
test "schema hints must be unique by namespace, not prefix" {
  let prefix = "http://www.w3.org/2001/XMLSchema-instance"
  let aliases = "xmlns:x=\"\{prefix}\" xmlns:y=\"\{prefix}\""
  let hint = "noNamespaceSchemaLocation=\"eaf.xsd\""
  let input = file_fixture().replace(
    old="AUTHOR=",
    new="\{aliases} x:\{hint} AUTHOR=",
  )
  validate_file(parse_file(input))
  try parse_file(input.replace(old="AUTHOR=", new="y:\{hint} AUTHOR=")) catch {
    _ => ()
  } noraise {
    _ => fail("duplicate expanded attribute accepted")
  }
}

///|
test "reserved namespace URIs cannot be rebound to arbitrary prefixes" {
  for
    uri in [
      "http://www.w3.org/XML/1998/namespace", "http://www.w3.org/2000/xmlns/",
    ] {
    let input = file_fixture().replace(
      old="AUTHOR=",
      new="xmlns:other=\"\{uri}\" AUTHOR=",
    )
    try parse_file(input) catch {
      _ => ()
    } noraise {
      _ => fail("accepted reserved URI \{uri}")
    }
  }
}
