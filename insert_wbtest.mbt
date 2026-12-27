///|
test "batch replacement is atomic when temporal coverage would be broken" {
  let d = subdivided_document()
  try
    replace_annotations(d, "words", [Aligned("w1", "ts0", "tsm", "bad")])
  catch {
    _ => ()
  } noraise {
    _ => fail("incomplete subdivision")
  }
  assert_eq(d, subdivided_document())
}

///|
test "symbolic insertion repairs successor and rejects foreign predecessors" {
  let d = sample_document()
  let d = add_tier(
    d,
    {
      id: "morph",
      linguistic_type: "morphemes",
      parent: Some("speech"),
      participant: "",
      annotator: "",
      annotations: [],
    },
    SymbolicSubdivision,
  )
  let d = insert_reference(d, "morph", "m2", "a1", "second")
  let d = insert_reference(d, "morph", "m1", "a1", "first")
  let d = insert_reference(d, "morph", "m3", "a1", "third", after=Some("m2"))
  assert_eq(children(d, "morph", "a1").map(annotation_id), ["m1", "m2", "m3"])
  try insert_reference(d, "morph", "m4", "a1", "bad", after=Some("a2")) catch {
    _ => ()
  } noraise {
    _ => fail("foreign sibling")
  }
}

///|
test "inserting interior slots agrees with explicit TIME_ORDER before and after unalignment" {
  let src = sample_document()
  let unset : TimeSlot = { id: "ts1", milliseconds: None, }
  let open = retime(src, [unset])
  let tier = subdivided_document().tiers[2]
  for d in [src, open] {
    for ms in [Some(500L), None] {
      let mid : TimeSlot = { id: "tsm", milliseconds: ms, }
      let explicit = { ..d, times: [d.times[0], mid, d.times[1]], }
      let expected = add_tier(explicit, tier, TimeSubdivision)
      let actual = add_tier(d, tier, TimeSubdivision, times=[mid])
      assert_eq(actual, expected)
      assert_eq(parent_annotation(actual, "w2"), Some("a1"))
      let blank = add_tier(d, { ..tier, annotations: [], }, TimeSubdivision)
      assert_eq(
        replace_annotations(blank, "words", tier.annotations, times=[mid]),
        expected,
      )
      let partial = retime(actual, [unset])
      assert_eq(annotation_timing(partial, "w2"), {
        start_ms: ms,
        end_ms: None,
      })
      assert_eq(retime(partial, [d.times[1]]), actual)
      assert_eq(corpus_records(parse(write(partial))), corpus_records(partial))
    }
  }
  let unsorted = subdivided_document()
  let result = retime(unsorted, [unset])
  assert_eq(result.times.map(t => t.id), ["ts0", "tsm", "ts1"])
  assert_eq(unsorted, subdivided_document())
  assert_eq(src, sample_document())
}

///|
test "a 400 ms split survives clearing the end before or after a tier edit" {
  let src = sample_document()
  let words = subdivided_document().tiers[2]
  let mid : TimeSlot = { id: "tsm", milliseconds: Some(400L), }
  let unset = { ..src.times[1], milliseconds: None, }
  for base in [src, retime(src, [unset])] {
    let whole = add_tier(
      base,
      { ..words, annotations: [Aligned("whole", "ts0", "ts1", "你好")], },
      TimeSubdivision,
    )
    for
      split in [
        add_tier(base, words, TimeSubdivision, times=[mid]),
        replace_annotations(whole, "words", words.annotations.rev(), times=[mid]),
      ] {
      assert_eq(split.times, [src.times[0], mid, base.times[1]])
      let open = parse(write(retime(split, [unset])))
      let rows = corpus_records(open).filter(r => r.tier == "words")
      assert_eq(rows.map(r => r.id), ["w1", "w2"])
      assert_eq(rows[0].timing, { start_ms: Some(0L), end_ms: Some(400L), })
      assert_eq(rows[1].timing, { start_ms: Some(400L), end_ms: None, })
      assert_eq(annotation_timing(open, "a2").end_ms, None)
      let restored = retime(open, [src.times[1]])
      assert_eq(resolve(restored, "w2"), { start: 400L, end: 1000L, })
      assert_eq(
        annotations_between(restored, "words", 400, 401).map(annotation_id),
        ["w2"],
      )
    }
    assert_eq(whole.tiers[2].annotations, [
      Aligned("whole", "ts0", "ts1", "你好"),
    ])
  }
  assert_eq(src, sample_document())
}

