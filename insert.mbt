///|
/// Replace a tier's annotations as one transaction, including subdivision groups.
/// Extra time slots are added before validation; identifiers must remain unique.
pub fn replace_annotations(
  d : Document,
  tier : String,
  annotations : Array[Annotation],
  times~ : Array[TimeSlot] = [],
) -> Document raise EafError {
  default_limits().replace_annotations(d, tier, annotations, times~)
}

///|
/// `replace_annotations` with explicit limits for this operation and all nested checks.
pub fn Limits::replace_annotations(
  limits : Limits,
  d : Document,
  tier : String,
  annotations : Array[Annotation],
  times~ : Array[TimeSlot] = [],
) -> Document raise EafError {
  let ix = validated_graph(d, limits)
  let ti = match ix.tiers.get(tier) {
    Some(i) => i
    None => raise Invalid("unknown tier")
  }
  let result = snapshot(d)
  for s in times {
    result.times.push(s)
  }
  result.tiers[ti] = { ..result.tiers[ti], annotations: annotations.copy(), }
  let result = detach_changed_external_values(d, result, ix, ti)
  let result = prune_extension_owners(result)
  finish_insertion(result, ti, times.length(), limits)
}

///|
/// Add a new dependent or root tier and its linguistic type atomically.
/// Existing type names may be reused only with exactly the same constraint.
pub fn add_tier(
  d : Document,
  tier : Tier,
  constraint : Constraint,
  times~ : Array[TimeSlot] = [],
) -> Document raise EafError {
  default_limits().add_tier(d, tier, constraint, times~)
}

///|
/// `add_tier` with explicit limits for this operation and all nested checks.
pub fn Limits::add_tier(
  limits : Limits,
  d : Document,
  tier : Tier,
  constraint : Constraint,
  times~ : Array[TimeSlot] = [],
) -> Document raise EafError {
  validate(d, limits~)
  let result = snapshot(d)
  let existing = result.types.filter(fn(t) { t.id == tier.linguistic_type })
  if existing.is_empty() {
    result.types.push({ id: tier.linguistic_type, constraint, })
  } else {
    guard existing[0].constraint == constraint else {
      raise Invalid("linguistic type constraint conflict")
    }
  }
  result.tiers.push({ ..tier, annotations: tier.annotations.copy(), })
  for s in times {
    result.times.push(s)
  }
  finish_insertion(result, result.tiers.length() - 1, times.length(), limits)
}

///|
/// Insert one symbolic child immediately after a sibling (None means head).
/// The former successor is rewired, so an insertion never forks a valid chain.
pub fn insert_reference(
  d : Document,
  tier : String,
  id : String,
  parent : String,
  value : String,
  after~ : String? = None,
) -> Document raise EafError {
  default_limits().insert_reference(d, tier, id, parent, value, after~)
}

///|
/// `insert_reference` with explicit limits for this operation and all nested checks.
pub fn Limits::insert_reference(
  limits : Limits,
  d : Document,
  tier : String,
  id : String,
  parent : String,
  value : String,
  after~ : String? = None,
) -> Document raise EafError {
  let ix = validated_graph(d, limits)
  let ti = match ix.tiers.get(tier) {
    Some(i) => i
    None => raise Invalid("unknown tier")
  }
  let c = ix.types.get(d.tiers[ti].linguistic_type).unwrap()
  guard c == SymbolicAssociation || c == SymbolicSubdivision else {
    raise Invalid("insert_reference requires symbolic tier")
  }
  let siblings = limits.children(d, tier, parent)
  match after {
    Some(p) => {
      guard siblings.any(fn(a) { annotation_id(a) == p }) else {
        raise Invalid("predecessor is not a sibling")
      }
    }
    None => ()
  }
  let result = snapshot(d)
  for i, a in result.tiers[ti].annotations {
    if a is Reference(aid, target, previous, v) {
      if target == parent && previous == after {
        result.tiers[ti].annotations[i] = Reference(aid, target, Some(id), v)
      }
    }
  }
  result.tiers[ti].annotations.push(Reference(id, parent, after, value))
  validate(result, limits~)
  result
}

///|
/// Fully aligned files can store slots in any order. When a boundary is
/// cleared, use its *previous* time to position it. Ties keep input order.
fn chronological(slots : Array[TimeSlot]) -> Array[TimeSlot] {
  let order = Array::makei(slots.length(), i => i)
  order.sort_by(fn(i, j) {
    let by_time = slots[i].milliseconds
      .unwrap()
      .compare(slots[j].milliseconds.unwrap())
    if by_time == 0 {
      i.compare(j)
    } else {
      by_time
    }
  })
  order.map(i => slots[i])
}

