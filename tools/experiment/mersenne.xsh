##! Python's random.Random for integer seeds: a Mersenne Twister seeded with init_by_array, and its choice.

const SIZE = 624
const MASK = 4294967295
const UPPER = 2147483648
const LOWER = 2147483647
const MATRIX = 2567483615
const POWERS = [1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536, 131072, 262144, 524288,
                1048576, 2097152, 4194304, 8388608, 16777216, 33554432, 67108864, 134217728, 268435456, 536870912,
                1073741824, 2147483648, 4294967296]

## The twisted words, the tempered outputs drawn from them and the next output to read.
export type Generator = {words: List[Int], outputs: List[Int], position: Int}

## A drawn index and the generator that follows it.
export type Pick = {index: Int, generator: Generator}

pure xor(a: Int, b: Int) -> Int {
  a.bit_or(b) - a.bit_and(b)
}

pure low(a: Int) -> Int {
  a.bit_and(MASK)
}

pure mix(previous: Int) -> Int {
  xor(previous, previous / 1073741824)
}

pure initial_words() -> List[Int] {
  var words: List[Int] = [19650218]
  for index in range(1, SIZE) {
    words += [low(1812433253 * mix(words[index - 1]) + index)]
  }
  words
}

## The generator Python builds for random.Random(seed), where seed is high * 2^32 + least.
export pure seeded(high: Int, least: Int) -> Generator {
  let key = if high == 0 { [least] } else { [least, high] }
  var words = initial_words()
  var slot = 1
  var column = 0
  for step in range(0, if SIZE > key.len() { SIZE } else { key.len() }) {
    words[slot] = low(xor(words[slot], low(1664525 * mix(words[slot - 1]))) + key[column] + column)
    slot += 1
    column += 1
    if slot >= SIZE {
      words[0] = words[SIZE - 1]
      slot = 1
    }
    if column >= key.len() { column = 0 }
  }
  for step in range(0, SIZE - 1) {
    words[slot] = low(xor(words[slot], low(1566083941 * mix(words[slot - 1]))) - slot + 4294967296)
    slot += 1
    if slot >= SIZE {
      words[0] = words[SIZE - 1]
      slot = 1
    }
  }
  words[0] = UPPER
  Generator(words: words, outputs: [], position: SIZE)
}

pure matrix(y: Int) -> Int {
  if y.bit_and(1) == 1 { MATRIX } else { 0 }
}

pure temper(word: Int) -> Int {
  var y = xor(word, word / 2048)
  y = xor(y, (y * 128).bit_and(2636928640))
  y = xor(y, (y * 32768).bit_and(4022730752))
  xor(y, y / 262144)
}

pure refill(generator: Generator) -> Generator {
  var words = generator.words
  for k in range(0, 227) {
    let y = words[k].bit_and(UPPER).bit_or(words[k + 1].bit_and(LOWER))
    words[k] = xor(xor(words[k + 397], y / 2), matrix(y))
  }
  for k in range(227, 623) {
    let y = words[k].bit_and(UPPER).bit_or(words[k + 1].bit_and(LOWER))
    words[k] = xor(xor(words[k - 227], y / 2), matrix(y))
  }
  let last = words[623].bit_and(UPPER).bit_or(words[0].bit_and(LOWER))
  words[623] = xor(xor(words[396], last / 2), matrix(last))
  Generator(words: words, outputs: [temper(word) for word in words], position: 0)
}

pure bit_length(n: Int) -> Int {
  var length = 0
  for step in range(0, 33) {
    if POWERS[step] > n { return step }
  }
  length
}

## The generator after n draws of random.choice over n items, with how many times each index in rank's order was chosen.
export type Tally = {counts: List[Int], generator: Generator}

## Draw rank.len() choices, counting each against its rank.
export pure tally(generator: Generator, rank: List[Int]) -> Tally {
  let n = rank.len()
  let bits = bit_length(n)
  let divisor = POWERS[32 - bits]
  var counts = [0 for index in range(0, n)]
  var words = generator.words
  var outputs = generator.outputs
  var position = generator.position
  for step in range(0, n) {
    var drawn = n
    while drawn >= n {
      if position >= SIZE {
        let refilled = refill(Generator(words: words, outputs: outputs, position: position))
        words = refilled.words
        outputs = refilled.outputs
        position = 0
      }
      drawn = outputs[position] / divisor
      position += 1
    }
    counts[rank[drawn]] += 1
  }
  Tally(counts: counts, generator: Generator(words: words, outputs: outputs, position: position))
}

## Python's random.choice index for a sequence of length n: rejection sampling over getrandbits.
export pure below(generator: Generator, n: Int) -> Pick {
  let bits = bit_length(n)
  let divisor = POWERS[32 - bits]
  var state = generator
  while true {
    if state.position >= SIZE { state = refill(state) }
    let word = state.outputs[state.position]
    state = Generator(words: state.words, outputs: state.outputs, position: state.position + 1)
    let drawn = word / divisor
    if drawn < n { return Pick(index: drawn, generator: state) }
  }
  Pick(index: 0, generator: state)
}