///|
test "new slots between unaligned boundaries preserve the old order and reject impossible edits" {
  let d = retime(sample_document(), [
    { id: "ts0", milliseconds: None, },
    { id: "ts1", milliseconds: None, },
  ])
  let tier = {
    ..subdivided_document().tiers[2],
    annotations: [
      Aligned("w3", "n", "ts1", ""),
      Aligned("w1", "ts0", "m", ""),
      Aligned("w2", "m", "n", ""),
    ],
  }
  let m : TimeSlot = { id: "m", milliseconds: None, }
  let n : TimeSlot = { id: "n", milliseconds: Some(2L), }
  let lim = default_limits()
  for input in [[n, m], [m, n]] {
    let result = lim.add_tier(d, tier, TimeSubdivision, times=input)
    assert_eq(result.times, [d.times[0], m, n, d.times[1]])
    assert_eq(children(result, "words", "a1").map(annotation_id), [
      "w1", "w2", "w3",
    ])
    let filled = lim.retime(result, [
      { id: "ts0", milliseconds: Some(0L), },
      { id: "m", milliseconds: Some(1L), },
      { id: "ts1", milliseconds: Some(3L), },
    ])
    assert_eq(resolve(filled, "w2"), { start: 1, end: 2, })
  }
  let inner = { ..tier, annotations: [Aligned("in", "m", "n", "")], }
  let ins = add_tier(d, inner, IncludedIn, times=[n, m])
  assert_eq(parent_annotation(ins, "in"), Some("a1"))
  let via = { ..inner, parent: Some("gloss"), }
  let symbolic = add_tier(d, via, IncludedIn, times=[n, m])
  assert_eq(parent_annotation(symbolic, "in"), Some("a2"))
  assert_eq(symbolic.times, ins.times)
  let separated = {
    ..inner,
    annotations: [Aligned("a", "j", "k", ""), Aligned("b", "l", "m", "")],
  }
  let parts : Array[TimeSlot] = ["j", "k", "l", "m"].map(id => {
    id,
    milliseconds: None,
  })
  let two = add_tier(d, separated, IncludedIn, times=parts)
  assert_eq(two.times.map(t => t.id), ["ts0", "j", "k", "l", "m", "ts1"])
  assert_eq(children(two, "words", "a1").map(annotation_id), ["a", "b"])
  for
    input in [
      [m, { ..n, milliseconds: Some(1L), }],
      [m, m],
      [n],
      [n, { ..m, milliseconds: Some(5L), }],
    ] {
    try lim.add_tier(d, tier, TimeSubdivision, times=input) catch {
      Invalid(_) => ()
      other => raise other
    } noraise {
      _ => fail("invalid insertion accepted")
    }
  }
  let backwards = {
    ..tier,
    annotations: [Aligned("w1", "ts1", "m", ""), Aligned("w2", "m", "ts0", "")],
  }
  try add_tier(d, backwards, TimeSubdivision, times=[m]) catch {
    Invalid(_) => ()
    other => raise other
  } noraise {
    _ => fail("old slot order changed")
  }
  assert_eq(d.times.map(s => s.id), ["ts0", "ts1"])
  assert_eq(d.times.map(s => s.milliseconds), [None, None])
}

///|
test "new partial slots respect each containing parent, anchored siblings and ties" {
  let root = {
    ..sample_document().tiers[0],
    annotations: [Aligned("p2", "s1", "s2", ""), Aligned("p1", "s0", "s1", "")],
  }
  let a : TimeSlot = { id: "s0", milliseconds: Some(0L), }
  let b : TimeSlot = { id: "s1", milliseconds: Some(10L), }
  let c : TimeSlot = { id: "s2", milliseconds: Some(20L), }
  let m : TimeSlot = { id: "m", milliseconds: None, }
  let sub = {
    ..subdivided_document().tiers[2],
    annotations: [Aligned("last", "m", "s2", "")],
  }
  for
    base in [
      [a, b, c],
      [a, { ..b, milliseconds: None, }, c],
      [a, b, { ..c, milliseconds: None, }],
    ] {
    let doc = add_tier(empty_document(), root, Independent, times=base)
    let expected = add_tier(
      { ..doc, times: [base[0], base[1], m, base[2]], },
      sub,
      IncludedIn,
    )
    let blank = add_tier(doc, { ..sub, annotations: [], }, IncludedIn)
    let actual = add_tier(doc, sub, IncludedIn, times=[m])
    assert_eq(actual, expected)
    assert_eq(
      replace_annotations(blank, "words", sub.annotations, times=[m]),
      expected,
    )
    assert_eq(parent_annotation(actual, "last"), Some("p2"))
    assert_eq(parent_annotation(parse(write(actual)), "last"), Some("p2"))
    let front = {
      ..sub,
      annotations: [
        Aligned("first", "s0", "m", ""),
        Aligned("tail", "s1", "s2", ""),
      ],
    }
    let first = add_tier(doc, front, IncludedIn, times=[m])
    assert_eq(first.times, [base[0], m, base[1], base[2]])
    assert_eq(parent_annotation(first, "first"), Some("p1"))
    let mid : TimeSlot = { id: "mid", milliseconds: Some(15L), }
    let separated = {
      ..sub,
      annotations: sub.annotations + [Aligned("head", "s1", "mid", "")],
    }
    let both = add_tier(doc, separated, IncludedIn, times=[m, mid])
    assert_eq(both.times, [base[0], base[1], mid, m, base[2]])
    assert_eq(doc.times, base)
  }
  let tie = { ..b, id: "tie", }
  let doc = add_tier(empty_document(), root, Independent, times=[a, tie, b, c])
  let left = { ..sub, annotations: [Aligned("x", "m", "tie", "")], }
  assert_eq(
    parent_annotation(add_tier(doc, left, IncludedIn, times=[m]), "x"),
    Some("p1"),
  )
  let alt = { ..sub, annotations: [Aligned("x", "m", "anchor", "")], }
  let result = add_tier(doc, alt, IncludedIn, times=[
    m,
    { id: "anchor", milliseconds: Some(19L), },
  ])
  assert_eq(parent_annotation(result, "x"), Some("p2"))
}