///|
/// Keep an already valid partial ordering. If appending fails, merge new
/// boundaries into the established order using span and containment edges.
/// All IDs and slot references are checked before graph traversal.
fn finish_insertion(
  d : Document,
  ti : Int32,
  added : Int32,
  limits : Limits,
) -> Document raise EafError {
  if added == 0 {
    validate(d, limits~)
    return d
  }
  let ix = graph_index(d, limits)
  ignore(symbolic_groups(d, ix))
  if !d.times.any(s => s.milliseconds == None) {
    ignore(temporal_parents(d, ix, structural_spans(d, ix)))
    return { ..d, times: chronological(d.times), }
  }
  try temporal_parents(d, ix, structural_spans(d, ix)) catch {
    Invalid(_) => ()
    other => raise other
  } noraise {
    _ => return d
  }
  let old = d.times.length() - added
  let original = d.times[:old].to_owned()
  let slots = if original.any(s => s.milliseconds == None) {
    d.times
  } else {
    chronological(original) + d.times[old:].to_owned()
  }
  let n = slots.length()
  let index : Map[String, Int32] = Map([])
  for i, s in slots {
    index[s.id] = i
  }
  let (constraints, intervals, parents) = insertion_edges(
    d, ti, ix, slots, old, index,
  )
  // Prefer the supplied order for unrelated unaligned spans. Some callers
  // provide an unordered batch of boundaries; only drop the new-order edges
  // if preserving them fails. Both attempts retain every old-order edge.
  let mut pending : (Array[Int32], Array[Int64], Array[Int64])? = None
  let conflicts : Array[OrderConflict] = []
  fn merge(
    keep_batch : Bool,
    extra : Array[(Int32, Int32)],
  ) -> Document raise EafError {
    conflicts.clear()
    let degree = Array::make(n, 0)
    let edges : Array[Array[(Int32, Int64)]] = Array::makei(n, _ => [])
    fn edge(a : Int32, b : Int32, gap : Int64) -> Unit {
      if a == b && gap == 0L {
        return
      }
      edges[a].push((b, gap))
      degree[b] += 1
    }
    // No edit may move an existing unaligned boundary relative to another
    // old slot. A new slot can interleave, but must respect every span.
    for i in 1..<old {
      edge(i - 1, i, 0L)
    }
    if keep_batch {
      for i in (old + 1)..<n {
        edge(i - 1, i, 0L)
      }
    }
    for (a, b) in extra {
      edge(a, b, 0L)
    }
    for (a, b) in constraints {
      edge(a, b, 0L)
    }
    for t in d.tiers {
      for a in t.annotations {
        if a is Aligned(_, lo, hi, _) {
          edge(index.get(lo).unwrap(), index.get(hi).unwrap(), 1L)
        }
      }
    }
    // Earliest possible times are only ordering keys. Never fill a missing
    // value, even when its legal range is a single millisecond.
    let order = []
    let at = slots.map(s => s.milliseconds.unwrap_or(0L))
    for i, count in degree {
      if count == 0 {
        order.push(i)
      }
    }
    let mut cursor = 0
    while cursor < order.length() {
      let i = order[cursor]
      cursor += 1
      for (j, gap) in edges[i] {
        if at[j] < at[i] + gap {
          guard slots[j].milliseconds == None else {
            raise Invalid("no feasible time before anchor " + slots[j].id)
          }
          at[j] = at[i] + gap
        }
        degree[j] -= 1
        if degree[j] == 0 {
          order.push(j)
        }
      }
    }
    guard order.length() == n else { raise Invalid("cyclic time slot order") }
    let sequence = Array::make(n, 0)
    let topology = order.copy()
    for k, i in order {
      sequence[i] = k
    }
    order.sort_by(fn(i, j) {
      if at[i] == at[j] {
        sequence[i].compare(sequence[j])
      } else {
        at[i].compare(at[j])
      }
    })
    let result = { ..d, times: order.map(i => slots[i]), }
    try
      temporal_parents(
        result,
        ix,
        structural_spans(result, ix),
        conflicts=Some(conflicts),
      )
    catch {
      Invalid(reason) => {
        if !keep_batch && extra.is_empty() {
          // A new endpoint may belong to both adjacent parents. Try
          // interleaving it between equal anchors in the earliest schedule.
          if interleave_ties(slots, old, order, at) is Some(times) {
            let tied = { ..d, times, }
            try temporal_parents(tied, ix, structural_spans(tied, ix)) catch {
              Invalid(_) => ()
              other => raise other
            } noraise {
              _ => return tied
            }
          }
          let latest = slots.map(s => s.milliseconds.unwrap_or(4294967295L))
          for i in topology.rev() {
            for (j, gap) in edges[i] {
              if latest[j] - gap < latest[i] {
                latest[i] = latest[j] - gap
              }
            }
          }
          pending = Some((order, at, latest))
        }
        raise Invalid(reason)
      }
      other => raise other
    } noraise {
      _ => ()
    }
    result
  }
  if added > 1 {
    try merge(true, []) catch {
      Invalid(_) => ()
      other => raise other
    } noraise {
      ok => return ok
    }
  }
  merge(false, []) catch {
    Invalid(reason) => {
      if pending is Some((order, at, latest)) {
        let first_conflict = conflicts.copy()
        if added > 1 &&
          free_chain_order(slots, old, intervals, parents, order, at, latest, edges => {
            merge(false, edges)
          })
          is Some(doc) {
          return doc
        }
        // Mixed anchors and children of a replaced tier can
        // require changing the relative order of the dividers themselves.
        if !first_conflict.is_empty() &&
          (
            intervals.any(pair => {
              let (l, r) = pair
              (l < old) != (r < old) ||
              (
                l >= old &&
                (slots[l].milliseconds != None || slots[r].milliseconds != None)
              )
            }) ||
            d.tiers.any(t => t.parent == Some(d.tiers[ti].id))
          ) {
          if resolve_order_conflicts(
              d,
              ix,
              index,
              slots,
              old,
              at,
              latest,
              first_conflict[0],
              conflicts,
              edges => merge(false, edges),
            )
            is Some(doc) {
            return doc
          }
        }
      }
      if boundary_orders(d, ix, slots, old, index, intervals, parents, ti)
        is Some(ok) {
        return ok
      }
      raise Invalid(reason)
    }
    other => raise other
  }
}

