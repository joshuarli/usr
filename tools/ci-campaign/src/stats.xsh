##! The bootstrap decision: Python's Mersenne Twister, medians, and the improvement interval.

const WORDS = 624
const SHIFT_M = 397
const MASK32 = 4294967295
const UPPER = 2147483648
const LOWER = 2147483647
const MATRIX = 2567483615

pure xor(left: Int, right: Int) -> Int {
  left.bit_or(right) - left.bit_and(right)
}

pure seeded_state(key: List[Int]) -> List[Int] {
  var state: List[Int] = [19650218]
  for index in range(1, WORDS) {
    let previous = state[index - 1]
    state = state.push((1812433253 * xor(previous, previous / 1073741824) + index).bit_and(MASK32))
  }
  var index = 1
  var spot = 0
  var counter = if WORDS > key.len() { WORDS } else { key.len() }
  while counter > 0 {
    let previous = state[index - 1]
    let mixed = xor(state[index], xor(previous, previous / 1073741824) * 1664525)
    state[index] = (mixed + key[spot] + spot).bit_and(MASK32)
    index += 1
    spot += 1
    if index >= WORDS {
      state[0] = state[WORDS - 1]
      index = 1
    }
    if spot >= key.len() { spot = 0 }
    counter -= 1
  }
  counter = WORDS - 1
  while counter > 0 {
    let previous = state[index - 1]
    let mixed = xor(state[index], xor(previous, previous / 1073741824) * 1566083941)
    state[index] = (mixed - index).bit_and(MASK32)
    index += 1
    if index >= WORDS {
      state[0] = state[WORDS - 1]
      index = 1
    }
    counter -= 1
  }
  state[0] = UPPER
  state
}

pure twisted(state: List[Int]) -> List[Int] {
  var next = state
  for index in range(WORDS) {
    let joined = next[index].bit_and(UPPER).bit_or(next[(index + 1) % WORDS].bit_and(LOWER))
    let half = joined / 2
    let mixed = xor(next[(index + SHIFT_M) % WORDS], half)
    next[index] = if joined.bit_and(1) == 1 { xor(mixed, MATRIX) } else { mixed }
  }
  next
}

pure tempered(word: Int) -> Int {
  var value = xor(word, word / 2048)
  value = xor(value, (value * 128).bit_and(2636928640))
  value = xor(value, (value * 32768).bit_and(4022730752))
  xor(value, value / 262144)
}

pure bit_length(value: Int) -> Int {
  var count = 0
  var rest = value
  while rest > 0 {
    count += 1
    rest = rest / 2
  }
  count
}

pure hex_value(text: Str) -> Int {
  var total = 0
  for char in text.split("") {
    let digit = "0123456789abcdef".find(char.lower()) ?? 0
    total = total * 16 + digit
  }
  total
}

pure merged(left: List[Float], right: List[Float]) -> List[Float] {
  var out: List[Float] = []
  var i = 0
  var j = 0
  while i < left.len() and j < right.len() {
    if right[j] < left[i] {
      out = out.push(right[j])
      j += 1
    } else {
      out = out.push(left[i])
      i += 1
    }
  }
  while i < left.len() {
    out = out.push(left[i])
    i += 1
  }
  while j < right.len() {
    out = out.push(right[j])
    j += 1
  }
  out
}

## The floats in ascending order; the stream sort does not take floats.
export pure ordered(values: List[Float]) -> List[Float] {
  if values.len() < 2 { return values }
  let half = values.len() / 2
  merged(ordered(values[0..half]), ordered(values[half..values.len()]))
}

## The median of a nonempty list of floats.
export proc median(values: List[Float]) -> Float {
  let ordered = ordered(values)
  let middle = ordered.len() / 2
  if ordered.len() % 2 == 1 { return ordered[middle] }
  (ordered[middle - 1] + ordered[middle]) / 2.0
}

const BOOTSTRAP = 1000

## The 5th and 95th percentiles of the bootstrapped difference of medians, drawn as Python's `random.Random(seed)` would.
export proc difference_interval(accepted: List[Float], candidate: List[Float], seed_hex: Str) -> Result[List[Float], Error] {
  let high = hex_value(seed_hex.byte_slice(0, 8))
  let low = hex_value(seed_hex.byte_slice(8, 8))
  var state = seeded_state(if high > 0 { [low, high] } else { [low] })
  var block: List[Int] = []
  var position = 0
  var differences: List[Float] = []
  for _round in range(BOOTSTRAP) {
    var medians: List[Float] = []
    for source in [accepted, candidate] {
      let size = source.len()
      var divisor = 1
      for _unused in range(32 - bit_length(size)) { divisor = divisor * 2 }
      var picks: List[Float] = []
      for _pick in range(size) {
        var chosen = size
        while chosen >= size {
          if position >= block.len() {
            state = twisted(state)
            block = [tempered(word) for word in state]
            position = 0
          }
          chosen = block[position] / divisor
          position += 1
        }
        picks = picks.push(source[chosen])
      }
      medians = medians.push(median(picks))
    }
    differences = differences.push(medians[1] - medians[0])
  }
  let ranked = ordered(differences)
  let span = (ranked.len() - 1).float()
  Ok([ranked[(0.05 * span).floor()?], ranked[(0.95 * span).floor()?]])
}
