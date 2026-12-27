///|
#derive(Debug, Eq)
pub(all) struct Span {
  start : Int64
  end : Int64
}

///|
pub extend Span with @debug.Debug::{to_repr}

///|
pub extend Span with Eq::{equal, not_equal}

///|
fn resolved_spans(
  d : Document,
  ix : GraphIndex,
) -> Map[String, Span] raise EafError {
  let spans : Map[String, Span] = Map([])
  for i in ix.order {
    for a in d.tiers[i].annotations {
      let s = match a {
        Aligned(_, lo, hi, _) =>
          Span::{ start: exact_time(ix, lo), end: exact_time(ix, hi), }
        Reference(_, target, _, _) =>
          match spans.get(target) {
            Some(s) => s
            None => raise Invalid("unresolvable annotation referent")
          }
      }
      spans[annotation_id(a)] = s
    }
  }
  spans
}

///|
/// Resolve arbitrarily many symbolic levels without recursion.
pub fn resolve(d : Document, id : String) -> Span raise EafError {
  default_limits().resolve(d, id)
}

///|
/// `resolve` with explicit limits for this operation and all nested checks.
pub fn Limits::resolve(
  limits : Limits,
  d : Document,
  id : String,
) -> Span raise EafError {
  let ix = graph_index(d, limits)
  exact_span(d, ix, id)
}

///|
fn exact_span(
  d : Document,
  ix : GraphIndex,
  id : String,
) -> Span raise EafError {
  let timing = timing_from_index(d, ix, id)
  match (timing.start_ms, timing.end_ms) {
    (Some(start), Some(end)) => { start, end, }
    _ => raise Invalid("time is unaligned; use annotation_timing")
  }
}

///|
/// Return the reference path starting at an annotation, ending at an alignable anchor.
pub fn reference_path(
  d : Document,
  id : String,
) -> Array[String] raise EafError {
  default_limits().reference_path(d, id)
}

///|
/// `reference_path` with explicit limits for this operation and all nested checks.
pub fn Limits::reference_path(
  limits : Limits,
  d : Document,
  id : String,
) -> Array[String] raise EafError {
  let ix = graph_index(d, limits)
  let path : Array[String] = []
  let mut cursor = id
  while true {
    let (ti, ai) = match ix.annotations.get(cursor) {
      Some(pair) => pair
      None => raise Invalid("unknown annotation")
    }
    path.push(cursor)
    match d.tiers[ti].annotations[ai] {
      Aligned(_, _, _, _) => break
      Reference(_, target, _, _) => cursor = target
    }
  }
  path
}

///|
/// Half-open temporal overlap. References share their anchor's interval.
pub fn annotations_between(
  d : Document,
  tier : String,
  start : Int64,
  end : Int64,
) -> Array[Annotation] raise EafError {
  default_limits().annotations_between(d, tier, start, end)
}

///|
/// `annotations_between` with explicit limits for this operation and all nested checks.
pub fn Limits::annotations_between(
  limits : Limits,
  d : Document,
  tier : String,
  start : Int64,
  end : Int64,
) -> Array[Annotation] raise EafError {
  guard start >= 0 && end > start else {
    raise Invalid("invalid query interval")
  }
  let ix = graph_index(d, limits)
  let i = match ix.tiers.get(tier) {
    Some(i) => i
    None => raise Invalid("unknown tier")
  }
  // Walk only the symbolic path to its anchor tier. Structural coordinates
  // suffice for ordering; only actual query results need exact milliseconds.
  let path = [i]
  let mut anchor = i
  while !is_time_alignable(
          ix.types.get(d.tiers[anchor].linguistic_type).unwrap(),
        ) {
    anchor = ix.tiers.get(d.tiers[anchor].parent.unwrap()).unwrap()
    path.push(anchor)
  }
  let spans = structural_spans(d, ix)
  let positions : Map[String, Int32] = Map([])
  let result = []
  while path.pop() is Some(ti) {
    let t = d.tiers[ti]
    let c = ix.types.get(t.linguistic_type).unwrap()
    let mut pos = 0
    for group in ordered_groups(t, c, spans, positions, Map([])) {
      for a in group {
        if ti == i {
          let s = exact_span(d, ix, annotation_id(a))
          if s.start < end && start < s.end {
            result.push(a)
          }
        } else {
          positions[annotation_id(a)] = pos
          pos += 1
        }
      }
    }
  }
  result
}

///|
/// Ordered ancestors do not include the tier itself.
pub fn tier_ancestors(
  d : Document,
  tier : String,
) -> Array[String] raise EafError {
  default_limits().tier_ancestors(d, tier)
}

///|
/// `tier_ancestors` with explicit limits for this operation and all nested checks.
pub fn Limits::tier_ancestors(
  limits : Limits,
  d : Document,
  tier : String,
) -> Array[String] raise EafError {
  let ix = graph_index(d, limits)
  let result : Array[String] = []
  let mut cursor = tier
  while true {
    let i = match ix.tiers.get(cursor) {
      Some(i) => i
      None => raise Invalid("unknown tier")
    }
    match d.tiers[i].parent {
      None => break
      Some(p) => {
        result.push(p)
        cursor = p
      }
    }
  }
  result
}
