##! Install a Pi release under the offline URL map the caller sets; the child process of test_xsh_pi_release_install, since XSH cannot set the environment of its own process.

use sync_pi

proc operate(words: List[Str]) -> Result[Int, Error] {
  if words.len() == 5 and words[0] == "install" {
    let pin = sync_pi.load_pin(Path(words[2]))?
    let release = sync_pi.install_release(Path(words[1]), pin, words[3], Path(words[4]))?
    print release.display()
    return Ok(0)
  }
  eprint "usage: test_xsh_pi_release_driver install PREFIX PIN TARGET CACHE"
  Ok(2)
}

let code = operate(args) ?? { |failure|
  eprint $failure.message
  1
}
exit code