///|
/// Move only newly added unknowns. The provisional time is an ordering
/// hint, never evidence of equality: validate the resulting TIME_ORDER.
fn interleave_ties(
  slots : Array[TimeSlot],
  old : Int32,
  order : Array[Int32],
  at : Array[Int64],
) -> Array[TimeSlot]? {
  let times = []
  let mut changed = false
  let mut lo = 0
  while lo < order.length() {
    let ms = at[order[lo]]
    let mut hi = lo
    let mut anchors = 0
    while hi < order.length() && at[order[hi]] == ms {
      if slots[order[hi]].milliseconds != None {
        anchors += 1
      }
      hi += 1
    }
    if anchors > 1 || (anchors == 1 && (ms == 0L || ms == 4294967295L)) {
      let mut cut = lo
      if ms != 0L {
        while slots[order[cut]].milliseconds == None {
          cut += 1
        }
        cut += 1
      }
      for j in lo..<cut {
        let i = order[j]
        if i < old || slots[i].milliseconds != None {
          times.push(slots[i])
        }
      }
      for j in lo..<hi {
        let i = order[j]
        if i >= old && slots[i].milliseconds == None {
          times.push(slots[i])
          changed = true
        }
      }
      for j in cut..<hi {
        let i = order[j]
        if i < old || slots[i].milliseconds != None {
          times.push(slots[i])
        }
      }
    } else {
      for j in lo..<hi {
        times.push(slots[order[j]])
      }
    }
    lo = hi
  }
  if changed {
    Some(times)
  } else {
    None
  }
}

