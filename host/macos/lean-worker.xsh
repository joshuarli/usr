##! Privileged command worker for `macos lean`: reads one JSON argv per stdin line, runs it, and answers one JSON line; exits at end of input. Started through sudo by lean.start_worker.

use lean

match lean.worker_main() {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"lean-worker: {failure.message}"
    exit 1
  }
}