///|
test "place unanchored spans in actual gaps instead of overlapping anchored siblings" {
  let a : TimeSlot = { id: "ts0", milliseconds: Some(0L), }
  let b : TimeSlot = { id: "b", milliseconds: Some(5L), }
  let c : TimeSlot = { id: "ts1", milliseconds: Some(10L), }
  let l : TimeSlot = { id: "l", milliseconds: None, }
  let r : TimeSlot = { id: "r", milliseconds: None, }
  let middle = Aligned("free", "l", "r", "")
  let occupied = Aligned("left", "ts0", "b", "")
  let tier = {
    ..subdivided_document().tiers[2],
    annotations: [occupied, middle],
  }
  for end in [c, { ..c, milliseconds: None, }] {
    let d = { ..sample_document(), times: [a, b, end], }
    let expected = add_tier(
      { ..d, times: [a, b, l, r, end], },
      tier,
      IncludedIn,
    )
    let blank = add_tier(d, { ..tier, annotations: [], }, IncludedIn)
    for extra in [[l, r], [r, l]] {
      let actual = add_tier(d, tier, IncludedIn, times=extra)
      assert_eq(actual, expected)
      assert_eq(
        replace_annotations(blank, "words", tier.annotations, times=extra),
        expected,
      )
      assert_eq(parent_annotation(parse(write(actual)), "free"), Some("a1"))
    }
    assert_eq(d.times, [a, b, end])
  }
  let e = { id: "e", milliseconds: Some(6L), }
  let full = {
    ..tier,
    annotations: tier.annotations + [Aligned("right", "e", "ts1", "")],
  }
  let base = { ..sample_document(), times: [a, b, e, c], }
  let one = add_tier(base, full, IncludedIn, times=[l, r])
  assert_eq(one.times, [a, b, l, r, e, c])
  let k = { ..l, id: "k", }
  let two = {
    ..full,
    annotations: [
      occupied,
      Aligned("first", "l", "k", ""),
      Aligned("last", "k", "r", ""),
      Aligned("right", "e", "ts1", ""),
    ],
  }
  try add_tier(base, two, IncludedIn, times=[l, k, r]) catch {
    Invalid(_) => ()
    other => raise other
  } noraise {
    _ => fail("two positive spans in a one millisecond gap")
  }
  let wide = { ..base, times: [a, b, { ..e, milliseconds: Some(7L), }, c], }
  let split = add_tier(wide, two, IncludedIn, times=[k, r, l])
  assert_eq(split.times.map(t => t.id), ["ts0", "b", "l", "k", "r", "e", "ts1"])
  assert_eq(base.times, [a, b, e, c])
}

///|
test "floating chains can skip a small gap or revisit an earlier placement" {
  for
    (before, after, costs) in [
      (1, 2, [2, 1]),
      (6, 4, [4, 3, 3]),
      (4, 6, [3, 4, 3]),
      (5, 7, [4, 3, 2, 3]),
    ] {
    let stop = before + 1
    let d = {
      ..sample_document(),
      times: [
        { id: "ts0", milliseconds: Some(0L), },
        { id: "b", milliseconds: Some(before.to_int64()), },
        { id: "e", milliseconds: Some(stop.to_int64()), },
        { id: "ts1", milliseconds: Some((stop + after).to_int64()), },
      ],
    }
    let extra : Array[TimeSlot] = []
    let anns = [Aligned("fixed", "b", "e", "")]
    for i, cost in costs {
      let prefix = "u" + i.to_string() + "_"
      for j in 0..<=cost {
        let id = prefix + j.to_string()
        if j > 0 {
          anns.push(Aligned("a" + id, extra[extra.length() - 1].id, id, ""))
        }
        extra.push({ id, milliseconds: None, })
      }
    }
    let dep = { ..subdivided_document().tiers[2], annotations: anns, }
    let blank = add_tier(d, { ..dep, annotations: [], }, IncludedIn)
    for batch in [extra, extra.rev()] {
      let actual = add_tier(d, dep, IncludedIn, times=batch)
      assert_eq(actual, replace_annotations(blank, "words", anns, times=batch))
      assert_eq(actual.times.filter(s => s.milliseconds != None), d.times)
      let order = children(actual, "words", "a1").map(annotation_id)
      assert_eq(order[before], "fixed")
      assert_eq(order.length(), before + after + 1)
      assert_eq(parse(write(actual)).times, actual.times)
    }
  }
}

///|
test "floating chains share available time across unaligned dividers" {
  // Legal witness: place the four dividers at 2..3, 8..9, 14..15,
  // 20..21. The five free intervals have lengths 2, 5, 5, 5 and 3.
  let values : Array[Int64?] = [
    Some(0L),
    None,
    None,
    Some(8L),
    Some(9L),
    Some(14L),
    None,
    Some(20L),
    Some(21L),
    Some(24L),
  ]
  let slots : Array[TimeSlot] = Array::makei(values.length(), i => {
    id: if i == 0 {
      "ts0"
    } else if i == 9 {
      "ts1"
    } else {
      "s" + i.to_string()
    },
    milliseconds: values[i],
  })
  let src = { ..sample_document(), times: slots, }
  let anns = Array::makei(4, i => {
    Aligned(
      "fixed" + i.to_string(),
      slots[2 * i + 1].id,
      slots[2 * i + 2].id,
      "",
    )
  })
  let extra : Array[TimeSlot] = []
  for i, c in [3, 2, 5, 1, 5, 1, 1] {
    let prefix = "s" + i.to_string() + "_"
    for k in 0..<=c {
      let id = prefix + k.to_string()
      if k > 0 {
        anns.push(Aligned("p" + id, prefix + (k - 1).to_string(), id, ""))
      }
      extra.push({ id, milliseconds: None, })
    }
  }
  let tier = { ..subdivided_document().tiers[2], annotations: anns.rev(), }
  let actual = add_tier(src, tier, IncludedIn, times=extra)
  let blank = add_tier(src, { ..tier, annotations: [], }, IncludedIn)
  assert_eq(
    replace_annotations(blank, tier.id, tier.annotations, times=extra),
    actual,
  )
  assert_eq(actual.times.filter(t => slots.contains(t)), slots)
  assert_eq(children(parse(write(actual)), "words", "a1").length(), 22)
  assert_eq(src.times, slots)
}

