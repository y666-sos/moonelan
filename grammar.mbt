///|
fn file_fields(tag : String) -> (Array[String], Array[String]) raise EafError {
  match tag {
    "TIME_ORDER" | "ANNOTATION" | "ANNOTATION_VALUE" => ([], [])
    "TIME_SLOT" => (["TIME_SLOT_ID"], ["TIME_VALUE"])
    "TIER" =>
      (
        ["TIER_ID", "LINGUISTIC_TYPE_REF"],
        [
          "PARENT_REF", "PARTICIPANT", "ANNOTATOR", "LANG_REF", "DEFAULT_LOCALE",
          "EXT_REF",
        ],
      )
    "LINGUISTIC_TYPE" =>
      (
        ["LINGUISTIC_TYPE_ID"],
        [
          "CONSTRAINTS", "TIME_ALIGNABLE", "GRAPHIC_REFERENCES", "LEXICON_REF", "CONTROLLED_VOCABULARY_REF",
          "EXT_REF",
        ],
      )
    "CONSTRAINT" => (["STEREOTYPE"], ["DESCRIPTION"])
    "ALIGNABLE_ANNOTATION" =>
      (
        ["ANNOTATION_ID", "TIME_SLOT_REF1", "TIME_SLOT_REF2"],
        ["CVE_REF", "LANG_REF", "EXT_REF", "SVG_REF"],
      )
    "REF_ANNOTATION" =>
      (
        ["ANNOTATION_ID", "ANNOTATION_REF"],
        ["CVE_REF", "LANG_REF", "EXT_REF", "PREVIOUS_ANNOTATION"],
      )
    "LOCALE" => (["LANGUAGE_CODE"], ["COUNTRY_CODE", "VARIANT"])
    "LANGUAGE" => (["LANG_ID"], ["LANG_LABEL", "LANG_DEF"])
    "CV_RESOURCE" => ([], ["VERSION", "AUTHOR", "DATE"])
    "CONTROLLED_VOCABULARY" => (["CV_ID"], ["EXT_REF"])
    "CV_ENTRY_ML" => (["CVE_ID"], ["EXT_REF"])
    "DESCRIPTION" => (["LANG_REF"], [])
    "CVE_VALUE" => (["LANG_REF"], ["DESCRIPTION"])
    "LEXICON_REF" =>
      (
        ["LEX_REF_ID", "LEXICON_ID", "LEXICON_NAME", "NAME", "TYPE", "URL"],
        ["DATCAT_ID", "DATCAT_NAME"],
      )
    "EXTERNAL_REF" => (["EXT_REF_ID", "TYPE", "VALUE"], [])
    "REF_LINK_SET" =>
      (["LINK_SET_ID"], ["LINK_SET_NAME", "LANG_REF", "EXT_REF", "CV_REF"])
    "CROSS_REF_LINK" | "GROUP_REF_LINK" => {
      let common = [
        "REF_TYPE", "REF_LINK_NAME", "LANG_REF", "EXT_REF", "CVE_REF",
      ]
      if tag == "GROUP_REF_LINK" {
        (["REF_LINK_ID", "REFS"], common)
      } else {
        common.push("DIRECTIONALITY")
        (["REF_LINK_ID", "REF1", "REF2"], common)
      }
    }
    "ANNOTATION_DOCUMENT" => (["VERSION", "DATE", "AUTHOR"], ["FORMAT"])
    "HEADER" => ([], ["TIME_UNITS", "MEDIA_FILE"])
    "LICENSE" => ([], ["LICENSE_URL"])
    "PROPERTY" => ([], ["NAME"])
    "MEDIA_DESCRIPTOR" =>
      (
        ["MEDIA_URL", "MIME_TYPE"],
        ["TIME_ORIGIN", "RELATIVE_MEDIA_URL", "EXTRACTED_FROM"],
      )
    "LINKED_FILE_DESCRIPTOR" =>
      (
        ["LINK_URL", "MIME_TYPE"],
        ["TIME_ORIGIN", "RELATIVE_LINK_URL", "ASSOCIATED_WITH"],
      )
    _ => raise Unsupported("element outside EAF 3.0: \{tag}")
  }
}

