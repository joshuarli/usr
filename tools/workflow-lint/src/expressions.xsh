##! Analyze the bounded GitHub Actions expression grammar and context references.

use model
use rules
use unicode

error ExpressionError =
  UnterminatedString(offset: Int) |
  UnexpectedCharacter(character: Str, offset: Int) |
  UnexpectedToken(text: Str, offset: Int) |
  ExpectedCloseParen |
  UnexpectedEnd |
  ExpectedProperty(offset: Int?) |
  ExpectedCloseWildcard |
  ExpectedCloseIndex |
  ExpectedCallSeparator |
  EmptyExpression

enum Operator { OrOp, AndOp, Equal, NotEqual, Less, LessEqual, Greater, GreaterEqual }
enum TokenKind {
  Identifier, Quoted, NumberToken, BooleanToken, NullToken, Op(Operator), LeftParen, RightParen,
  Comma, LeftBracket, RightBracket, Dot, Star, Bang, End,
}
type Token = {kind: TokenKind, text: Str, offset: Int}
type Parsed = {nodes: List[ExprNode], root: Int, next: Int}
type Context = {
  jobs: List[Str],
  needs: Map[List[Str]],
  steps: Map[List[Str]],
  matrices: List[Str],
  matrix_keys: Map[List[Str]],
  inputs: List[Str],
}
type Interpolation = {inner: Str, start: Int, end: Int}
type Scan = {expressions: List[Interpolation], missing: List[Int]}

## Node kinds recognized by semantic and security analysis.
export enum ExprKind { IdentifierExpr, Literal, Property, Index, Dereference, Call, Not, Binary, Compare }

## An expression node with its child indexes in the expression arena.
export type ExprNode = {kind: ExprKind, text: Str, children: List[Int]}

## An expression arena and the index of its root node.
export type Expr = {nodes: List[ExprNode], root: Int}

const CONTEXTS = ["github", "env", "vars", "secrets", "job", "jobs", "steps", "needs", "matrix",
                  "inputs", "outputs", "strategy", "runner"]

pure token(kind: TokenKind, text: Str, offset: Int) -> Token {
  Token(kind: kind, text: text, offset: offset)
}

pure node(kind: ExprKind, text: Str, children: List[Int] = []) -> ExprNode {
  ExprNode(kind: kind, text: text, children: children)
}

pure append_node(nodes: List[ExprNode], value: ExprNode, next: Int) -> Parsed {
  Parsed(nodes: nodes.push(value), root: nodes.len(), next: next)
}

pure operator(text: Str) -> Operator? {
  match text {
    "||" => OrOp
    "&&" => AndOp
    "==" => Equal
    "!=" => NotEqual
    "<" => Less
    "<=" => LessEqual
    ">" => Greater
    ">=" => GreaterEqual
    else => null
  }
}

pure punctuation(text: Str) -> TokenKind? {
  match text {
    "(" => LeftParen
    ")" => RightParen
    "," => Comma
    "[" => LeftBracket
    "]" => RightBracket
    "." => Dot
    "*" => Star
    "!" => Bang
    else => null
  }
}

pure lex(source: Str) -> Result[List[Token], ExpressionError] {
  var tokens: List[Token] = []
  var cursor = 0
  let length = source.count_chars()
  while cursor < length {
    let char = source[cursor..cursor + 1]
    let pair = source[cursor..cursor + 2]
    if char in [" ", "\t", "\r", "\n"] {
      cursor = cursor + 1
    } else if let op = operator(pair) {
      tokens = tokens.push(token(Op(op), pair, cursor))
      cursor = cursor + pair.count_chars()
    } else if let op = operator(char) {
      tokens = tokens.push(token(Op(op), char, cursor))
      cursor = cursor + 1
    } else if let kind = punctuation(char) {
      tokens = tokens.push(token(kind, char, cursor))
      cursor = cursor + 1
    } else if char in ["'", "\""] {
      var end = cursor + 1
      var value = ""
      while end < length {
        let current = source[end..end + 1]
        if char == "'" and source[end..end + 2] == "''" {
          value = value + "'"
          end = end + 2
        } else if char == "\"" and current == "\\" and end + 1 < length {
          value = value + source[end + 1..end + 2]
          end = end + 2
        } else if current == char {
          break
        } else {
          value = value + current
          end = end + 1
        }
      }
      if end == length { return Err(ExpressionError.UnterminatedString(cursor)) }
      tokens = tokens.push(token(Quoted, value, cursor))
      cursor = end + 1
    } else if unicode.digit(char) or (char == "-" and unicode.digit(source[cursor + 1..cursor + 2])) {
      var end = cursor + 1
      while end < length {
        let part = source[end..end + 1]
        if !(part in "._xXaAbBcCdDeEfF" or unicode.digit(part)) { break }
        end = end + 1
      }
      tokens = tokens.push(token(NumberToken, source[cursor..end], cursor))
      cursor = end
    } else if char in ["_", "$"] or unicode.letter(char) {
      var end = cursor + 1
      while end < length {
        let part = source[end..end + 1]
        if !(part in "_-$" or unicode.alphanumeric(part)) { break }
        end = end + 1
      }
      let word = source[cursor..end]
      let lower = word.lower()
      let kind = if lower in ["true", "false"] { BooleanToken } else if lower == "null" { NullToken } else { Identifier }
      tokens = tokens.push(token(kind, if kind == Identifier { word } else { lower }, cursor))
      cursor = end
    } else {
      return Err(ExpressionError.UnexpectedCharacter(char, cursor))
    }
  }
  Ok(tokens.push(token(End, "", length)))
}