///|
test "splitting a parent respects existing children" {
  let root = {
    ..sample_document().tiers[0],
    annotations: [Aligned("p", "s", "e", "")],
  }
  let sub = {
    ..subdivided_document().tiers[2],
    annotations: [Aligned("c", "s", "m", "")],
  }
  let s : TimeSlot = { id: "s", milliseconds: Some(0L), }
  let m : TimeSlot = { id: "m", milliseconds: Some(2L), }
  let u : TimeSlot = { id: "u", milliseconds: None, }
  let e : TimeSlot = { id: "e", milliseconds: Some(4L), }
  let d = add_tier(
    add_tier(empty_document(), root, Independent, times=[s, m, e]),
    sub,
    IncludedIn,
  )
  let parts : Array[Annotation] = [
    Aligned("p", "s", "u", ""),
    Aligned("p2", "u", "e", ""),
  ]
  let good = replace_annotations({ ..d, times: [s, m, u, e], }, root.id, parts)
  assert_eq(parent_annotation(good, "c"), Some("p"))
  assert_eq(
    parent_annotation(retime(good, [{ ..u, milliseconds: Some(3L), }]), "c"),
    Some("p"),
  )
  let actual = replace_annotations(d, root.id, parts, times=[u])
  assert_eq(actual, good)
  assert_eq(parse(write(actual)).times, good.times)
  assert_eq(d.times, [s, m, e])
}

///|
test "a child can constrain the position of an existing unaligned parent boundary" {
  let root = {
    ..sample_document().tiers[0],
    annotations: [Aligned("p1", "s", "u", ""), Aligned("p2", "u", "e", "")],
  }
  let sub = {
    ..subdivided_document().tiers[2],
    annotations: [Aligned("c", "x", "y", "")],
  }
  let s : TimeSlot = { id: "s", milliseconds: Some(0L), }
  let u : TimeSlot = { id: "u", milliseconds: None, }
  let e : TimeSlot = { id: "e", milliseconds: Some(3L), }
  let x : TimeSlot = { id: "x", milliseconds: Some(0L), }
  let y : TimeSlot = { id: "y", milliseconds: Some(2L), }
  let d = add_tier(empty_document(), root, Independent, times=[s, u, e])
  let good = add_tier({ ..d, times: [s, x, y, u, e], }, sub, IncludedIn)
  assert_eq(parent_annotation(good, "c"), Some("p1"))
  assert_eq(
    parent_annotation(retime(good, [{ ..u, milliseconds: Some(2L), }]), "c"),
    Some("p1"),
  )
  let blank = add_tier(d, { ..sub, annotations: [], }, IncludedIn)
  for batch in [[x, y], [y, x]] {
    let added = add_tier(d, sub, IncludedIn, times=batch)
    assert_eq(added, good)
    assert_eq(
      replace_annotations(blank, sub.id, sub.annotations, times=batch),
      good,
    )
    assert_eq(parent_annotation(parse(write(added)), "c"), Some("p1"))
  }
  assert_eq(d.times, [s, u, e])
}

///|
test "new aligned siblings can precede old unaligned slots" {
  let a : TimeSlot = { id: "ts0", milliseconds: Some(0L), }
  let b : TimeSlot = { id: "ts1", milliseconds: Some(10L), }
  let l : TimeSlot = { id: "l", milliseconds: None, }
  let r : TimeSlot = { id: "r", milliseconds: None, }
  let c : TimeSlot = { id: "c", milliseconds: Some(0L), }
  let e : TimeSlot = { id: "e", milliseconds: Some(5L), }
  let d = { ..sample_document(), times: [a, l, r, b], }
  let tier = {
    ..subdivided_document().tiers[2],
    annotations: [Aligned("fixed", "c", "e", ""), Aligned("old", "l", "r", "")],
  }
  let witness = add_tier({ ..d, times: [a, c, e, l, r, b], }, tier, IncludedIn)
  validate(witness)
  let blank = add_tier(d, { ..tier, annotations: [], }, IncludedIn)
  for batch in [[c, e], [e, c]] {
    let got = add_tier(d, tier, IncludedIn, times=batch)
    assert_eq(got, witness)
    assert_eq(
      replace_annotations(blank, tier.id, tier.annotations, times=batch),
      witness,
    )
    assert_eq(children(parse(write(got)), tier.id, "a1").map(annotation_id), [
      "fixed", "old",
    ])
  }
  assert_eq(d.times, [a, l, r, b])
}