///|
fn instance_type(tag : String) -> String {
  match tag {
    "ALIGNABLE_ANNOTATION" => "alignableType"
    "ANNOTATION" => "annotationType"
    "ANNOTATION_VALUE" => "xsd:string"
    "CONSTRAINT" => "constraintType"
    "CONTROLLED_VOCABULARY" => "convocType"
    "CROSS_REF_LINK" => "crossLinkType"
    "CVE_VALUE" => "cveValueType"
    "CV_ENTRY_ML" => "cventryType"
    "DESCRIPTION" => "descMultiLangType"
    "EXTERNAL_REF" => "extRefType"
    "GROUP_REF_LINK" => "groupLinkType"
    "HEADER" => "headType"
    "LANGUAGE" => "langType"
    "LEXICON_REF" => "lexRefType"
    "LICENSE" => "licenseType"
    "LINGUISTIC_TYPE" => "lingType"
    "LOCALE" => "localeType"
    "PROPERTY" => "propType"
    "REF_ANNOTATION" => "refAnnoType"
    "REF_LINK_SET" => "refLinksType"
    "TIER" => "tierType"
    "TIME_ORDER" => "timeType"
    _ => ""
  }
}

///|
fn check_content(node : Element) -> Unit raise EafError {
  let children = node.children
  match node.name {
    "ANNOTATION_VALUE"
    | "CVE_VALUE"
    | "PROPERTY"
    | "DESCRIPTION"
    | "LICENSE"
    | "CROSS_REF_LINK"
    | "GROUP_REF_LINK" => {
      guard children.is_empty() else { raise Invalid("nested element in text") }
      return
    }
    _ => {
      guard xml_space(node.text) else {
        raise Invalid("text in structural EAF element")
      }
    }
  }
  match node.name {
    "ANNOTATION" => {
      guard children.length() == 1 && file_annotation(children[0]) else {
        raise Invalid("expected one annotation")
      }
    }
    "ALIGNABLE_ANNOTATION" | "REF_ANNOTATION" => {
      guard children.length() == 1 && children[0].name == "ANNOTATION_VALUE" else {
        raise Invalid("expected one annotation value")
      }
    }
    "REF_LINK_SET" =>
      for link in children {
        guard link.name == "GROUP_REF_LINK" || link.name == "CROSS_REF_LINK" else {
          raise Invalid("expected a reference link")
        }
      }
    "CV_ENTRY_ML" => {
      guard !children.is_empty() else {
        raise Invalid("empty vocabulary entry")
      }
      ordered_children(children, ["CVE_VALUE"])
    }
    "CONTROLLED_VOCABULARY" =>
      ordered_children(children, ["DESCRIPTION", "CV_ENTRY_ML"])
    "CV_RESOURCE" => {
      guard children.any(fn(child) { child.name == "CONTROLLED_VOCABULARY" }) else {
        raise Invalid("resource without vocabulary")
      }
      ordered_children(children, [
        "LANGUAGE", "CONTROLLED_VOCABULARY", "EXTERNAL_REF",
      ])
    }
    "TIER" => ordered_children(children, ["ANNOTATION"])
    "TIME_ORDER" => ordered_children(children, ["TIME_SLOT"])
    "HEADER" =>
      ordered_children(children, [
        "MEDIA_DESCRIPTOR", "LINKED_FILE_DESCRIPTOR", "PROPERTY",
      ])
    "ANNOTATION_DOCUMENT" => {
      for unique in ["HEADER", "TIME_ORDER"] {
        guard children.filter(fn(child) { child.name == unique }).length() == 1 else {
          raise Invalid("expected exactly one \{unique}")
        }
      }
      ordered_children(children, [
        "LICENSE", "HEADER", "TIME_ORDER", "TIER", "LINGUISTIC_TYPE", "LOCALE", "LANGUAGE",
        "CONSTRAINT", "CONTROLLED_VOCABULARY", "LEXICON_REF", "REF_LINK_SET", "EXTERNAL_REF",
      ])
    }
    _ => {
      guard children.is_empty() && node.text.is_empty() else {
        raise Invalid("content in empty element \{node.name}")
      }
    }
  }
}

///|
fn ordered_children(
  children : Array[Element],
  order : Array[String],
) -> Unit raise EafError {
  let mut phase = 0
  for child in children {
    while phase < order.length() && order[phase] != child.name {
      phase += 1
    }
    guard phase < order.length() else {
      raise Invalid("misplaced \{child.name}")
    }
  }
}