///|
/// A subdivision seam with different slot IDs requires proof of equality.
/// A chain crossing adjacent parents can require the very same proof even
/// for IncludedIn, or when two parents refer to the same boundary ID.
/// A containment edge alone can put an unknown on the wrong side of zero,
/// UINT_MAX, or a pair of equal anchors. Consider only orders preserving all
/// old slots, and never replace a missing value by a provisional timestamp.
fn boundary_orders(
  d : Document,
  ix : GraphIndex,
  slots : Array[TimeSlot],
  old : Int32,
  index : Map[String, Int32],
  intervals : Array[(Int32, Int32)],
  parents : Array[(Int32, Int32)],
  ti : Int32,
) -> Document? raise EafError {
  let required = Array::make(slots.length(), false)
  let mut seam = false
  for t in d.tiers {
    if ix.types.get(t.linguistic_type) != Some(TimeSubdivision) ||
      t.annotations.is_empty() {
      continue
    }
    let starts : Map[Int32, Bool] = Map([])
    let ends : Map[Int32, Bool] = Map([])
    let parent = d.tiers[ix.tiers.get(t.parent.unwrap()).unwrap()]
    for a in parent.annotations {
      let (l, r) = anchor_indices(d, ix, index, a)
      starts[l] = true
      ends[r] = true
    }
    for a in t.annotations {
      let (l, r) = anchor_indices(d, ix, index, a)
      starts[r] = true
      ends[l] = true
    }
    for a in t.annotations {
      let (l, r) = anchor_indices(d, ix, index, a)
      if !starts.contains(l) {
        required[l] = true
        seam = true
      }
      if !ends.contains(r) {
        required[r] = true
        seam = true
      }
    }
  }
  let seen : Map[Int64, Bool] = Map([])
  let mut ties = false
  let batch = []
  for i, s in slots {
    if s.milliseconds is Some(ms) {
      if ms == 0L || ms == 4294967295L || seen.contains(ms) {
        ties = true
      }
      seen[ms] = true
      if i >= old {
        batch.push(i)
      }
    }
  }
  if !ties ||
    (
      !seam &&
      parents.length() < 2 &&
      batch.is_empty() &&
      !d.tiers.any(t => t.parent == Some(d.tiers[ti].id))
    ) {
    return None
  }
  // Insert explicit anchors first, then endpoints that must lie between
  // equal anchors. Other unknowns can be inserted anywhere around them.
  let explicit = batch.length()
  // New explicit slots of the same value have interchangeable positions.
  // Explore only one relative order for each such group, including when
  // they surround an existing unknown slot that needs both witnesses.
  batch.sort_by(fn(a, b) {
    slots[a].milliseconds.unwrap().compare(slots[b].milliseconds.unwrap())
  })
  // Visit chains head first even if the caller reversed both input arrays.
  // This lets each partial prefix rule out placements before branching.
  let next = Array::make(slots.length(), -1)
  let previous = Array::make(slots.length(), -1)
  for (l, r) in intervals {
    if next[l] != -1 || previous[r] != -1 {
      return None
    }
    next[l] = r
    previous[r] = l
  }
  let unused = []
  let floating = []
  for tied in [true, false] {
    for head in 0..<slots.length() {
      if previous[head] != -1 {
        continue
      }
      let mut i = head
      let mut free = true
      while i >= 0 {
        if i < old || slots[i].milliseconds != None || required[i] {
          free = false
          break
        }
        i = next[i]
      }
      i = head
      while i >= 0 {
        if i >= old && required[i] == tied && slots[i].milliseconds == None {
          if next[i] == -1 && previous[i] == -1 {
            unused.push(slots[i])
          } else if free {
            floating.push(i)
          } else {
            batch.push(i)
          }
        }
        i = next[i]
      }
    }
  }
  for i in floating {
    batch.push(i)
  }
  if batch.length() + unused.length() != slots.length() - old {
    return None
  }
  let order = slots[:old].to_owned()
  let choices = Array::make(batch.length(), -1)
  let mut depth = 0
  let mut work = 0L
  while depth >= 0 {
    guard work <= 2000000L + slots.length().to_int64() else {
      raise Budget("too many alternative time slot orders")
    }
    if depth == batch.length() {
      // Unreferenced missing slots neither constrain order nor prove ties.
      let doc = { ..d, times: order + unused, }
      work += 8192L + slots.length().to_int64()
      try temporal_parents(doc, ix, structural_spans(doc, ix)) catch {
        Invalid(_) => ()
        other => raise other
      } noraise {
        _ => return Some(doc)
      }
      depth -= 1
      continue
    }
    let prev = choices[depth]
    if prev >= 0 {
      ignore(order.remove(prev))
    }
    let i = batch[depth]
    let time = slots[i].milliseconds
    let mut j = if prev < 0 && depth > 0 && time != None {
      choices[depth - 1] + 1
    } else {
      prev + 1
    }
    work += order.length().to_int64() +
      1L +
      ix.annotations.length().to_int64() +
      ix.tiers.length().to_int64()
    let mut stop = order.length()
    if time == None {
      // The endpoints of a positive span must be strictly ordered even
      // when one of them belongs to a proven equal-coordinate group.
      let before = previous[i]
      let after = next[i]
      for k, s in order {
        let id = index.get(s.id).unwrap()
        if id == before && j <= k {
          j = k + 1
        }
        if id == after {
          stop = k
        }
      }
    }
    while j <= stop {
      // Within a proven tie all missing slots are interchangeable. Place
      // a required one immediately after its left witness, or before zero.
      if time == None && !required[i] {
        break
      }
      if j > 0 && order[j - 1].milliseconds == None && time == None {
        j += 1
        continue
      }
      let mut left = j
      while left > 0 && order[left - 1].milliseconds == None {
        left -= 1
      }
      let mut right = j
      while right < order.length() && order[right].milliseconds == None {
        right += 1
      }
      let lo = if left == 0 {
        0L
      } else {
        order[left - 1].milliseconds.unwrap()
      }
      let hi = if right == order.length() {
        4294967295L
      } else {
        order[right].milliseconds.unwrap()
      }
      if time is Some(ms) {
        // Adjacent anchors with the same value are interchangeable. Later
        // slots can still be interleaved between them.
        if j < order.length() && order[j].milliseconds == time {
          j += 1
          continue
        }
        if lo <= ms && ms <= hi {
          break
        }
      } else if lo == hi {
        break
      }
      j = right + 1
    }
    if j > stop {
      choices[depth] = -1
      depth -= 1
    } else {
      choices[depth] = j
      order.insert(j, slots[i])
      let fixed = if depth + 1 >= explicit {
        order.length()
      } else if slots[batch[depth + 1]].milliseconds != time {
        j + 1
      } else {
        0
      }
      if !possible_boundaries(
          d,
          order,
          required,
          index,
          slots,
          parents,
          ti,
          fixed,
          ix.types.get(d.tiers[ti].linguistic_type) == Some(TimeSubdivision),
        ) {
        continue
      }
      depth += 1
    }
  }
  None
}