///|
test "repair several parent conflicts or reject the entire batch" {
  let s : TimeSlot = { id: "s", milliseconds: Some(0L), }
  let u : TimeSlot = { id: "u", milliseconds: None, }
  let v = { ..u, id: "v", }
  let e : TimeSlot = { id: "e", milliseconds: Some(10L), }
  // Keep u and v on opposite sides of the interior time 5.
  let pivot : TimeSlot = { id: "pivot", milliseconds: Some(5L), }
  let root = {
    ..sample_document().tiers[0],
    annotations: [
      Aligned("last", "v", "e", ""),
      Aligned("mid", "u", "v", ""),
      Aligned("first", "s", "u", ""),
    ],
  }
  let d = add_tier(empty_document(), root, Independent, times=[
    s, u, pivot, v, e,
  ])
  let a : TimeSlot = { id: "a", milliseconds: Some(3L), }
  let b : TimeSlot = { id: "b", milliseconds: Some(4L), }
  let c : TimeSlot = { id: "c", milliseconds: Some(7L), }
  let f : TimeSlot = { id: "f", milliseconds: Some(8L), }
  let dep = {
    ..subdivided_document().tiers[2],
    annotations: [
      Aligned("z", "f", "e", ""),
      Aligned("x", "s", "a", ""),
      Aligned("y", "b", "c", ""),
    ],
  }
  let blank = add_tier(d, { ..dep, annotations: [], }, IncludedIn)
  for batch in [[a, b, c, f], [f, b, a, c]] {
    let result = add_tier(d, dep, IncludedIn, times=batch)
    assert_eq(result.times, [s, a, u, b, pivot, c, v, f, e])
    assert_eq(
      replace_annotations(blank, dep.id, dep.annotations, times=batch),
      result,
    )
    let reread = parse(write(result))
    assert_eq(parent_annotation(reread, "x"), Some("first"))
    assert_eq(parent_annotation(reread, "y"), Some("mid"))
    assert_eq(parent_annotation(reread, "z"), Some("last"))
  }
  let impossible = [
    Aligned("x", "s", "a", ""),
    Aligned("y", "a", "c", ""),
    Aligned("z", "c", "e", ""),
  ]
  try replace_annotations(blank, dep.id, impossible, times=[a, c]) catch {
    Invalid(_) => ()
    other => raise other
  } noraise {
    _ =>
      fail(
        "two unaligned parent boundaries cannot be inferred equal to separate slots",
      )
  }
  assert_eq(blank.times, [s, u, pivot, v, e])
  assert_eq(blank.tiers[1].annotations, [])
}

///|
test "an occupied chain spanning several parents cannot spend the preceding gap" {
  let s : TimeSlot = { id: "s", milliseconds: Some(0L), }
  let u : TimeSlot = { id: "u", milliseconds: None, }
  let v : TimeSlot = { id: "v", milliseconds: Some(2L), }
  let m = { ..u, id: "m", }
  let n : TimeSlot = { id: "n", milliseconds: Some(4L), }
  let e : TimeSlot = { id: "e", milliseconds: Some(5L), }
  let x = { ..u, id: "x", }
  let y = { ..u, id: "y", }
  let root = {
    ..sample_document().tiers[0],
    annotations: [
      Aligned("p", "s", "m", ""),
      Aligned("q", "m", "n", ""),
      Aligned("r", "n", "e", ""),
    ],
  }
  let dep = {
    ..subdivided_document().tiers[2],
    annotations: [
      Aligned("a", "s", "u", ""),
      Aligned("b", "x", "y", ""),
      Aligned("c", "v", "m", ""),
      Aligned("d", "m", "n", ""),
      Aligned("f", "n", "e", ""),
    ],
  }
  let base = add_tier(empty_document(), root, Independent, times=[
    s, u, v, m, n, e,
  ])
  let expected = add_tier(
    { ..base, times: [s, u, x, y, v, m, n, e], },
    dep,
    IncludedIn,
  )
  let blank = add_tier(base, { ..dep, annotations: [], }, IncludedIn)
  for batch in [[x, y], [y, x]] {
    let result = add_tier(base, dep, IncludedIn, times=batch)
    assert_eq(result, expected)
    assert_eq(
      replace_annotations(blank, dep.id, dep.annotations, times=batch),
      expected,
    )
    assert_eq(parent_annotation(parse(write(result)), "b"), Some("p"))
  }
  assert_eq(base.times, [s, u, v, m, n, e])
}

