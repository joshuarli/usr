##! Bounded QMP exchanges over a connected Unix stream.
## Whether a lost response may hide a completed mutation.
export enum QmpRequestKind { QmpReadOnly, QmpMutation }
## A command or a pause in milliseconds between commands in one QMP session.
export enum QmpStep { QmpExecute(Str, Str, QmpRequestKind), QmpDelay(Int) }
## Protocol failures, command rejections, and uncertain mutation outcomes.
export error QmpError = Protocol(message: Str) | Rejected(message: Str) | Indeterminate(operation: Str)

type QmpFrame = {message: Any, pending: Bytes}
type QmpReply = {value: Any, pending: Bytes}

proc qmp_wait(fd: Int, event: Str, deadline: Int) -> Result[Unit, Error] {
  let remaining = deadline - time.monotonic()?
  return Err(QmpError.Protocol("QMP deadline expired")) when remaining <= 0
  let ready = unix.poll_fd(fd, [event], timeout_ms: (remaining + 999999) / 1000000)?
  return Err(QmpError.Protocol("QMP socket unavailable or timed out")) when !(event in ready)
  Ok()
}

proc qmp_frame(fd: Int, pending: Bytes, deadline: Int) -> Result[QmpFrame, Error] {
  var buffer = pending
  var scanned = 0
  loop {
    return Err(QmpError.Protocol("QMP deadline expired")) when time.monotonic()? >= deadline
    let endings = regex.find_bytes("\n", buffer.slice(scanned))?
    if !endings.is_empty() {
      let end = scanned + endings[0].start
      return Err(QmpError.Protocol("QMP frame exceeds 1 MiB")) when end > 1048576
      let message = json.decode(buffer.slice(0, end) as Str)?
      return Err(QmpError.Protocol("QMP deadline expired")) when time.monotonic()? >= deadline
      return {message, pending: buffer.slice(end + 1)}
    }
    return Err(QmpError.Protocol("QMP frame exceeds 1 MiB")) when buffer.len() > 1048576
    scanned = buffer.len()
    qmp_wait(fd, "readable", deadline)?
    let part = unix.read_fd(fd, 4096)?
    return Err(QmpError.Protocol("QMP socket closed")) when part.is_empty()
    buffer = bytes.concat([buffer, part])
  }
}

