##! Finds the state directory of a repository for the MCP server and takes a generation for its owner. It runs apart from the server because Git and other owners can make it wait.

use json_record as records
use lane_git
use owner_endpoint

proc prepare(cwd: Path, open: List[Str]) -> Result[Str, Error] {
  let directory = lane_git.writable_state_directory(cwd)?
  let generation = if directory.display() in open { null } else { owner_endpoint.take_generation(directory)? }
  json.encode({directory: directory.display(), generation})
}

match prepare(fp"{args[0]}", args[1..]) {
  Ok(prepared) => { print $prepared }
  Err(failure) => {
    io.write_stderr(f"subagent-bridge: Error: {failure.message}\n")?
    exit 1
  }
}