///|
test "subdivision seams can use proven equal boundaries without assigning times" {
  let s : TimeSlot = { id: "ts0", milliseconds: Some(0L), }
  let e : TimeSlot = { id: "ts1", milliseconds: Some(4294967295L), }
  let l : TimeSlot = { id: "l", milliseconds: None, }
  let r = { ..l, id: "r", }
  let a : TimeSlot = { id: "a", milliseconds: Some(100L), }
  let b = { ..a, id: "b", }
  let m = { ..l, id: "m", }
  let child = subdivided_document().tiers[2]
  let cases : Array[
    (Array[TimeSlot], Array[TimeSlot], Array[TimeSlot], Array[Annotation]),
  ] = [
    ([s, e], [l], [l, s, e], [Aligned("z", "l", "ts1", "")]),
    ([s, e], [l, r], [l, s, e, r], [Aligned("z", "l", "r", "")]),
    (
      [s, a, b, e],
      [m],
      [s, a, m, b, e],
      [Aligned("z", "ts0", "m", ""), Aligned("w", "b", "ts1", "")],
    ),
    (
      [s, a, m, e],
      [b],
      [s, a, m, b, e],
      [Aligned("z", "ts0", "m", ""), Aligned("w", "a", "ts1", "")],
    ),
    (
      [s, a, b, e],
      [l, m, r],
      [l, s, a, m, b, e, r],
      [Aligned("z", "l", "m", ""), Aligned("w", "b", "r", "")],
    ),
  ]
  for (before, batch, after, annotations) in cases {
    let base = { ..sample_document(), times: before, }
    let tier = { ..child, annotations, }
    let blank = add_tier(base, { ..tier, annotations: [], }, TimeSubdivision)
    let witness = add_tier({ ..base, times: after, }, tier, TimeSubdivision)
    for extra in [batch, batch.rev()] {
      let got = add_tier(base, tier, TimeSubdivision, times=extra)
      assert_eq(got, witness)
      assert_eq(
        replace_annotations(blank, tier.id, annotations, times=extra),
        witness,
      )
      let recovered = parse(write(got))
      assert_eq(recovered.times, after)
      assert_eq(parent_annotation(recovered, "z"), Some("a1"))
    }
    assert_eq(blank.times, before)
  }
  let no_tie = { ..sample_document(), times: [s, a, e], }
  let tier = {
    ..child,
    annotations: [Aligned("z", "ts0", "m", ""), Aligned("w", "a", "ts1", "")],
  }
  try add_tier(no_tie, tier, TimeSubdivision, times=[m]) catch {
    Invalid(_) => ()
    other => raise other
  } noraise {
    _ => fail("one interior anchor does not establish an equal boundary")
  }
}

///|
test "several distinct subdivision ties must be solved in one edit" {
  let ms : Array[Int64?] = [
    None,
    Some(0L),
    Some(10L),
    None,
    Some(10L),
    Some(20L),
    None,
    Some(20L),
    None,
    Some(40L),
    None,
    Some(40L),
    Some(4294967295L),
  ]
  let slots : Array[TimeSlot] = Array::makei(ms.length(), i => {
    id: "s" + i.to_string(),
    milliseconds: ms[i],
  })
  let old = [1, 2, 5, 7, 10, 11, 12].map(i => slots[i])
  let extra = [9, 8, 6, 4, 3, 0].map(i => slots[i])
  let root = {
    ..sample_document().tiers[0],
    annotations: [Aligned("p", "s1", "s12", "")],
  }
  let base = add_tier(empty_document(), root, Independent, times=old)
  let tier = {
    ..subdivided_document().tiers[2],
    annotations: [
      Aligned("e", "s10", "s12", ""),
      Aligned("c", "s6", "s8", ""),
      Aligned("d", "s8", "s9", ""),
      Aligned("a", "s0", "s2", ""),
      Aligned("b", "s3", "s5", ""),
    ],
  }
  let witness = add_tier({ ..base, times: slots, }, tier, TimeSubdivision)
  for batch in [extra, extra.rev()] {
    let got = add_tier(base, tier, TimeSubdivision, times=batch)
    assert_eq(got, witness)
    let restored = parse(write(got))
    assert_eq(children(restored, tier.id, "p").map(annotation_id), [
      "a", "b", "c", "d", "e",
    ])
    assert_eq(restored.times, slots)
  }
  assert_eq(base.times, old)
}

///|
test "adjacent parents with separate equal slot IDs admit a shared unaligned child seam" {
  let s : TimeSlot = { id: "s", milliseconds: Some(0L), }
  let u : TimeSlot = { id: "u", milliseconds: Some(2000L), }
  let v = { ..u, id: "v", }
  let e : TimeSlot = { id: "e", milliseconds: Some(3000L), }
  let c : TimeSlot = { id: "c", milliseconds: None, }
  let root = {
    ..sample_document().tiers[0],
    annotations: [Aligned("p", "s", "u", ""), Aligned("q", "v", "e", "")],
  }
  let sub = {
    ..subdivided_document().tiers[2],
    annotations: [Aligned("x", "s", "c", ""), Aligned("z", "c", "e", "")],
  }
  for kind in [IncludedIn, TimeSubdivision] {
    for (l, r) in [(u, v), (v, u)] {
      let d = add_tier(empty_document(), root, Independent, times=[s, l, r, e])
      let blank = add_tier(d, { ..sub, annotations: [], }, kind)
      let witness = add_tier({ ..d, times: [s, l, c, r, e], }, sub, kind)
      let a = add_tier(d, sub, kind, times=[c])
      assert_eq(a, witness)
      assert_eq(
        replace_annotations(blank, sub.id, sub.annotations, times=[c]),
        witness,
      )
      let doc = parse(write(a))
      assert_eq(parent_annotation(doc, "x"), Some("p"))
      assert_eq(parent_annotation(doc, "z"), Some("q"))
      let aligned = retime(doc, [{ ..c, milliseconds: Some(2000L), }])
      assert_eq(annotations_between(aligned, sub.id, 2000L, 3000L), [
        sub.annotations[1],
      ])
      assert_eq(d.times, [s, l, r, e])
      assert_eq(blank.tiers[1].annotations, [])
    }
    let gap = { ..v, milliseconds: Some(2001L), }
    let d = add_tier(empty_document(), root, Independent, times=[s, u, gap, e])
    let blank = add_tier(d, { ..sub, annotations: [], }, kind)
    for replace in [false, true] {
      try {
        if replace {
          replace_annotations(blank, sub.id, sub.annotations, times=[c])
        } else {
          add_tier(d, sub, kind, times=[c])
        }
      } catch {
        Invalid(_) => ()
        other => raise other
      } noraise {
        _ => fail("a real gap cannot be bridged by a shared endpoint")
      }
    }
    assert_eq(blank.times, [s, u, gap, e])
  }
}