pure unexpected(found: Token) -> ExpressionError {
  ExpressionError.UnexpectedToken(found.text, found.offset)
}

pure precedence(op: Operator) -> Int {
  match op {
    OrOp => 1
    AndOp => 2
    Equal | NotEqual => 3
    Less | LessEqual | Greater | GreaterEqual => 4
  }
}

pure primary(tokens: List[Token], start: Int, nodes: List[ExprNode]) -> Result[Parsed, ExpressionError] {
  let found = tokens[start]
  if found.kind == Identifier {
    return Ok(append_node(nodes, node(IdentifierExpr, found.text), start + 1))
  }
  if found.kind in [Quoted, NumberToken, BooleanToken, NullToken] {
    return Ok(append_node(nodes, node(Literal, found.text), start + 1))
  }
  if found.kind == Star { return Ok(append_node(nodes, node(Dereference, "*"), start + 1)) }
  if found.kind == LeftParen {
    let inner = binary(tokens, start + 1, 1, nodes)?
    if tokens[inner.next].kind != RightParen { return Err(ExpressionError.ExpectedCloseParen()) }
    return Ok(Parsed(nodes: inner.nodes, root: inner.root, next: inner.next + 1))
  }
  if found.kind == End { return Err(ExpressionError.UnexpectedEnd()) }
  Err(unexpected(found))
}

pure postfix(tokens: List[Token], start: Int, nodes: List[ExprNode]) -> Result[Parsed, ExpressionError] {
  var parsed = primary(tokens, start, nodes)?
  while true {
    var cursor = parsed.next
    let found = tokens[cursor]
    let root = parsed.root
    let tree = parsed.nodes[root]
    if found.kind == Dot {
      let property = tokens[cursor + 1]
      if property.kind == Star {
        parsed = append_node(parsed.nodes, node(Dereference, "*", [root]), cursor + 2)
      } else if property.kind in [Identifier, Quoted, NumberToken] {
        parsed = append_node(parsed.nodes, node(Property, property.text, [root]), cursor + 2)
      } else {
        return Err(ExpressionError.ExpectedProperty(if property.kind == End { null } else { found.offset }))
      }
    } else if found.kind == LeftBracket {
      if tokens[cursor + 1].kind == Star {
        if tokens[cursor + 2].kind != RightBracket { return Err(ExpressionError.ExpectedCloseWildcard()) }
        parsed = append_node(parsed.nodes, node(Dereference, "*", [root]), cursor + 3)
      } else {
        let inner = binary(tokens, cursor + 1, 1, parsed.nodes)?
        if tokens[inner.next].kind != RightBracket { return Err(ExpressionError.ExpectedCloseIndex()) }
        parsed = append_node(inner.nodes, node(Index, "[]", [root, inner.root]), inner.next + 1)
      }
    } else if found.kind == LeftParen and tree.kind == IdentifierExpr {
      cursor = cursor + 1
      var arguments: List[Int] = []
      var call_nodes = parsed.nodes
      if tokens[cursor].kind != RightParen {
        while true {
          let argument = binary(tokens, cursor, 1, call_nodes)?
          call_nodes = argument.nodes
          arguments = arguments.push(argument.root)
          cursor = argument.next
          if tokens[cursor].kind == RightParen { break }
          if tokens[cursor].kind != Comma { return Err(ExpressionError.ExpectedCallSeparator()) }
          cursor = cursor + 1
        }
      }
      parsed = append_node(call_nodes, node(Call, tree.text, arguments), cursor + 1)
    } else {
      return Ok(parsed)
    }
  }
}