///|
/// Once all explicit times are placed, inserting missing values cannot
/// change equality or relative order among already placed boundaries.
fn possible_boundaries(
  d : Document,
  order : Array[TimeSlot],
  required : Array[Bool],
  index : Map[String, Int32],
  slots : Array[TimeSlot],
  parents : Array[(Int32, Int32)],
  ti : Int32,
  fixed : Int32,
  subdivision : Bool,
) -> Bool {
  let placed : Map[String, Array[String]] = Map([])
  let pos = slot_coordinates(order)
  for t in d.tiers {
    for a in t.annotations {
      if a is Aligned(_, l, r, _) && pos.contains(l) && pos.contains(r) {
        match placed.get(r) {
          Some(ids) => ids.push(l)
          None => placed[r] = [l]
        }
      }
    }
  }
  check_slot_bounds(order, placed) catch {
    _ => return false
  }
  // Explicit anchors are inserted in ascending order. A larger future
  // anchor cannot establish a new tie at or before a completed group.
  if fixed == 0 {
    return true
  }
  let n = order.length()
  let known = Array::make(n, false)
  for s in order {
    if s.milliseconds != None {
      known[pos.get(s.id).unwrap().to_int()] = true
    }
  }
  for s in order[:fixed] {
    if required[index.get(s.id).unwrap()] &&
      !known[pos.get(s.id).unwrap().to_int()] {
      return false
    }
  }
  // Reach[x] is the furthest end of a parent beginning at or before x.
  // This handles shared seams in linear time even for many parent windows.
  let tier = d.tiers[ti]
  let reach = Array::make(n, -1L)
  for (l, r) in parents {
    let i = pos.get(slots[l].id).unwrap().to_int()
    let y = pos.get(slots[r].id).unwrap()
    if reach[i] < y {
      reach[i] = y
    }
  }
  for i in 1..<n {
    if reach[i] < reach[i - 1] {
      reach[i] = reach[i - 1]
    }
  }
  let starts = Array::make(n, false)
  let ends = Array::make(n, false)
  let coverage = Array::make(n, -1L)
  for a in tier.annotations {
    if a is Aligned(_, l, r, _) {
      let left = pos.get(l)
      let right = pos.get(r)
      // Give each undecided endpoint the widest possible range. Even
      // this optimistic union must cover every existing child interval.
      let lo = left.unwrap_or(0L).to_int()
      let hi = if right is Some(y) && y < fixed.to_int64() {
        y
      } else {
        n.to_int64()
      }
      if coverage[lo] < hi {
        coverage[lo] = hi
      }
      if left is Some(x) && x < fixed.to_int64() {
        let i = x.to_int()
        if starts[i] ||
          (
            fixed == n &&
            tier.parent != None &&
            (reach[i] <= x || reach[i] < right.unwrap_or(x))
          ) {
          return false
        }
        starts[i] = true
      }
      if right is Some(y) && y < fixed.to_int64() {
        let j = y.to_int()
        if ends[j] ||
          (fixed == n && tier.parent != None && (j == 0 || reach[j - 1] < y)) {
          return false
        }
        ends[j] = true
      }
    }
  }
  if subdivision && fixed == n {
    // In a subdivision every endpoint must coincide with either the
    // appropriate parent endpoint or the opposite end of another child.
    let opening = ends.copy()
    let closing = starts.copy()
    for (l, r) in parents {
      opening[pos.get(slots[l].id).unwrap().to_int()] = true
      closing[pos.get(slots[r].id).unwrap().to_int()] = true
    }
    let mut need_left = 0
    let mut need_right = 0
    for i in 0..<n {
      if starts[i] && !opening[i] {
        need_right += 1
      }
      if ends[i] && !closing[i] {
        need_left += 1
      }
    }
    for a in tier.annotations {
      if a is Aligned(_, l, r, _) {
        // A future internal divider already has both a start and an
        // end. It cannot also match another child's unmatched endpoint.
        if !pos.contains(l) && required[index.get(l).unwrap()] {
          need_left -= 1
        }
        if !pos.contains(r) && required[index.get(r).unwrap()] {
          need_right -= 1
        }
      }
    }
    if need_left > 0 || need_right > 0 {
      return false
    }
  }
  // No sibling or parent boundary can lie strictly inside a completed
  // sibling span or a child span, even before all other slots are placed.
  for i in 1..<n {
    if coverage[i] < coverage[i - 1] {
      coverage[i] = coverage[i - 1]
    }
  }
  let prefix = Array::make(n + 1, 0)
  for i in 0..<n {
    prefix[i + 1] = prefix[i] + (if starts[i] || ends[i] { 1 } else { 0 })
  }
  for k, t in d.tiers {
    if k != ti && t.parent != Some(tier.id) {
      continue
    }
    for a in t.annotations {
      if a is Aligned(_, l, r, _) &&
        pos.get(l) is Some(x) &&
        pos.get(r) is Some(y) {
        if prefix[y.to_int()] != prefix[x.to_int() + 1] {
          return false
        }
        if k != ti && x < fixed.to_int64() && coverage[x.to_int()] < y {
          return false
        }
      }
    }
  }
  true
}

