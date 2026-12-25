##! Statistics and counterbalanced scheduling for the replay benchmarks: rounded three-decimal spreads, raw medians and arm order.

use pi_workloads

## Raised when the requested repetition count cannot balance the arms.
export error StatsError = Range(message: Str)

## One scheduled repetition of one workload with its arm order.
export type Entry = {rep: Int, workload: pi_workloads.Workload, arms: List[Str]}

## Rounded median, minimum and maximum of a metric sample.
export type Spread = {median: Any, min: Any, max: Any}

## Rounds to three decimals, returning an Int when the result is integral.
export pure round_value(value: Float) -> Result[Any, Error] {
  let scaled = (value * 1000.0).round()?
  let whole = scaled.float() / 1000.0
  let floored = whole.floor()?
  if whole == floored.float() {
    Ok(floored)
  } else {
    Ok(whole)
  }
}

## The median of a numeric sample.
export pure median_value(values: List[Float]) -> Float {
  if values.len() == 0 {
    return 0.0
  }
  var sorted = values
  sorted = sorted |> sort()
  let middle = sorted.len() / 2
  if sorted.len() % 2 == 1 {
    sorted[middle]
  } else {
    (sorted[middle - 1] + sorted[middle]) / 2.0
  }
}

## The minimum of a numeric sample.
export pure minimum(values: List[Float]) -> Float {
  var best = values[0]
  for value in values {
    if value < best {
      best = value
    }
  }
  best
}

## The maximum of a numeric sample.
export pure maximum(values: List[Float]) -> Float {
  var best = values[0]
  for value in values {
    if value > best {
      best = value
    }
  }
  best
}

## Rounded median, minimum and maximum, or nulls for an empty sample.
export proc spread(values: List[Float]) -> Result[Spread, Error] {
  if values.len() == 0 {
    let empty: Any = null
    return Ok(Spread(median: empty, min: empty, max: empty))
  }
  Ok(Spread(median: round_value(median_value(values))?, min: round_value(minimum(values))?,
    max: round_value(maximum(values))?))
}

## Counterbalanced schedule: workload indices shift the arm rotation each repetition.
export proc schedule_for(reps: Int, workloads: List[pi_workloads.Workload], arms: List[Str] = pi_workloads.ARMS) -> Result[List[Entry], Error] {
  if reps < 1 or arms.len() == 0 or reps % arms.len() != 0 {
    return Err(StatsError.Range("reps must be a positive multiple of the arm count " + f"{arms.len()}"))
  }
  var order: List[Entry] = []
  for rep in range(reps) {
    for index in range(workloads.len()) {
      let shift = (rep + index) % arms.len()
      var rotated: List[Str] = []
      for position in range(arms.len()) {
        rotated = rotated.push(arms[(shift + position) % arms.len()])
      }
      order = order.push(Entry(rep: rep, workload: workloads[index], arms: rotated))
    }
  }
  Ok(order)
}
