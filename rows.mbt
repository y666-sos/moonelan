///|
/// One annotation with resolved time, hierarchy path and sibling position.
#derive(Debug, Eq)
pub(all) struct CorpusRow {
  tier : String
  participant : String
  id : String
  parent : String?
  root : String
  path : Array[String]
  span : Span
  sibling_index : Int32
  value : String
}

///|
pub extend CorpusRow with @debug.Debug::{to_repr}

///|
pub extend CorpusRow with Eq::{equal, not_equal}

///|
/// Produce topological tier rows, then parent groups and semantic sibling order.
/// Symbolic subdivisions sharing a time interval remain separate ordered rows.
pub fn corpus_rows(d : Document) -> Array[CorpusRow] raise EafError {
  default_limits().corpus_rows(d)
}

///|
/// `corpus_rows` with explicit limits for this operation and all nested checks.
pub fn Limits::corpus_rows(
  limits : Limits,
  d : Document,
) -> Array[CorpusRow] raise EafError {
  limits
  .corpus_records(d)
  .map(r => {
    let (start, end) = match (r.timing.start_ms, r.timing.end_ms) {
      (Some(start), Some(end)) => (start, end)
      _ =>
        raise Invalid("corpus_rows requires aligned times; use corpus_records")
    }
    CorpusRow::{
      tier: r.tier,
      participant: r.participant,
      id: r.id,
      parent: r.parent,
      root: r.root,
      path: r.path.copy(),
      span: { start, end, },
      sibling_index: r.sibling_index,
      value: r.value,
    }
  })
}

///|
/// A dataset record can retain real unaligned boundaries without guessing times.
#derive(Debug, Eq)
pub(all) struct CorpusRecord {
  tier : String
  participant : String
  id : String
  parent : String?
  root : String
  path : Array[String]
  timing : Timing
  cv_entry : String?
  sibling_index : Int32
  value : String
}

///|
pub extend CorpusRecord with @debug.Debug::{to_repr}

///|
pub extend CorpusRecord with Eq::{equal, not_equal}

///|
/// Share the same semantic sibling order between queries and exports.
/// Only exports need to subdivide the aligned tier into temporal parents.
fn ordered_groups(
  t : Tier,
  c : Constraint,
  spans : Map[String, Span],
  positions : Map[String, Int32],
  parents : Map[String, String],
) -> Array[Array[Annotation]] raise EafError {
  let result : Array[Array[Annotation]] = []
  let groups : Map[String, Array[Annotation]] = Map([])
  let group_order : Array[String] = []
  let ordered = if is_time_alignable(c) {
    let aligned = t.annotations.copy()
    aligned.sort_by(fn(a, b) {
      let sa = spans.get(annotation_id(a)).unwrap()
      let sb = spans.get(annotation_id(b)).unwrap()
      sa.start.compare(sb.start)
    })
    aligned
  } else {
    t.annotations
  }
  for a in ordered {
    let group = match a {
      Reference(_, target, _, _) => target
      Aligned(id, _, _, _) => parents.get(id).unwrap_or("")
    }
    match groups.get(group) {
      Some(xs) => xs.push(a)
      None => {
        group_order.push(group)
        groups[group] = [a]
      }
    }
  }
  // A symbolic parent and its siblings can have identical spans. Inherit
  // the already resolved parent order, never a child ID or storage order.
  if group_order.length() > 1 {
    group_order.sort_by(fn(a, b) {
      positions.get(a).unwrap().compare(positions.get(b).unwrap())
    })
  }
  for group in group_order {
    let siblings = groups.get(group).unwrap()
    let siblings = if is_time_alignable(c) {
      siblings
    } else {
      sibling_chain(siblings, c == SymbolicAssociation)
    }
    result.push(siblings)
  }
  result
}

///|
pub fn corpus_records(d : Document) -> Array[CorpusRecord] raise EafError {
  default_limits().corpus_records(d)
}

///|
/// `corpus_records` with explicit limits for this operation and all nested checks.
pub fn Limits::corpus_records(
  limits : Limits,
  d : Document,
) -> Array[CorpusRecord] raise EafError {
  let ix = validated_graph(d, limits)
  let spans = structural_spans(d, ix)
  let parents = annotation_parents(d, ix)
  let paths : Map[String, Array[String]] = Map([])
  let positions : Map[String, Int32] = Map([])
  let result : Array[CorpusRecord] = []
  for ti in ix.order {
    let t = d.tiers[ti]
    let c = ix.types.get(t.linguistic_type).unwrap()
    for siblings in ordered_groups(t, c, spans, positions, parents) {
      for index, a in siblings {
        let id = annotation_id(a)
        let parent = parents.get(id)
        let path = match parent {
          None => []
          Some(p) => paths.get(p).unwrap().copy()
        }
        path.push(id)
        paths[id] = path
        positions[id] = result.length()
        result.push({
          tier: t.id,
          participant: t.participant,
          id,
          parent,
          root: path[0],
          path: path.copy(),
          timing: timing_from_index(d, ix, id),
          cv_entry: attr(
            object_attrs(d.extensions.annotation_attributes, id),
            "CVE_REF",
          ),
          sibling_index: index,
          value: annotation_value(a),
        })
      }
    }
  }
  result
}

///|
/// Select resolved rows in one half-open time window, including symbolic labels.
pub fn rows_between(
  d : Document,
  start : Int64,
  end : Int64,
) -> Array[CorpusRow] raise EafError {
  default_limits().rows_between(d, start, end)
}

///|
/// `rows_between` with explicit limits for this operation and all nested checks.
pub fn Limits::rows_between(
  limits : Limits,
  d : Document,
  start : Int64,
  end : Int64,
) -> Array[CorpusRow] raise EafError {
  guard start >= 0 && end > start else {
    raise Invalid("invalid row time window")
  }
  limits
  .corpus_rows(d)
  .filter(fn(r) { r.span.start < end && start < r.span.end })
}