///|
fn anchor_indices(
  d : Document,
  ix : GraphIndex,
  index : Map[String, Int32],
  a : Annotation,
) -> (Int32, Int32) {
  for cursor = a {
    match cursor {
      Aligned(_, lo, hi, _) =>
        break (index.get(lo).unwrap(), index.get(hi).unwrap())
      Reference(_, target, _, _) => {
        let (pi, ai) = ix.annotations.get(target).unwrap()
        continue d.tiers[pi].annotations[ai]
      }
    }
  }
}

///|
/// The earliest topological order is not unique. Branch only on a concrete
/// conflict: siblings must be disjoint, and a child must fit one parent.
/// Recheck the full document after each choice, including descendant tiers.
fn resolve_order_conflicts(
  d : Document,
  ix : GraphIndex,
  index : Map[String, Int32],
  slots : Array[TimeSlot],
  old : Int32,
  at : Array[Int64],
  latest : Array[Int64],
  first : OrderConflict,
  conflicts : Array[OrderConflict],
  check : (Array[(Int32, Int32)]) -> Document raise EafError,
) -> Document? raise EafError {
  let position = slot_coordinates(slots[:old].to_owned())
  let edges : Array[(Int32, Int32)] = []
  // A frame remembers only the prefix and the next alternative, not copies
  // of the graph or the (potentially large) list of parent candidates.
  let stack = [(first, 0, 0)]
  let mut work = 0L
  while stack.pop() is Some((conflict, start, prefix)) {
    while edges.length() > prefix {
      ignore(edges.pop())
    }
    let count = match conflict {
      Overlap(_, _) => 2
      Outside(_, p) => p.annotations.length()
    }
    for k in start..<count {
      work += 1L
      guard work <= 2000000L + slots.length().to_int64() else {
        raise Budget("too many alternative time slot orders")
      }
      let proposed = match conflict {
        Overlap(a, b) => {
          let (l, r) = anchor_indices(d, ix, index, a)
          let (x, y) = anchor_indices(d, ix, index, b)
          if k == 0 {
            [(r, x)]
          } else {
            [(y, l)]
          }
        }
        Outside(a, p) => {
          let (l, r) = anchor_indices(d, ix, index, a)
          let (x, y) = anchor_indices(d, ix, index, p.annotations[k])
          if at[l] >= latest[y] || at[x] >= latest[r] {
            continue
          }
          [(x, l), (r, y)]
        }
      }
      let mut possible = true
      for (u, v) in proposed {
        if at[u] > latest[v] {
          possible = false
          break
        }
        if u < old && v < old {
          if position.get(slots[u].id).unwrap() >
            position.get(slots[v].id).unwrap() {
            possible = false
            break
          }
        } else if u != v &&
          !(slots[u].milliseconds != None &&
          slots[u].milliseconds == slots[v].milliseconds) &&
          !edges.contains((u, v)) {
          edges.push((u, v))
        }
      }
      if possible && edges.length() > prefix {
        work += 8192L + slots.length().to_int64()
        try check(edges) catch {
          Invalid(_) => ()
          other => raise other
        } noraise {
          doc => return Some(doc)
        }
        if !conflicts.is_empty() {
          stack.push((conflict, k + 1, prefix))
          stack.push((conflicts[0], 0, edges.length()))
          break
        }
      }
      while edges.length() > prefix {
        ignore(edges.pop())
      }
    }
  }
  None
}