pure unary(tokens: List[Token], start: Int, nodes: List[ExprNode]) -> Result[Parsed, ExpressionError] {
  if tokens[start].kind == Bang {
    let operand = unary(tokens, start + 1, nodes)?
    return Ok(append_node(operand.nodes, node(Not, "!", [operand.root]), operand.next))
  }
  postfix(tokens, start, nodes)
}

pure binary(tokens: List[Token], start: Int, minimum: Int, nodes: List[ExprNode]) -> Result[Parsed, ExpressionError] {
  var left = unary(tokens, start, nodes)?
  while let Op(op) = tokens[left.next].kind {
    let cursor = left.next
    let level = precedence(op)
    if level < minimum { break }
    let right = binary(tokens, cursor + 1, level + 1, left.nodes)?
    let kind = if op in [OrOp, AndOp] { Binary } else { Compare }
    left = append_node(right.nodes, node(kind, tokens[cursor].text, [left.root, right.root]), right.next)
  }
  Ok(left)
}

## Parse a single expression or return the source-offset diagnostic.
export pure parse(source: Str) -> Result[Expr, ExpressionError] {
  let tokens = lex(source)?
  if tokens.len() == 1 { return Err(ExpressionError.EmptyExpression()) }
  let parsed = binary(tokens, 0, 1, [])?
  let found = tokens[parsed.next]
  if found.kind != End { return Err(unexpected(found)) }
  Ok(Expr(nodes: parsed.nodes, root: parsed.root))
}

pure describe_error(problem: ExpressionError) -> Str {
  match problem {
    ExpressionError.UnterminatedString {offset} => f"unterminated string at offset {offset}"
    ExpressionError.UnexpectedCharacter {character, offset} => f"unexpected character {model.repr(character)} at offset {offset}"
    ExpressionError.UnexpectedToken {text, offset} => f"unexpected {model.repr(text)} at offset {offset}"
    ExpressionError.ExpectedCloseParen => "expected ')'"
    ExpressionError.UnexpectedEnd => "unexpected end of expression"
    ExpressionError.ExpectedProperty {offset} => if let at = offset { f"expected property after '.' at offset {at}" } else { "expected property after '.'" }
    ExpressionError.ExpectedCloseWildcard => "expected ']' after '[*'"
    ExpressionError.ExpectedCloseIndex => "expected ']'"
    ExpressionError.ExpectedCallSeparator => "expected ',' or ')' in call"
    ExpressionError.EmptyExpression => "empty expression"
  }
}

pure closing(text: Str, start: Int) -> Int {
  var cursor = start
  var quote = ""
  let length = text.byte_len()
  while cursor < length {
    let char = text.byte_at(cursor)
    if quote == "'" and char == 39 and cursor + 1 < length and text.byte_at(cursor + 1) == 39 {
      cursor = cursor + 2
      continue
    }
    if quote == "\"" and char == 92 and cursor + 1 < length {
      cursor = cursor + 2
      continue
    }
    if quote != "" {
      if (quote == "'" and char == 39) or (quote == "\"" and char == 34) { quote = "" }
    } else if char == 39 {
      quote = "'"
    } else if char == 34 {
      quote = "\""
    } else if char == 125 and cursor + 1 < length and text.byte_at(cursor + 1) == 125 {
      return cursor
    }
    cursor = cursor + 1
  }
  -1
}

pure scan(text: Str) -> Scan {
  var found: List[Interpolation] = []
  var missing: List[Int] = []
  var cursor = 0
  while cursor < text.byte_len() {
    if let offset = text.byte_slice(cursor).find(r"""${{""") {
      let start = cursor + offset
      let end = closing(text, start + 3)
      if end < 0 {
        missing = missing.push(start)
        cursor = start + 3
      } else {
        found = found.push(Interpolation(inner: text.byte_slice(start + 3, end - start - 3), start: start, end: end + 2))
        cursor = end + 2
      }
    } else {
      break
    }
  }
  Scan(expressions: found, missing: missing)
}

## Return the complete interpolations in a scalar.
export pure inners(text: Str) -> List[Str] {
  [item.inner for item in scan(text).expressions]
}

## Test if the scalar consists of a single complete interpolation.
export pure whole(text: Str) -> Bool {
  let found = scan(text.trim())
  found.missing.is_empty() and found.expressions.len() == 1 and
    found.expressions[0].start == 0 and found.expressions[0].end == text.trim().byte_len()
}

