///|
test "EAF writer roundtrips references metadata and XML-sensitive Unicode" {
  let d = sample_document()
  let d = {
    ..d,
    author: "甲 & 乙\"",
    properties: [("x", "<A> & \r\n中文")],
    media: [
      {
        url: "file:///clip.wav",
        relative_url: "./clip.wav",
        mime_type: "audio/x-wav",
        time_origin: 0,
      },
    ],
  }
  let text = write(d)
  let parsed = parse(text)
  assert_eq({ ..parsed, extensions: d.extensions, }, d)
  // This graph uses exactly one stereotype. Unrelated declarations would
  // occupy otherwise available XML IDs on the next edit.
  assert_eq(parsed.extensions.elements, [
    element("CONSTRAINT", [
      ("STEREOTYPE", "Symbolic_Association"),
      ("DESCRIPTION", "Symbolic_Association"),
    ]),
  ])
  assert_eq(write(parse(text)), text)
  let all = snapshot(d)
  all.types.push({ id: "part", constraint: TimeSubdivision, })
  all.types.push({ id: "span", constraint: IncludedIn, })
  all.types.push({ id: "gloss", constraint: SymbolicSubdivision, })
  let text = write(all)
  let parsed = parse(text)
  assert_eq({ ..parsed, extensions: all.extensions, }, all)
  assert_true(
    parsed.extensions.elements.filter(fn(e) { e.name == "CONSTRAINT" }).length() ==
    4,
  )
  assert_eq(write(parse(text)), text)
}
