///|
/// Resample the entire timeline using a positive rational scale and signed offset.
/// Computation uses Int64; integer division floors nonnegative scaled times.
/// A collapsed interval, negative time or EAF unsignedInt overflow aborts the transaction.
pub fn resample(
  d : Document,
  numerator : Int32,
  denominator : Int32,
  offset~ : Int64 = 0,
) -> Document raise EafError {
  default_limits().resample(d, numerator, denominator, offset~)
}

///|
/// `resample` with explicit limits for this operation and all nested checks.
pub fn Limits::resample(
  limits : Limits,
  d : Document,
  numerator : Int32,
  denominator : Int32,
  offset~ : Int64 = 0,
) -> Document raise EafError {
  validate(d, limits~)
  guard numerator > 0 && denominator > 0 else {
    raise Invalid("time scale must be positive")
  }
  let result = snapshot(d)
  for i, s in result.times {
    let milliseconds = match s.milliseconds {
      Some(ms) => ms
      None => continue
    }
    let value = milliseconds * numerator.to_int64() / denominator.to_int64()
    guard offset <= 0L || value <= 9223372036854775807L - offset else {
      raise Invalid("resampled arithmetic overflow")
    }
    let value = value + offset
    guard value >= 0L && value <= 4294967295L else {
      raise Invalid("resampled time out of range")
    }
    result.times[i] = { ..s, milliseconds: Some(value), }
  }
  validate(result, limits~)
  result
}

///|
/// Replace selected time slot values simultaneously, retaining shared anchors.
/// Duplicate edits, unknown slots and invalid resulting constraints are rejected.
pub fn retime(
  d : Document,
  changes : Array[TimeSlot],
) -> Document raise EafError {
  default_limits().retime(d, changes)
}

///|
/// `retime` with explicit limits for this operation and all nested checks.
pub fn Limits::retime(
  limits : Limits,
  d : Document,
  changes : Array[TimeSlot],
) -> Document raise EafError {
  let ix = validated_graph(d, limits)
  let updates : Map[String, Int64?] = Map([])
  for s in changes {
    guard ix.times.contains(s.id) else { raise Invalid("unknown time slot") }
    guard !updates.contains(s.id) else { raise Invalid("duplicate time edit") }
    updates[s.id] = s.milliseconds
  }
  let result = snapshot(d)
  let result = if !d.times.any(s => s.milliseconds == None) &&
    changes.any(s => s.milliseconds == None) {
    { ..result, times: chronological(result.times), }
  } else {
    result
  }
  for i, s in result.times {
    if updates.get(s.id) is Some(value) {
      result.times[i] = { ..s, milliseconds: value, }
    }
  }
  validate(result, limits~)
  result
}