## Return property names from root to leaf, marking indexes and wildcard dereferences.
export pure chain(expression: Expr, start: Int) -> List[Str] {
  var current = expression.nodes[start]
  var parts: List[Str] = []
  while current.kind in [Property, Index, Dereference] {
    let name = if current.kind == Index { "<index>" } else { current.text }
    parts = [name] + parts
    if current.children.is_empty() { return parts }
    current = expression.nodes[current.children[0]]
  }
  if current.kind == IdentifierExpr { return [current.text] + parts }
  parts
}

pure context(docs: List[model.Document]) -> Context {
  var jobs: List[Str] = []
  var needs: Map[List[Str]] = {}
  var steps: Map[List[Str]] = {}
  var matrices: List[Str] = []
  var matrix_keys: Map[List[Str]] = {}
  var inputs: List[Str] = []
  for doc in docs {
    jobs = jobs + model.keys(doc, model.get(doc, doc[0], "jobs"))
    for entry in model.jobs(doc) {
      let job = entry.value
      let id = entry.key.text
      let need = model.get(doc, job, "needs")
      if need.kind == "scalar" and need.text != "" {
        needs = needs.set(id, [need.text])
      } else if need.kind == "sequence" {
        needs = needs.set(id, [item.text for item in model.items(doc, need) if item.kind == "scalar" and item.text != ""])
      }
      let matrix = model.get(doc, model.get(doc, job, "strategy"), "matrix")
      if matrix.kind != "" { matrices = matrices.push(id) }
      if matrix.kind == "mapping" {
        var names: List[Str] = []
        var dynamic_include = false
        for pair in model.pairs(doc, matrix) {
          if pair.key.kind != "scalar" { continue }
          if pair.key.text == "include" {
            if pair.value.kind == "sequence" {
              for item in model.items(doc, pair.value) { names = names + model.keys(doc, item) }
            } else if pair.value.kind == "scalar" and whole(pair.value.text) {
              dynamic_include = true
            }
          } else if pair.key.text != "exclude" {
            names = names.push(pair.key.text)
          }
        }
        if !dynamic_include { matrix_keys = matrix_keys.set(id, names) }
      }
      if model.get(doc, job, "steps").kind == "sequence" {
        let ids = [model.get(doc, step, "id") for step in model.step_mappings(doc, job)]
        steps = steps.set(id, [item.text for item in ids if item.kind == "scalar" and item.text != ""])
      }
    }
    for event in model.pairs(doc, model.get(doc, doc[0], "on")) {
      if event.key.kind == "scalar" and event.key.text in ["workflow_call", "workflow_dispatch"] {
        inputs = inputs + model.keys(doc, model.get(doc, event.value, "inputs"))
      }
    }
  }
  Context(jobs: jobs, needs: needs, steps: steps, matrices: matrices, matrix_keys: matrix_keys, inputs: inputs)
}

type Violation = {rule: rules.Rule, message: Str}
enum Semantic { Valid, Unsupported, Invalid(Violation) }

pure semantic_error(message: Str, rule: rules.Rule = .UndefinedProperty) -> Semantic {
  Invalid(Violation(rule: rule, message: message))
}

