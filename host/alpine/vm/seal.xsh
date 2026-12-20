##! Seal or examine the filesystems of a disk that another system has mounted at ROOT. Usage: seal.xsh erase|examine ROOT

use sealed

proc main() -> Result[Unit, Error] {
  let root = fp"{args[1]}"
  match args[0] {
    "erase" => sealed.erase(root)
    "examine" => {
      let found = sealed.findings(root)?
      if !found.is_empty() { return Err(sealed.SealError.Unsealed(f"the disk still holds:\n{found.join("\n")}")) }
      Ok()
    }
    else => Err(sealed.SealError.Invalid(f"unknown command {args[0]}"))
  }
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"seal: {failure.message}"
    exit 1
  }
}
