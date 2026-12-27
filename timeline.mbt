///|
/// Explicit annotation boundaries. None is an unaligned boundary, never zero.
#derive(Debug, Eq)
pub(all) struct Timing {
  start_ms : Int64?
  end_ms : Int64?
}

///|
pub extend Timing with @debug.Debug::{to_repr}

///|
pub extend Timing with Eq::{equal, not_equal}

///|
fn exact_time(ix : GraphIndex, slot : String) -> Int64 raise EafError {
  match ix.times.get(slot).unwrap() {
    Some(ms) => ms
    None =>
      raise Invalid(
        "time is unaligned; use annotation_timing or corpus_records",
      )
  }
}

///|
/// References inherit both optional boundaries of their alignable ancestor.
pub fn annotation_timing(d : Document, id : String) -> Timing raise EafError {
  default_limits().annotation_timing(d, id)
}

///|
/// `annotation_timing` with explicit limits for this operation and all nested checks.
pub fn Limits::annotation_timing(
  limits : Limits,
  d : Document,
  id : String,
) -> Timing raise EafError {
  let ix = graph_index(d, limits)
  timing_from_index(d, ix, id)
}

///|
fn timing_from_index(
  d : Document,
  ix : GraphIndex,
  id : String,
) -> Timing raise EafError {
  let mut current = id
  while true {
    let (ti, ai) = match ix.annotations.get(current) {
      Some(pair) => pair
      None => raise Invalid("unknown annotation")
    }
    match d.tiers[ti].annotations[ai] {
      Aligned(_, lo, hi, _) =>
        return {
          start_ms: ix.times.get(lo).unwrap(),
          end_ms: ix.times.get(hi).unwrap(),
        }
      Reference(_, parent, _, _) => current = parent
    }
  } nobreak {
    raise Invalid("missing timing")
  }
}

///|
/// TIME_ORDER imposes nondecreasing integer times; each aligned annotation
/// additionally requires at least one millisecond from its start to its end.
/// Compute the earliest feasible bounds in slot order, without filling slots
/// or using these provisional values to decide structural equivalence.
fn check_partial_timeline(d : Document) -> Unit raise EafError {
  let starts : Map[String, Array[String]] = Map([])
  for tier in d.tiers {
    for a in tier.annotations {
      if a is Aligned(_, lo, hi, _) {
        match starts.get(hi) {
          Some(ids) => ids.push(lo)
          None => starts[hi] = [lo]
        }
      }
    }
  }
  check_slot_bounds(d.times, starts)
}

///|
fn check_slot_bounds(
  slots : Array[TimeSlot],
  starts : Map[String, Array[String]],
) -> Unit raise EafError {
  let bounds : Map[String, Int64] = Map([])
  let mut earliest = 0L
  for slot in slots {
    if starts.get(slot.id) is Some(ids) {
      for lo in ids {
        guard bounds.get(lo) is Some(start) else {
          raise Invalid("nonpositive slot-order span")
        }
        if start + 1L > earliest {
          earliest = start + 1L
        }
      }
    }
    if slot.milliseconds is Some(ms) {
      guard ms >= earliest else {
        raise Invalid("no feasible time before anchor " + slot.id)
      }
      earliest = ms
    } else if earliest > 4294967295L {
      raise Invalid("unaligned span exceeds TIME_VALUE range")
    }
    bounds[slot.id] = earliest
  }
}

///|
fn slot_coordinates(slots : Array[TimeSlot]) -> Map[String, Int64] {
  let coordinates : Map[String, Int64] = Map([])
  // Equal anchors force every intervening slot to the same coordinate.
  // Each intervening slot is visited at most once across all tied runs.
  let mut last_known = -1
  let mut last_ms = 0L
  let mut rank = 0L
  for i, s in slots {
    if s.milliseconds is Some(ms) {
      if ms == last_ms {
        for j = last_known + 1; j < i; j = j + 1 {
          coordinates[slots[j].id] = rank
        }
      } else {
        rank = i.to_int64()
      }
      last_ms = ms
      last_known = i
      coordinates[s.id] = rank
    } else {
      coordinates[s.id] = if last_ms == 4294967295L {
        rank
      } else {
        i.to_int64()
      }
    }
  }
  coordinates
}

///|
/// Coordinates for containment and subdivision checks, not inferred milliseconds.
/// With missing values TIME_ORDER supplies ordering; known equal times coincide.
fn structural_spans(
  d : Document,
  ix : GraphIndex,
) -> Map[String, Span] raise EafError {
  if !d.times.any(fn(s) { s.milliseconds == None }) {
    return resolved_spans(d, ix)
  }
  check_partial_timeline(d)
  let coordinates = slot_coordinates(d.times)
  let spans : Map[String, Span] = Map([])
  for ti in ix.order {
    for a in d.tiers[ti].annotations {
      let s = match a {
        Aligned(_, lo, hi, _) =>
          {
            start: coordinates.get(lo).unwrap(),
            end: coordinates.get(hi).unwrap(),
          }
        Reference(_, target, _, _) => spans.get(target).unwrap()
      }
      guard s.end > s.start else {
        raise Invalid("nonpositive slot-order span")
      }
      spans[annotation_id(a)] = s
    }
  }
  spans
}