///|
test "floating chains cross distinct equal anchors in every small fully packed layout" {
  // Each of N positive spans has to occupy exactly 1 ms in an N ms
  // envelope. The cumulative parent lengths uniquely determine membership.
  for count in 2..<5 {
    for mask in 0..<(1 << (count * 2)) {
      let parents = { ..sample_document().tiers[0], annotations: [], }
      let sub = { ..subdivided_document().tiers[2], annotations: [], }
      let anchors : Array[TimeSlot] = []
      let batch : Array[TimeSlot] = [{ id: "a0", milliseconds: None, }]
      let expected : Array[String] = []
      for i in 0..<count {
        let len = 1 + ((mask >> (2 * i)) & 3)
        let n = expected.length()
        let a = "s" + i.to_string()
        let b = "e" + i.to_string()
        anchors.push({ id: a, milliseconds: Some(n.to_int64()), })
        anchors.push({ id: b, milliseconds: Some((n + len).to_int64()), })
        let p = "p" + i.to_string()
        parents.annotations.push(Aligned(p, a, b, ""))
        for j in n..<(n + len) {
          let id = "a" + (j + 1).to_string()
          sub.annotations.push(
            Aligned("z" + j.to_string(), batch[j].id, id, ""),
          )
          batch.push({ id, milliseconds: None, })
          expected.push(p)
        }
      }
      let d = add_tier(empty_document(), parents, Independent, times=anchors)
      let blank = add_tier(d, { ..sub, annotations: [], }, IncludedIn)
      let a = add_tier(d, sub, IncludedIn, times=batch)
      let b = replace_annotations(
        blank,
        sub.id,
        sub.annotations,
        times=batch.rev(),
      )
      for result in [a, b] {
        assert_eq(result.times.filter(t => t.milliseconds != None), anchors)
        assert_eq(result.times.filter(t => t.milliseconds == None), batch)
        let ix = validated_graph(result, default_limits())
        let assigned = annotation_parents(result, ix)
        for i, p in expected {
          assert_eq(assigned.get("z" + i.to_string()), Some(p))
        }
      }
      assert_eq(d.times, anchors)
      assert_eq(blank.tiers[1].annotations, [])
    }
  }
}

///|
test "new anchors can prove equality of existing reversed sibling endpoints" {
  let root = {
    ..sample_document().tiers[0],
    annotations: [Aligned("p", "s", "e", "")],
  }
  let sub = {
    ..subdivided_document().tiers[2],
    annotations: [Aligned("x", "s", "v", ""), Aligned("y", "u", "e", "")],
  }
  let old : Array[TimeSlot] = [
    { id: "s", milliseconds: Some(0L), },
    { id: "u", milliseconds: None, },
    { id: "v", milliseconds: None, },
    { id: "e", milliseconds: Some(4L), },
  ]
  let anchors : Array[TimeSlot] = [
    { id: "a", milliseconds: Some(2L), },
    { id: "b", milliseconds: Some(2L), },
  ]
  let d = add_tier(empty_document(), root, Independent, times=old)
  for
    ans in [
      add_tier(d, sub, IncludedIn, times=anchors),
      replace_annotations(d, root.id, sub.annotations, times=anchors.rev()),
    ] {
    validate(ans)
    assert_eq(ans.times.filter(t => old.contains(t)), old)
    assert_eq(ans.times.map(s => s.milliseconds), [
      Some(0L),
      Some(2L),
      None,
      None,
      Some(2L),
      Some(4L),
    ])
    assert_eq(parse(write(ans)).times, ans.times)
  }
  try add_tier(d, sub, IncludedIn, times=[anchors[0]]) catch {
    Invalid(_) => ()
    other => raise other
  } noraise {
    _ => fail("one unpaired anchor cannot tie both old endpoints")
  }
  assert_eq(d.times, old)
}