proc qmp_send(fd: Int, payload: Bytes, deadline: Int) -> Result[Unit, Error> {
  var offset = 0
  while offset < payload.len() {
    qmp_wait(fd, "writable", deadline)?
    let written = unix.write_fd(fd, payload.slice(offset))?
    return Err(QmpError.Protocol("QMP socket closed while writing")) when written == 0
    offset += written
  }
  Ok()
}

proc qmp_response(fd: Int, pending: Bytes, id: Int, deadline: Int) -> Result[QmpReply, Error> {
  var buffer = pending
  loop {
    let frame = qmp_frame(fd, buffer, deadline)?
    buffer = frame.pending
    let message = frame.message
    continue when json.get(message, ["event"], null) != null
    return Err(QmpError.Protocol("unexpected QMP response id")) when json.get(message, ["id"], null) != id
    let failure = json.get(message, ["error"], null)
    return Err(QmpError.Rejected(json.encode(failure)?)) when failure != null
    return {value: json.get(message, ["return"])?, pending: buffer}
  }
}

proc qmp_command(fd: Int, pending: Bytes, execute: Str, arguments: Any, id: Int, deadline: Int) -> Result[QmpReply, Error> {
  let request = json.encode({execute, arguments, id})? + "\n"
  qmp_send(fd, bytes.from_text(request), deadline)?
  qmp_response(fd, pending, id, deadline)
}

## Execute ordered steps on one Unix connection with a session deadline.
export proc qmp_run(socket: Path, steps: List[QmpStep], timeout_ms: Int) -> Result[Unit, Error> {
  return Err(QmpError.Protocol("QMP timeout must be positive")) when timeout_ms <= 0
  qmp_run_until(socket, steps, time.monotonic()? + timeout_ms * 1000000)
}

## Execute ordered steps before an absolute process-local monotonic deadline in nanoseconds.
export proc qmp_run_until(socket: Path, steps: List[QmpStep], deadline: Int) -> Result[Unit, Error> {
  let remaining = deadline - time.monotonic()?
  return Err(QmpError.Protocol("QMP deadline expired")) when remaining <= 0
  let fd = unix.connect_stream(socket, timeout: time.millis((remaining + 999999) / 1000000))?
  defer unix.close_fd(fd)
  let greeting = qmp_frame(fd, b"", deadline)?
  let _ = json.get(greeting.message, ["QMP"])?.require(Record)?
  let capabilities = qmp_command(fd, greeting.pending, "qmp_capabilities", {}, 1, deadline)?
  var pending = capabilities.pending
  var id = 2
  for step in steps {
    match step {
      QmpDelay(milliseconds) => {
        return Err(QmpError.Protocol("QMP delay exceeds deadline")) when milliseconds < 0 or milliseconds * 1000000 > deadline - time.monotonic()?
        time.sleep(time.millis(milliseconds))
      },
      QmpExecute(execute, arguments, kind) => {
        let decoded = json.decode(arguments)?
        match qmp_command(fd, pending, execute, decoded, id, deadline) {
          Ok(reply) => {
            pending = reply.pending
            id += 1
          },
          Err(QmpError.Rejected {message}) => return Err(QmpError.Rejected(message)),
          Err(failure) => {
            return Err(QmpError.Indeterminate(execute)) when kind == QmpMutation
            return Err(failure)
          },
        }
      },
    }
  }
  Ok()
}

## QMP key code for one character of typed text; `shift` for uppercase and symbols.
export pure qcode_of(ch: Str) -> Result[Str, Error> {
  match ch {
    "a" => Ok("a"), "b" => Ok("b"), "c" => Ok("c"), "d" => Ok("d"), "e" => Ok("e"),
    "f" => Ok("f"), "g" => Ok("g"), "h" => Ok("h"), "i" => Ok("i"), "j" => Ok("j"),
    "k" => Ok("k"), "l" => Ok("l"), "m" => Ok("m"), "n" => Ok("n"), "o" => Ok("o"),
    "p" => Ok("p"), "q" => Ok("q"), "r" => Ok("r"), "s" => Ok("s"), "t" => Ok("t"),
    "u" => Ok("u"), "v" => Ok("v"), "w" => Ok("w"), "x" => Ok("x"), "y" => Ok("y"),
    "z" => Ok("z"), "1" => Ok("1"), "2" => Ok("2"), "3" => Ok("3"), "4" => Ok("4"),
    "5" => Ok("5"), "6" => Ok("6"), "7" => Ok("7"), "8" => Ok("8"), "9" => Ok("9"),
    "0" => Ok("0"), "-" => Ok("minus"), "=" => Ok("equal"), "[" => Ok("bracket_left"),
    "]" => Ok("bracket_right"), "\\" => Ok("backslash"), ";" => Ok("semicolon"),
    "'" => Ok("apostrophe"), "," => Ok("comma"), "." => Ok("dot"), "/" => Ok("slash"),
    " " => Ok("spce"), "\t" => Ok("tab"), "\n" => Ok("ret"),
    else => Err(QmpError.Protocol(f"no qcode for character {ch}")),
  }
}

pure lower_of(ch: Str) -> Str {
  match ch {
    "A" => "a", "B" => "b", "C" => "c", "D" => "d", "E" => "e", "F" => "f",
    "G" => "g", "H" => "h", "I" => "i", "J" => "j", "K" => "k", "L" => "l",
    "M" => "m", "N" => "n", "O" => "o", "P" => "p", "Q" => "q", "R" => "r",
    "S" => "s", "T" => "t", "U" => "u", "V" => "v", "W" => "w", "X" => "x",
    "Y" => "y", "Z" => "z", else => "",
  }
}

## Steps to type one string on the guest keyboard, holding shift for capitals.
export pure type_steps(text: Str) -> Result[List[QmpStep], Error> {
  var steps: List[QmpStep] = []
  for index in range(text.count_chars()) {
    let ch = text[index..index + 1]
    let lower = lower_of(ch)
    let shifted = lower != ""
    let code = qcode_of(if shifted { lower } else { ch })?
    if shifted { steps += [.QmpExecute("input-send-event", json.encode({events: [{type: "key", data: {key: {type: "qcode", data: "shift"}, down: true}}]})?, QmpMutation)] }
    steps += [.QmpExecute("input-send-event", json.encode({events: [{type: "key", data: {key: {type: "qcode", data: code}, down: true}}]})?, QmpMutation)]
    steps += [.QmpDelay(40)]
    steps += [.QmpExecute("input-send-event", json.encode({events: [{type: "key", data: {key: {type: "qcode", data: code}, down: false}}]})?, QmpMutation)]
    if shifted { steps += [.QmpExecute("input-send-event", json.encode({events: [{type: "key", data: {key: {type: "qcode", data: "shift"}, down: false}}]})?, QmpMutation)] }
    steps += [.QmpDelay(40)]
  }
  Ok(steps)
}

## Capture a guest screenshot through QMP.
export proc screendump(socket: Path, output: Path, timeout_ms: Int = 30000) -> Result[Unit, Error> {
  qmp_run(socket, [.QmpExecute("screendump", json.encode({filename: output.display()})?, QmpReadOnly)], timeout_ms)
}
