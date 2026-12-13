##! The decision between accepted and candidate samples: constraints, medians, the bootstrap interval and the verdict.

use definition
use mersenne
use value

const BOOTSTRAP = 1000

## One evaluation sample: the reported metrics and the captured output.
export type Sample = {metrics: Map[Float], cases: Any, outputs: Any, wall_ms: Float, metric_source: Str, usage: Any, stdout: Str, stderr: Str}

## A constraint a side broke; observed is a number, or the list of numbers for an equals bound.
export type Violation = {name: Str, side: Str, reason: Str, limit: Float, observed: Any}

## The primary metric's accepted and candidate medians and what the change is worth.
export type Detail = {name: Str, unit: Str, direction: Str, kind: Str, source: Str, accepted_median: Float, candidate_median: Float,
                      change: Float, relative_change: Float?, improvement: Float, threshold: Float, improvement_interval: List[Float],
                      equivalent_within: Float}

## A verdict: result is better, worse, equivalent, inconclusive or invalid.
export type Decision = {result: Str, detail: Detail?, violations: List[Violation], error: Str?}

## The values in ascending order; Float is not a stream sort key.
export pure sorted_floats(values: List[Float]) -> List[Float] {
  if values.len() < 2 { return values }
  let middle = values.len() / 2
  let left = sorted_floats(values[0..middle])
  let right = sorted_floats(values[middle..values.len()])
  var merged: List[Float] = []
  var a = 0
  var b = 0
  while a < left.len() and b < right.len() {
    if right[b] < left[a] {
      merged += [right[b]]
      b += 1
    } else {
      merged += [left[a]]
      a += 1
    }
  }
  while a < left.len() {
    merged += [left[a]]
    a += 1
  }
  while b < right.len() {
    merged += [right[b]]
    b += 1
  }
  merged
}

## The median of a non-empty list.
export pure median(values: List[Float]) -> Float {
  let ordered = sorted_floats(values)
  let middle = ordered.len() / 2
  if ordered.len() % 2 == 1 { ordered[middle] } else { (ordered[middle - 1] + ordered[middle]) / 2.0 }
}

pure ranks(values: List[Float]) -> List[Int] {
  var order: List[Int] = []
  for index in range(0, values.len()) {
    var position = order.len()
    while position > 0 and values[order[position - 1]] > values[index] { position -= 1 }
    order = order[0..position] + [index] + order[position..order.len()]
  }
  var found = [0 for index in range(0, values.len())]
  for position in range(0, order.len()) { found[order[position]] = position }
  found
}

pure kth(counts: List[Int], ordered: List[Float], target: Int) -> Float {
  var seen = 0
  for position in range(0, counts.len()) {
    seen += counts[position]
    if seen > target { return ordered[position] }
  }
  ordered[ordered.len() - 1]
}

type Resample = {median: Float, generator: mersenne.Generator}

pure resampled(ordered: List[Float], rank: List[Int], generator: mersenne.Generator) -> Resample {
  let drawn = mersenne.tally(generator, rank)
  let counts = drawn.counts
  let state = drawn.generator
  let size = rank.len()
  let middle = size / 2
  let found = if size % 2 == 1 { kth(counts, ordered, middle) } else { (kth(counts, ordered, middle - 1) + kth(counts, ordered, middle)) / 2.0 }
  Resample(median: found, generator: state)
}

## The 5th and 95th percentile of the bootstrapped difference of medians, drawn as Python's random.Random(seed).choice would.
export pure difference_interval(accepted: List[Float], candidate: List[Float], high: Int, least: Int) -> List[Float] {
  let left_ordered = sorted_floats(accepted)
  let right_ordered = sorted_floats(candidate)
  let left_rank = ranks(accepted)
  let right_rank = ranks(candidate)
  var state = mersenne.seeded(high, least)
  var differences: List[Float] = []
  for round in range(0, BOOTSTRAP) {
    let left = resampled(left_ordered, left_rank, state)
    let right = resampled(right_ordered, right_rank, left.generator)
    state = right.generator
    differences += [right.median - left.median]
  }
  let ordered = sorted_floats(differences)
  [ordered[5 * (ordered.len() - 1) / 100], ordered[95 * (ordered.len() - 1) / 100]]
}

proc violation(name: Str, side: Str, reason: Str, limit: Float, observed: Any) -> Violation {
  Violation(name: name, side: side, reason: reason, limit: limit, observed: observed)
}