///|
/// Derive only ordering constraints. Both an existing slot and an explicit
/// time can disambiguate the parent of an interval with one new boundary.
fn insertion_edges(
  d : Document,
  ti : Int32,
  ix : GraphIndex,
  slots : Array[TimeSlot],
  old : Int32,
  index : Map[String, Int32],
) -> (Array[(Int32, Int32)], Array[(Int32, Int32)], Array[(Int32, Int32)]) {
  let tier = d.tiers[ti]
  let positions = slot_coordinates(slots[:old].to_owned())
  // Containment compares coordinates, not literal array indices. At a
  // seam u == v, using v -> child -> u would contradict the old u -> v
  // order even though u, child, v proves equality without assigning time.
  let first_at = Array::makei(old, i => i)
  let last_at = Array::makei(old, i => i)
  for i in 1..<old {
    if positions.get(slots[i - 1].id) == positions.get(slots[i].id) {
      first_at[i] = first_at[i - 1]
    }
    let j = old - i
    if positions.get(slots[j - 1].id) == positions.get(slots[j].id) {
      last_at[j - 1] = last_at[j]
    }
  }
  fn key(i : Int32, by_time : Bool) -> Int64? {
    if by_time {
      slots[i].milliseconds
    } else {
      positions.get(slots[i].id)
    }
  }
  fn possible(i : Int32, j : Int32, strict : Bool) -> Bool {
    for by_time in [false, true] {
      if key(i, by_time) is Some(a) && key(j, by_time) is Some(b) {
        return a < b || (!strict && a == b)
      }
    }
    true
  }
  let parents : Array[(Int32, Int32)] = []
  if tier.parent is Some(id) {
    for a in d.tiers[ix.tiers.get(id).unwrap()].annotations {
      parents.push(anchor_indices(d, ix, index, a))
    }
  }
  let result = []
  let intervals = []
  for a in tier.annotations {
    if a is Aligned(_, lo, hi, _) {
      let l = index.get(lo).unwrap()
      let r = index.get(hi).unwrap()
      intervals.push((l, r))
      if l < old && r < old {
        continue
      }
      let mut first = old
      let mut last = -1
      // Use the envelope of all possible parents, never an arbitrary
      // first match. The final graph validation checks actual containment.
      for (start, end) in parents {
        if possible(start, l, false) &&
          possible(r, end, false) &&
          possible(l, end, true) &&
          possible(start, r, true) {
          if start < first {
            first = start
          }
          if end > last {
            last = end
          }
        }
      }
      if last >= 0 {
        if l >= old {
          result.push((first_at[first], l))
        }
        if r >= old {
          result.push((r, last_at[last]))
        }
      }
    }
  }
  // For nonoverlapping siblings, either endpoint orders the whole span.
  // At a shared coordinate an end precedes a start. Do not impose an order
  // on two different old slots that are already structurally tied.
  for by_time in [false, true] {
    let anchored : Array[(Int64, Int32, Int32)] = []
    for (l, r) in intervals {
      if key(l, by_time) is Some(v) {
        anchored.push((2L * v + 1L, l, r))
      } else if key(r, by_time) is Some(v) {
        anchored.push((2L * v, l, r))
      }
    }
    anchored.sort_by(fn(a, b) { a.0.compare(b.0) })
    for i in 1..<anchored.length() {
      let end = anchored[i - 1].2
      let start = anchored[i].1
      if (end >= old || start >= old) &&
        end != start &&
        !(slots[end].milliseconds != None &&
        slots[end].milliseconds == slots[start].milliseconds) {
        result.push((end, start))
      }
    }
  }
  (result, intervals, parents)
}

///|
/// A run of gaps transforms an incoming time t to max(t + duration, finish).
/// Its deadlines hold exactly when feasible and t <= deadline.
priv struct GapRun {
  duration : Int64
  finish : Int64
  deadline : Int64
  feasible : Bool
}

///|
fn join_gaps(a : GapRun, b : GapRun) -> GapRun {
  let finish = a.finish + b.duration
  let deadline = b.deadline - a.duration
  {
    duration: a.duration + b.duration,
    finish: if finish > b.finish {
      finish
    } else {
      b.finish
    },
    deadline: if deadline < a.deadline {
      deadline
    } else {
      a.deadline
    },
    feasible: a.feasible && b.feasible && a.finish <= b.deadline,
  }
}