///|
test "a gap before a chain and new equality witnesses do not remove legal placements" {
  // Remove every subset of the non-parent slots from each known-valid
  // order. Re-inserting them in either direction must still be possible.
  let cases : Array[
    (
      Array[Int32],
      Array[(Int32, Int32)],
      Array[(Int32, Int32)],
      Array[String],
      Bool,
    ),
  ] = [
    (
      [0, 1, 10, -1, -1, 12, -1, 12, -1, -1, 14],
      [(0, 1), (2, 5), (7, 10)],
      [(3, 4), (4, 6), (6, 8), (8, 9)],
      ["p1", "p1", "p2", "p2"],
      false,
    ),
    (
      [0, -1, 2, -1, 2, -1, 4, -1, 4, -1, 6],
      [(0, 2), (2, 6), (6, 10)],
      [(0, 1), (1, 3), (3, 5), (5, 7), (7, 9), (9, 10)],
      ["p0", "p0", "p1", "p1", "p2", "p2"],
      true,
    ),
  ]
  for (ms, ps, cs, expected, full) in cases {
    let slots : Array[TimeSlot] = Array::makei(ms.length(), i => {
      id: "t" + i.to_string(),
      milliseconds: if ms[i] < 0 {
        None
      } else {
        Some(ms[i].to_int64())
      },
    })
    let root = { ..sample_document().tiers[0], annotations: [], }
    let sub = { ..subdivided_document().tiers[2], annotations: [], }
    let mandatory = Array::make(slots.length(), false)
    for i, (l, r) in ps {
      mandatory[l] = true
      mandatory[r] = true
      root.annotations.push(
        Aligned("p" + i.to_string(), slots[l].id, slots[r].id, ""),
      )
    }
    for i, (l, r) in cs {
      sub.annotations.push(
        Aligned("x" + i.to_string(), slots[l].id, slots[r].id, ""),
      )
    }
    let base = add_tier(empty_document(), root, Independent, times=slots)
    for
      kind in (if full { [IncludedIn, TimeSubdivision] } else { [IncludedIn] }) {
      let witness = add_tier(base, sub, kind)
      for bits in 0..<(1 << mandatory.filter(x => !x).length()) {
        let old = []
        let extra = []
        let mut n = 0
        for i, s in slots {
          if mandatory[i] {
            old.push(s)
            continue
          }
          if (bits & (1 << n)) != 0 {
            old.push(s)
          } else {
            extra.push(s)
          }
          n += 1
        }
        let d = { ..base, times: old, }
        let blank = add_tier(d, { ..sub, annotations: [], }, kind)
        for
          result in [
            add_tier(d, sub, kind, times=extra),
            replace_annotations(
              blank,
              sub.id,
              sub.annotations.rev(),
              times=extra.rev(),
            ),
          ] {
          let assigned = annotation_parents(
            result,
            validated_graph(result, default_limits()),
          )
          for i, p in expected {
            assert_eq(assigned.get("x" + i.to_string()), Some(p))
          }
          assert_eq(result.times.filter(s => old.contains(s)), old)
          assert_eq(result.times.length(), witness.times.length())
          for s in slots {
            assert_true(result.times.contains(s))
          }
        }
        assert_eq(d.times, old)
        assert_eq(blank.tiers[1].annotations, [])
      }
    }
  }
}

///|
test "a replacement can move several parent seams around retained child endpoints within budget" {
  // Indices refer to this legal witness order. Some equal anchors arrive
  // with the edit, while all child slots must keep their relative order.
  let ms = [
    0, -1, -1, 0, -1, -1, 4, -1, -1, 4, 5, -1, 5, -1, -1, 17, -1, -1, 17, -1, 37,
    -1, -1, 37, 38, -1, -1, 38, 40, 41, 41, -1, 41, 51, -1, -1, 51,
  ]
  let slots : Array[TimeSlot] = Array::makei(ms.length(), i => {
    id: "t" + i.to_string(),
    milliseconds: if ms[i] < 0 {
      None
    } else {
      Some(ms[i].to_int64())
    },
  })
  let old = [
    0, 4, 5, 6, 10, 11, 13, 14, 16, 19, 21, 22, 23, 24, 26, 28, 30, 31, 32, 35, 36,
  ].map(i => slots[i])
  let incoming = [1, 2, 17, 34, 12, 8, 27, 7, 29, 33, 25, 18, 20, 9, 3, 15].map(i => {
      slots[i]
    },
  )
  let root = {
    ..sample_document().tiers[0],
    annotations: [Aligned("all", "t0", "t36", "")],
  }
  let sub = { ..subdivided_document().tiers[2], annotations: [], }
  let children = [
    (5, 6),
    (13, 14),
    (4, 5),
    (0, 4),
    (11, 13),
    (19, 22),
    (14, 16),
    (30, 35),
    (26, 28),
    (16, 19),
  ]
  for i, (l, r) in children {
    sub.annotations.push(
      Aligned("x" + i.to_string(), slots[l].id, slots[r].id, ""),
    )
  }
  let parents = [(31, 33), (26, 28), (17, 20), (10, 16), (1, 8)]
  let ann : Array[Annotation] = []
  for i, (l, r) in parents {
    ann.push(Aligned("p" + i.to_string(), slots[l].id, slots[r].id, ""))
  }
  let d = add_tier(
    add_tier(empty_document(), root, Independent, times=old),
    sub,
    IncludedIn,
  )
  let witness = replace_annotations({ ..d, times: slots, }, root.id, ann)
  let got = replace_annotations(d, root.id, ann, times=incoming)
  for doc in [witness, parse(write(got))] {
    let ix = validated_graph(doc, default_limits())
    let by_parent = annotation_parents(doc, ix)
    for i, p in [4, 3, 4, 4, 3, 2, 3, 0, 1, 2] {
      assert_eq(by_parent.get("x" + i.to_string()), Some("p" + p.to_string()))
    }
    assert_eq(doc.times.filter(s => old.contains(s)), old)
    assert_eq(doc.times.length(), slots.length())
    for s in slots {
      assert_true(doc.times.contains(s))
    }
  }
  assert_eq(d.times, old)
}
