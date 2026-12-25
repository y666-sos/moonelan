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
  let ix = graph_index(d, default_limits())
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
  let ix = graph_index(d, default_limits())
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
  guard start >= 0 && end > start else {
    raise Invalid("invalid query interval")
  }
  let ix = graph_index(d, default_limits())
  let i = match ix.tiers.get(tier) {
    Some(i) => i
    None => raise Invalid("unknown tier")
  }
  // A draft on another tier must not block this tier's exact query.
  let result = []
  for a in d.tiers[i].annotations {
    let s = exact_span(d, ix, annotation_id(a))
    if s.start < end && start < s.end {
      result.push(a)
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
  let ix = graph_index(d, default_limits())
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