///|
/// A component with no anchor at either end cannot be ordered by a
/// timestamp. Place complete chains into available sibling gaps, without
/// splitting them across parents or inventing values for missing times.
fn free_chain_order(
  slots : Array[TimeSlot],
  old : Int32,
  intervals : Array[(Int32, Int32)],
  parents : Array[(Int32, Int32)],
  order : Array[Int32],
  earliest : Array[Int64],
  latest : Array[Int64],
  check : (Array[(Int32, Int32)]) -> Document raise EafError,
) -> Document? raise EafError {
  let n = slots.length()
  let next = Array::make(n, -1)
  let incoming = Array::make(n, false)
  let position = Array::make(n, 0)
  for k, i in order {
    position[i] = k
  }
  for (l, r) in intervals {
    if next[l] != -1 || incoming[r] {
      return None
    }
    next[l] = r
    incoming[r] = true
  }
  let floating : Array[(Int32, Int32, Int64)] = []
  let fixed : Array[(Int32, Int32)] = []
  for i in 0..<n {
    if incoming[i] || next[i] == -1 {
      continue
    }
    let mut tail = i
    let mut length = 0L
    let mut free = true
    // The span graph has already passed the topological cycle check.
    while true {
      if tail < old || slots[tail].milliseconds != None {
        free = false
      }
      if next[tail] == -1 {
        break
      }
      tail = next[tail]
      length += 1L
    }
    if free {
      floating.push((i, tail, length))
    } else {
      // Adjacent fixed annotations may belong to different parents.
      // Charge each span to its own window; charging the whole chain at
      // its head leaves phantom gaps and moves later deadlines backwards.
      let mut start = i
      while start != tail {
        fixed.push((start, next[start]))
        start = next[start]
      }
    }
  }
  if floating.is_empty() {
    return None
  }
  fixed.sort_by(fn(a, b) { position[a.0].compare(position[b.0]) })
  let windows = if parents.is_empty() { [(-1, n)] } else { parents.copy() }
  windows.sort_by(fn(a, b) { a.0.compare(b.0) })
  let gaps : Array[(Int32, Int32, Int64)] = []
  // Subtract the mandatory duration of intervening chains from the clock.
  // Adjacent gaps can then share slack, but never spend it twice.
  let bounds : Array[(Int64, Int64)] = []
  let mut dividers = 0L
  let mut occupied = 0
  let mut available = 0L
  for (start, end) in windows {
    let mut left = start
    let stop = if end == n { n } else { position[end] }
    while true {
      let right = if occupied < fixed.length() &&
        position[fixed[occupied].0] < stop {
        fixed[occupied].0
      } else {
        end
      }
      let at = if left == -1 { 0L } else { earliest[left] }
      let until = if right == n { 4294967295L } else { latest[right] }
      if until > at &&
        (left == -1 || right == n || position[left] < position[right]) {
        gaps.push((left, right, until - at))
        bounds.push((at - dividers, until - dividers))
        available += until - at
      }
      if right == end {
        break
      }
      left = fixed[occupied].1
      dividers += 1L
      occupied += 1
    }
  }
  for (_, _, cost) in floating {
    available -= cost
  }
  if available < 0L {
    return None
  }
  // An early long chain need not fit the first gap. Conversely, the first
  // gap large enough might be needed for two shorter ones. Explore choices
  // iteratively, and validate the complete timeline: two gaps around an
  // unaligned anchor may share slack. Never report exhaustion as Invalid.
  floating.sort_by(fn(a, b) {
    if a.2 == b.2 {
      a.0.compare(b.0)
    } else {
      b.2.compare(a.2)
    }
  })
  let room = gaps.map(g => g.2)
  // Prune infeasible partial assignments before rebuilding the graph. A
  // balanced tree lets a reservation or undo update only O(log gaps) runs.
  let mut base = 1
  while base < gaps.length() {
    base *= 2
  }
  let empty : GapRun = {
    duration: 0L,
    finish: -4294967296L,
    deadline: 4294967296L,
    feasible: true,
  }
  let runs = Array::make(2 * base, empty)
  fn leaf(j : Int32) -> GapRun {
    let (a, b) = bounds[j]
    let duration = gaps[j].2 - room[j]
    {
      duration,
      finish: a + duration,
      deadline: b - duration,
      feasible: room[j] >= 0L,
    }
  }
  for j in 0..<bounds.length() {
    runs[base + j] = leaf(j)
  }
  for i in 1..<base {
    let k = base - i
    runs[k] = join_gaps(runs[2 * k], runs[2 * k + 1])
  }
  fn reserve(j : Int32, cost : Int64) -> Unit {
    room[j] -= cost
    let mut k = base + j
    runs[k] = leaf(j)
    while k > 1 {
      k = k / 2
      runs[k] = join_gaps(runs[2 * k], runs[2 * k + 1])
    }
  }
  let choice = Array::make(floating.length(), -1)
  let mut level = 0
  let mut work = 0L
  while level >= 0 {
    guard work <= 2000000L + n.to_int64() else {
      raise Budget("too many alternative time slot orders")
    }
    if level == floating.length() {
      let edges = []
      let last = gaps.map(g => g.0)
      for i, j in choice {
        let (head, tail, _) = floating[i]
        if last[j] != -1 {
          edges.push((last[j], head))
        }
        if gaps[j].1 != n {
          edges.push((tail, gaps[j].1))
        }
        last[j] = tail
      }
      work += n.to_int64() + 8192L
      try check(edges) catch {
        Invalid(_) => ()
        other => raise other
      } noraise {
        ok => return Some(ok)
      }
      level -= 1
      continue
    }
    let cost = floating[level].2
    let prev = choice[level]
    if prev >= 0 {
      reserve(prev, -cost)
    }
    // Equal-size independent chains are interchangeable for gap capacity.
    let mut j = if prev < 0 && level > 0 && floating[level - 1].2 == cost {
      choice[level - 1]
    } else {
      prev + 1
    }
    while j < room.length() {
      if room[j] >= cost {
        reserve(j, cost)
        if runs[1].feasible {
          break
        }
        reserve(j, -cost)
      }
      j += 1
      work += 1L
    }
    work += 1L
    if j == room.length() {
      choice[level] = -1
      level -= 1
    } else {
      choice[level] = j
      level += 1
    }
  }
  None
}