## The constraints one side breaks; a sample without a constrained metric is invalid.
export proc check_constraints(values: List[Sample], spec: definition.Definition, side: Str) -> Result[List[Violation], Error] {
  var found: List[Violation] = []
  for constraint in spec.constraints {
    var observed: List[Float] = []
    for sample in values {
      match sample.metrics.get(constraint.name) {
        Ok(number) => { observed += [number] }
        Err(_) => { return Err(value.failure(f"constraint {constraint.name} is missing from {side} samples")) }
      }
    }
    let highest = sorted_floats(observed)[observed.len() - 1]
    let lowest = sorted_floats(observed)[0]
    if constraint.bound == "max" and highest > constraint.limit {
      found += [violation(constraint.name, side, "max", constraint.limit, highest)]
    }
    if constraint.bound == "min" and lowest < constraint.limit {
      found += [violation(constraint.name, side, "min", constraint.limit, lowest)]
    }
    if constraint.bound == "equals" and [item for item in observed if item != constraint.limit].len() > 0 {
      found += [violation(constraint.name, side, "equals", constraint.limit, observed)]
    }
  }
  Ok(found)
}

pure metric_values(values: List[Sample], name: Str) -> List[Float] {
  [sample.metrics.get(name) ?? 0.0 for sample in values]
}

pure absolute(number: Float) -> Float {
  if number < 0.0 { -number } else { number }
}

pure larger(a: Float, b: Float) -> Float {
  if a > b { a } else { b }
}

## The verdict for a given improvement interval of a wall_time metric; exact metrics ignore it.
export proc classify(spec: definition.Definition, accepted: List[Sample], candidate: List[Sample], interval: List[Float]) -> Result[Decision, Error] {
  let accepted_violations = check_constraints(accepted, spec, "accepted")?
  if !accepted_violations.is_empty() {
    return Ok(Decision(result: "invalid", detail: null, violations: accepted_violations,
                       error: "accepted implementation violates the experiment constraints"))
  }
  let candidate_violations = check_constraints(candidate, spec, "candidate")?
  if !candidate_violations.is_empty() {
    return Ok(Decision(result: "worse", detail: null, violations: candidate_violations, error: "candidate violates an experiment constraint"))
  }
  let name = spec.metric.name
  let left_median = median(metric_values(accepted, name))
  let right_median = median(metric_values(candidate, name))
  let delta = right_median - left_median
  let improvement = if spec.metric.direction == "min" { -delta } else { delta }
  var improvement_low = improvement
  var improvement_high = improvement
  if spec.metric.kind == "wall_time" {
    improvement_low = if spec.metric.direction == "min" { -interval[1] } else { interval[0] }
    improvement_high = if spec.metric.direction == "min" { -interval[0] } else { interval[1] }
  }
  let threshold = larger(absolute(left_median) * spec.improvement_relative, spec.improvement_absolute)
  let equivalent_within = larger(absolute(left_median) * spec.equivalence_relative, spec.equivalence_absolute)
  var result = "inconclusive"
  if improvement >= threshold and improvement_low > 0.0 {
    result = "better"
  } else if improvement <= -threshold and improvement_high < 0.0 {
    result = "worse"
  } else if equivalent_within > 0.0 and improvement_low >= -equivalent_within and improvement_high <= equivalent_within {
    result = "equivalent"
  }
  let detail = Detail(name: name, unit: spec.metric.unit, direction: spec.metric.direction, kind: spec.metric.kind,
                      source: spec.metric.source, accepted_median: left_median, candidate_median: right_median, change: delta,
                      relative_change: if left_median != 0.0 { delta / absolute(left_median) } else { null }, improvement: improvement,
                      threshold: threshold, improvement_interval: [improvement_low, improvement_high], equivalent_within: equivalent_within)
  Ok(Decision(result: result, detail: detail, violations: [], error: null))
}

## The verdict for the samples of one run; a wall_time metric draws its interval from the run's identifier.
export proc decide(spec: definition.Definition, accepted: List[Sample], candidate: List[Sample], run_id: Str) -> Result[Decision, Error] {
  var interval = [0.0, 0.0]
  if spec.metric.kind == "wall_time" {
    let seed = value.text_digest(run_id)
    let name = spec.metric.name
    interval = difference_interval(metric_values(accepted, name), metric_values(candidate, name),
                                   value.hex_value(seed[0..8]), value.hex_value(seed[8..16]))
  }
  classify(spec, accepted, candidate, interval)
}