pure semantic(expression: Expr, start: Int, ctx: Context, job: Str) -> Semantic {
  let tree = expression.nodes[start]
  if tree.kind == Call {
    let arity = match tree.text.lower() {
      "contains" | "startswith" | "endswith" => [2, 2]
      "format" | "hashfiles" => [1, -1]
      "join" => [1, 2]
      "tojson" | "fromjson" => [1, 1]
      "success" | "failure" | "cancelled" | "always" => [0, 0]
      else => []
    }
    if arity.is_empty() { return Valid }
    let size = tree.children.len()
    if size < arity[0] or (arity[1] >= 0 and size > arity[1]) {
      let upper = if arity[1] < 0 { "None" } else { f"{arity[1]}" }
      let limits = if arity[0] == arity[1] { f"{arity[0]}" } else { f"{arity[0]}..{upper}" }
      return semantic_error(f"function '{tree.text}' expects {limits} argument(s), got {size}", rule: .InvalidExpression)
    }
  } else if tree.kind in [Property, Index, Dereference] {
    let parts = chain(expression, start)
    let root = parts[0].lower()
    if !(root in CONTEXTS) {
      var base = tree
      while base.kind in [Property, Index, Dereference] and !base.children.is_empty() { base = expression.nodes[base.children[0]] }
      return if base.kind == IdentifierExpr { Unsupported } else { Valid }
    }
    if tree.kind == Dereference { return Unsupported }
    if parts.len() < 2 { return Valid }
    let member = parts[1]
    if root == "needs" and !ctx.jobs.is_empty() {
      if !(member in ctx.jobs) { return semantic_error(f"unknown job '{member}' in 'needs' context") }
      if !(member in (ctx.needs.get(job) ?? [])) {
        return semantic_error(f"job '{member}' is not a dependency in 'needs' context")
      }
    }
    if root == "matrix" {
      if job in ctx.matrix_keys.keys() and !(member in (ctx.matrix_keys.get(job) ?? [])) {
        return semantic_error(f"unknown matrix key '{member}'")
      }
      if !ctx.jobs.is_empty() and !(job in ctx.matrices) {
        return semantic_error(f"matrix context is unavailable in job '{job}'")
      }
    }
    if root == "steps" and job in ctx.steps.keys() and !(member in (ctx.steps.get(job) ?? [])) {
      return semantic_error(f"unknown step '{member}'")
    }
    if root == "inputs" and !ctx.inputs.is_empty() and !(member in ctx.inputs) {
      return semantic_error(f"unknown input '{member}'", rule: .InvalidExpression)
    }
    return Valid
  }
  for child in tree.children {
    let result = semantic(expression, child, ctx, job)
    if result != Valid { return result }
  }
  Valid
}

pure scalars(doc: model.Document, start: Int) -> List[YamlNode] {
  var pending = [start]
  var visited: List[Int] = []
  var found: List[YamlNode] = []
  while !pending.is_empty() {
    let index = pending[-1]
    pending = pending[..-1]
    let value = doc[index]
    if value.kind == "scalar" {
      if r"""${{""" in value.text { found = found.push(value) }
    } else if !(index in visited) {
      visited = visited.push(index)
      pending = pending + [pair.value for pair in value.entries] + value.items
    }
  }
  found
}

pure findings_for(values: List[YamlNode], ctx: Context, job: Str) -> List[rules.Diagnostic] {
  var findings: List[rules.Diagnostic] = []
  for value in values {
    let parsed = scan(value.text)
    var previous = 0
    var line = value.line
    let starts = (parsed.missing + [item.start for item in parsed.expressions]) |> sort()
    for start in starts {
      let preceding = value.text.byte_slice(previous, start - previous).split("\n")
      line = line + preceding.len() - 1
      if start in parsed.missing {
        let column = if preceding.len() == 1 { value.text.byte_slice(0, start).count_chars() + 1 } else { preceding[-1].count_chars() + 1 }
        findings = findings.push(rules.report({line: line, column: column}, .ExpressionSyntax, "missing closing '}}' in expression"))
        previous = start + 3
      } else {
        for item in parsed.expressions {
          if item.start == start { previous = item.end }
        }
      }
    }
    for item in parsed.expressions {
      let prefix = r"""invalid expression ${{ """ + item.inner.trim() + " }}: "
      match parse(item.inner) {
        Err(problem) => { findings = findings.push(rules.report(value, .ExpressionSyntax, prefix + describe_error(problem))) }
        Ok(tree) => {
          if let Invalid(issue) = semantic(tree, tree.root, ctx, job) {
            findings = findings.push(rules.report(value, issue.rule, prefix + issue.message))
          }
        }
      }
    }
  }
  findings
}

## Check expression syntax and statically known contexts in every document.
export pure findings(docs: List[model.Document]) -> List[rules.Diagnostic] {
  let ctx = context(docs)
  var out: List[rules.Diagnostic] = []
  for doc in docs {
    let root = doc[0]
    if model.get(doc, root, "jobs").kind != "mapping" {
      out = out + findings_for(scalars(doc, 0), ctx, "")
      continue
    }
    let jobs = [pair.value for pair in root.entries if doc[pair.key].kind == "scalar" and doc[pair.key].text == "jobs"][0]
    for pair in doc[jobs].entries {
      let name = doc[pair.key]
      if name.kind == "scalar" and doc[pair.value].kind == "mapping" {
        out = out + findings_for(scalars(doc, pair.value), ctx, name.text)
      }
    }
    for pair in root.entries {
      if !(doc[pair.key].kind == "scalar" and doc[pair.key].text == "jobs") {
        out = out + findings_for(scalars(doc, pair.value), ctx, "")
      }
    }
  }
  out
}
