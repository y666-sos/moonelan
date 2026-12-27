///|
fn annotation_parents(
  d : Document,
  ix : GraphIndex,
) -> Map[String, String] raise EafError {
  let result = temporal_parents(d, ix, structural_spans(d, ix))
  for t in d.tiers {
    for a in t.annotations {
      if a is Reference(id, target, _, _) {
        result[id] = target
      }
    }
  }
  result
}

///|
/// Remove unused times/types without renumbering surviving identities.
pub fn compact(d : Document) -> Document raise EafError {
  default_limits().compact(d)
}

///|
/// `compact` with explicit limits for this operation and all nested checks.
pub fn Limits::compact(
  limits : Limits,
  d : Document,
) -> Document raise EafError {
  compact_graph(d, prune_types=true, limits~)
}

///|
/// An unaligned boundary between equal anchors is tied to them even when
/// neither anchor is referenced directly. Removing either one can turn an
/// intact subdivision into a gap. Account for the implicit range endpoints too.
fn retain_tied_anchors(
  slots : Array[TimeSlot],
  keep : Map[String, Bool],
) -> Unit {
  let mut left = -1
  let mut lower = 0L
  let mut pending = false
  for i, slot in slots {
    match slot.milliseconds {
      None => if keep.contains(slot.id) { pending = true }
      Some(upper) => {
        if pending && lower == upper {
          if left >= 0 {
            keep[slots[left].id] = true
          }
          keep[slot.id] = true
        }
        pending = false
        left = i
        lower = upper
      }
    }
  }
  if pending && lower == 4294967295L {
    keep[slots[left].id] = true
  }
}

///|
fn compact_graph(
  d : Document,
  prune_types~ : Bool,
  limits~ : Limits,
) -> Document raise EafError {
  validate(d, limits~)
  let times : Map[String, Bool] = Map([])
  let types : Map[String, Bool] = Map([])
  for t in d.tiers {
    if prune_types {
      types[t.linguistic_type] = true
    }
    for a in t.annotations {
      if a is Aligned(_, lo, hi, _) {
        times[lo] = true
        times[hi] = true
      }
    }
  }
  retain_tied_anchors(d.times, times)
  let result = snapshot(d)
  let trimmed = {
    ..result,
    times: result.times.filter(fn(s) { times.contains(s.id) }),
    types: result.types.filter(fn(t) { !prune_types || types.contains(t.id) }),
    extensions: {
      ..result.extensions,
      type_attributes: result.extensions.type_attributes.filter(fn(x) {
        !prune_types || types.contains(x.id)
      }),
    },
  }
  validate(trimmed, limits~)
  trimmed
}

///|
/// Delete an annotation; cascade optionally removes all temporal/symbolic descendants.
/// Surviving symbolic successors reconnect to the nearest surviving predecessor.
/// A partial Time_Subdivision removal fails atomically instead of leaving a gap.
/// Reclaim unused times, not type declarations: no tier was removed.
pub fn remove_annotation(
  d : Document,
  id : String,
  cascade~ : Bool = false,
) -> Document raise EafError {
  default_limits().remove_annotation(d, id, cascade~)
}

///|
/// `remove_annotation` with explicit limits for this operation and all nested checks.
pub fn Limits::remove_annotation(
  limits : Limits,
  d : Document,
  id : String,
  cascade~ : Bool = false,
) -> Document raise EafError {
  let ix = validated_graph(d, limits)
  guard ix.annotations.contains(id) else { raise Invalid("unknown annotation") }
  let parents = annotation_parents(d, ix)
  let removed : Map[String, Bool] = Map([(id, true)])
  for ti in ix.order {
    for a in d.tiers[ti].annotations {
      if parents.get(annotation_id(a)) is Some(p) {
        if removed.contains(p) {
          guard cascade else {
            raise Invalid("annotation has dependent children")
          }
          removed[annotation_id(a)] = true
        }
      }
    }
  }
  let result = snapshot(d)
  for ti, t in result.tiers {
    let kept = t.annotations.filter(fn(a) {
      !removed.contains(annotation_id(a))
    })
    for ai, a in kept {
      if a is Reference(aid, target, previous, v) {
        let mut p = previous
        while p is Some(pid) && removed.contains(pid) {
          let (pti, pai) = ix.annotations.get(pid).unwrap()
          p = match d.tiers[pti].annotations[pai] {
            Reference(_, _, prev, _) => prev
            _ => None
          }
        }
        kept[ai] = Reference(aid, target, p, v)
      }
    }
    result.tiers[ti] = { ..t, annotations: kept, }
  }
  compact_graph(prune_extension_owners(result), prune_types=false, limits~)
}

///|
/// Delete a tier and its complete dependent tier subtree.
pub fn remove_tier(d : Document, tier : String) -> Document raise EafError {
  default_limits().remove_tier(d, tier)
}

///|
/// `remove_tier` with explicit limits for this operation and all nested checks.
pub fn Limits::remove_tier(
  limits : Limits,
  d : Document,
  tier : String,
) -> Document raise EafError {
  let ix = validated_graph(d, limits)
  guard ix.tiers.contains(tier) else { raise Invalid("unknown tier") }
  let removed : Map[String, Bool] = Map([(tier, true)])
  for ti in ix.order {
    let t = d.tiers[ti]
    if t.parent is Some(p) {
      if removed.contains(p) {
        removed[t.id] = true
      }
    }
  }
  let result = snapshot(d)
  limits.compact(
    prune_extension_owners({
      ..result,
      tiers: result.tiers.filter(fn(t) { !removed.contains(t.id) }),
    }),
  )
}
