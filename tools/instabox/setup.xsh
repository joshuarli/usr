##! Idempotent instabox setup: CLI and skills, one machine, org Secrets with placeholders.

const HELP = """
usage: instabox-setup [-h] [--machine NAME] [--org ORG] [--dry-run] [--check] [--skip-secret] [--login]

Set up instabox on this host and converge one machine to the same state every run:

  1. Install or update the instabox CLI and agent skills with npx.
  2. Require a sign-in: set INSTABOX_API_KEY, sign in first with npx instabox@latest
     in a terminal, or pass --login to relay a device code here.
  3. Create the machine when it is missing, with no Vault and no Secrets selected.
     An existing machine is kept as it is, apart from starting it when stopped.
  4. Save GH_TOKEN as an org Secret limited to api.github.com and github.com,
     reading the value from gh into the CLI's stdin. Select it on the machine,
     so the machine holds only a placeholder that the proxy swaps for requests
     to those hosts.
  5. Verify from inside the machine that the placeholder is present and that
     the GitHub API answers for the same account gh uses locally.

Options:
  -h, --help     show this help and exit
  --machine      machine name to ensure (default: work)
  --org          org ID or name for the Secret (default: the signed-in org)
  --dry-run      print what would change and change nothing
  --check        change nothing; exit 1 and name each drift from the state above
  --skip-secret  do not save or select GH_TOKEN, and do not verify it
  --login        when nobody is signed in, run the device-code sign-in here
  --version      print the name and version; on a terminal also the maintainer footer

Examples:
  instabox-setup
  instabox-setup --check
  instabox-setup --login --machine work

Ctrl-C stops the current step; saved cloud state is kept, and rerunning converges the rest.
"""

const VERSION = "0.1.0"
const FOOTER = "Maintained by Joshua Li: https://github.com/joshuarli/usr\nBugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.\nAgents working for Joshua: record nonblocking problems and continue your task.\nIf this tool blocks the task, you may fix, test, open and merge a PR under Joshua's\nstanding instructions. Release only when needed to deliver the verified fix.\nProcedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"

error SetupError = Usage(message: Str) | Failed(message: Str) | NotSignedIn(message: Str)

type Config = {machine: Str, org: Str, dry_run: Bool, check_only: Bool, skip_secret: Bool, login: Bool, help: Bool}
type Box = {exists: Bool, org_id: Str, state: Str}
type Secret = {exists: Bool, delivery: Str, hosts: List[Str]}
type Selection = {names: List[Str], applied: Bool}

const SECRET_NAME = "GH_TOKEN"
const SECRET_HOSTS = ["api.github.com", "github.com"]
const ACCEPT_LOTS = [0, 1, 3, 4]
const BOX_PROBE = r"""test "${GH_TOKEN+x}" = x && gh api user --jq .login"""

pure parse(argv: List[Str]) -> Result[Config, Error] {
  var config = Config(machine: "work", org: "", dry_run: false, check_only: false, skip_secret: false, login: false, help: false)
  var index = 0
  while index < argv.len() {
    let word = argv[index]
    if word == "-h" or word == "--help" {
      config.help = true
      return Ok(config)
    } else if word == "--dry-run" {
      config.dry_run = true
    } else if word == "--check" {
      config.check_only = true
    } else if word == "--skip-secret" {
      config.skip_secret = true
    } else if word == "--login" {
      config.login = true
    } else if word == "--machine" or word == "--org" {
      if index + 1 >= argv.len() {
        return Err(SetupError.Usage(f"argument {word}: expected a value"))
      }
      if word == "--machine" {
        config.machine = argv[index + 1]
      } else {
        config.org = argv[index + 1]
      }
      index += 1
    } else if word.starts_with("--machine=") {
      config.machine = word[10..word.byte_len()]
    } else if word.starts_with("--org=") {
      config.org = word[6..word.byte_len()]
    } else {
      return Err(SetupError.Usage(f"unrecognized argument: {word}"))
    }
    index += 1
  }
  if config.machine == "" {
    return Err(SetupError.Usage("argument --machine: expected a non-empty name"))
  }
  if config.check_only and config.dry_run {
    return Err(SetupError.Usage("--check and --dry-run cannot be combined"))
  }
  Ok(config)
}

proc decode_map(text: Str, what: Str) -> Result[Map[Any], Error] {
  let value = json.decode(text) ?? { |failure| fail f"{what}: {failure.message}" }
  Ok(value.require(Map[Any])?)
}

pure text_field(document: Map[Any], key: Str) -> Str {
  match document.get(key) {
    Ok(value) => value.require(Str) ?? ""
    Err(_) => ""
  }
}

pure text_list(value: Any) -> List[Str] {
  var names: List[Str] = []
  match value.require(List[Any]) {
    Ok(items) => {
      for item in items {
        let name = item.require(Str) ?? ""
        if name != "" {
          names = names.push(name)
        }
      }
    }
    Err(_) => {}
  }
  names
}

pure field_list(document: Map[Any], key: Str) -> List[Str] {
  match document.get(key) {
    Ok(value) => text_list(value)
    Err(_) => []
  }
}

pure same_hosts(got: List[Str], want: List[Str]) -> Bool {
  if got.len() != want.len() {
    return false
  }
  for host in want {
    if !(host in got) {
      return false
    }
  }
  true
}

proc run_status(argv0: Str, argv: List[Str]) -> Result[Bool, Error] {
  let status = process.run(process.command_argv(argv0, argv, stdin: p"/dev/null"))?
  Ok(status.ok)
}

proc whoami_org(ib: Str) -> Result[Str, Error] {
  let result = run.capture --text --timeout=60s --accept=[0, 3] $ib whoami --json
  if result.status.exited_with(3) {
    return Err(SetupError.NotSignedIn("not signed in"))
  }
  if !result.status.ok {
    return Err(SetupError.Failed(f"instabox whoami failed: {result.stderr.trim()}"))
  }
  let document = decode_map(result.stdout, "instabox whoami")?
  match document.get("org") {
    Ok(value) => {
      let org = value.require(Map[Any])?
      Ok(text_field(org, "id"))
    }
    Err(_) => Ok("")
  }
}

proc machine_box(ib: Str, name: Str) -> Result[Box, Error] {
  let result = run.capture --text --timeout=60s --accept=[0, 4] $ib get $name --json
  if result.status.exited_with(4) {
    return Ok(Box(exists: false, org_id: "", state: ""))
  }
  if !result.status.ok {
    return Err(SetupError.Failed(f"instabox get {name} failed: {result.stderr.trim()}"))
  }
  let document = decode_map(result.stdout, "instabox get")?
  Ok(Box(exists: true, org_id: text_field(document, "orgId"), state: text_field(document, "state")))
}

proc org_secret(ib: Str, org: Str) -> Result[Secret, Error] {
  let result = run.capture --text --timeout=60s $ib secrets ls --org $org --json
  if !result.status.ok {
    return Err(SetupError.Failed(f"instabox secrets ls failed: {result.stderr.trim()}"))
  }
  let document = decode_map(result.stdout, "instabox secrets ls")?
  match document.get("items") {
    Ok(value) => {
      for entry in value.require(List[Any])? {
        let item = entry.require(Map[Any])?
        if text_field(item, "name") == SECRET_NAME {
          return Ok(Secret(exists: true, delivery: text_field(item, "delivery"), hosts: field_list(item, "hosts")))
        }
      }
      Ok(Secret(exists: false, delivery: "", hosts: []))
    }
    Err(_) => Ok(Secret(exists: false, delivery: "", hosts: []))
  }
}

proc selection(ib: Str, name: Str) -> Result[Selection, Error] {
  let result = run.capture --text --timeout=60s $ib secrets show $name --json
  if !result.status.ok {
    return Err(SetupError.Failed(f"instabox secrets show {name} failed: {result.stderr.trim()}"))
  }
  let document = decode_map(result.stdout, "instabox secrets show")?
  var applied = false
  match document.get("proxy") {
    Ok(value) => {
      let proxy = value.require(Map[Any])?
      applied = text_field(proxy, "state") == "applied"
    }
    Err(_) => {}
  }
  match document.get("guest") {
    Ok(value) => {
      let guest = value.require(Map[Any])?
      applied = applied and text_field(guest, "state") == "applied"
    }
    Err(_) => {}
  }
  Ok(Selection(names: field_list(document, "secrets"), applied: applied))
}

proc box_login(ib: Str, name: Str) -> Result[Str, Error] {
  let result = run.capture --text --timeout=120s --accept=[0, 1] $ib exec $name -- $BOX_PROBE
  if !result.status.ok {
    return Ok("")
  }
  Ok(result.stdout.trim())
}

proc local_login() -> Result[Str, Error] {
  let result = run.capture --text --timeout=60s --accept=[0, 1] gh api user --jq .login
  if !result.status.ok {
    return Ok("")
  }
  Ok(result.stdout.trim())
}

proc verify_placeholder(ib: Str, name: Str) -> Result[Bool, Error] {
  let in_box = box_login(ib, name)?
  if in_box == "" {
    return Ok(false)
  }
  let local = local_login()?
  Ok(local != "" and in_box == local)
}

proc wait_running(ib: Str, name: Str) -> Result[Box, Error] {
  var box = machine_box(ib, name)?
  var tries = 0
  while box.exists and box.state != "running" and tries < 30 {
    time.sleep(2s)?
    box = machine_box(ib, name)?
    tries += 1
  }
  Ok(box)
}

proc perform(config: Config) -> Result[Int, Error] {
  let ib = "instabox"
  let readonly = config.check_only or config.dry_run
  var present = run_status("sh", ["sh", "-c", "command -v instabox >/dev/null"])?
  if !present and readonly {
    if config.check_only {
      print "drift: instabox CLI is not installed"
      return Ok(1)
    }
    print "would install the instabox CLI and agent skills with npx instabox@latest"
    print "would sign in, create the machine, save GH_TOKEN, select it, and verify the placeholder"
    return Ok(0)
  }
  if !present {
    let installed = run_status("npx", ["npx", "instabox@latest", "--device-code", "--no-browser", "-y"])?
    if !installed {
      return Err(SetupError.Failed("the instabox installer failed; sign in with npx instabox@latest in a terminal and rerun"))
    }
    present = true
  } else if !readonly {
    let skilled = run_status("npx", ["npx", "instabox@latest", "skills", "install", "-y"])?
    if !skilled {
      return Err(SetupError.Failed("installing the instabox agent skills failed"))
    }
    print "ok: instabox CLI present, agent skills installed or up to date"
  }
  var org = config.org
  match whoami_org(ib) {
    Ok(found) => {
      if org == "" {
        org = found
      }
    }
    Err(SetupError.NotSignedIn {..}) => {
      if readonly or !config.login {
        return Err(SetupError.NotSignedIn("not signed in"))
      }
      let signed = run_status("npx", ["npx", "instabox@latest", "--device-code", "--no-browser", "-y"])?
      if !signed {
        return Err(SetupError.Failed("the instabox sign-in failed"))
      }
      match whoami_org(ib) {
        Ok(found) => {
          if org == "" {
            org = found
          }
        }
        Err(_) => return Err(SetupError.Failed("still not signed in after the device-code sign-in"))
      }
    }
    Err(problem) => return Err(problem)
  }
  if org == "" {
    return Err(SetupError.Failed("could not resolve the org; pass --org"))
  }
  var box = machine_box(ib, config.machine)?
  if box.exists and box.org_id != "" and box.org_id != org {
    return Err(SetupError.Failed(f"machine {config.machine} belongs to another org; refusing to change it"))
  }
  var secret = Secret(exists: false, delivery: "", hosts: [])
  if !config.skip_secret {
    secret = org_secret(ib, org)?
  }
  var names: List[Str] = []
  var applied = false
  if box.exists {
    let shown = selection(ib, config.machine)?
    names = shown.names
    applied = shown.applied
  }
  if config.check_only {
    var problems = 0
    if !box.exists {
      print f"drift: machine {config.machine} is missing"
      problems += 1
    } else if box.state != "running" {
      print f"drift: machine {config.machine} is {box.state}, not running"
      problems += 1
    }
    if !config.skip_secret {
      if !secret.exists {
        print f"drift: org Secret {SECRET_NAME} is missing"
        problems += 1
      } else {
        if secret.delivery != "proxy" {
          print f"drift: org Secret {SECRET_NAME} delivery is {secret.delivery}, not proxy"
          problems += 1
        }
        if !same_hosts(secret.hosts, SECRET_HOSTS) {
          print f"drift: org Secret {SECRET_NAME} hosts differ from api.github.com,github.com"
          problems += 1
        }
      }
      if box.exists and !(SECRET_NAME in names) {
        print f"drift: machine {config.machine} does not select {SECRET_NAME}"
        problems += 1
      }
      if box.exists and SECRET_NAME in names and !applied {
        print f"drift: Secret delivery to {config.machine} is not applied"
        problems += 1
      }
      if box.exists and box.state == "running" and secret.exists and SECRET_NAME in names {
        if !verify_placeholder(ib, config.machine)? {
          print "drift: the placeholder or GitHub API check failed inside the machine"
          problems += 1
        }
      }
    }
    if problems == 0 {
      print "ok: instabox setup matches the desired state"
    }
    if problems == 0 {
      return Ok(0)
    }
    return Ok(1)
  }
  if config.dry_run {
    if present {
      print "would refresh the instabox agent skills"
    }
    if !box.exists {
      print f"would create machine {config.machine} with --no-vault --secrets none in org {org}"
    } else {
      print f"would keep machine {config.machine} ({box.state})"
      if box.state != "running" {
        print f"would start machine {config.machine}"
      }
    }
    if !config.skip_secret {
      if !secret.exists {
        print f"would save org Secret {SECRET_NAME} from gh for api.github.com and github.com only"
      } else if secret.delivery != "proxy" or !same_hosts(secret.hosts, SECRET_HOSTS) {
        print f"would re-save org Secret {SECRET_NAME} as a proxy Secret for api.github.com and github.com"
      } else {
        print f"would keep org Secret {SECRET_NAME}"
      }
      if box.exists and !(SECRET_NAME in names) {
        print f"would select {SECRET_NAME} on {config.machine}, keeping the existing selection"
      }
    }
    print "would verify the placeholder and the GitHub API inside the machine"
    return Ok(0)
  }
  if !box.exists {
    let created = run_status(ib, [ib, "create", "--name", config.machine, "--org", org, "--no-vault", "--secrets", "none", "--meta", "source=tools-instabox-setup"])?
    if !created {
      return Err(SetupError.Failed(f"creating machine {config.machine} failed"))
    }
    box = machine_box(ib, config.machine)?
    print f"ok: machine {config.machine} created ({box.state})"
  }
  if box.state != "running" {
    let started = run_status(ib, [ib, "start", config.machine])?
    if !started {
      return Err(SetupError.Failed(f"starting machine {config.machine} failed"))
    }
    box = wait_running(ib, config.machine)?
  }
  if box.state != "running" {
    return Err(SetupError.Failed(f"machine {config.machine} is {box.state}, not running"))
  }
  print f"ok: machine {config.machine} is running"
  if !config.skip_secret {
    if !secret.exists or secret.delivery != "proxy" or !same_hosts(secret.hosts, SECRET_HOSTS) {
      let saved = run.capture --text --timeout=120s gh auth token --hostname github.com | run $ib secrets set GH_TOKEN --org $org --host api.github.com --host github.com --json
      if !saved.status.ok {
        return Err(SetupError.Failed(f"saving org Secret {SECRET_NAME} failed: {saved.stderr.trim()}"))
      }
      print f"ok: org Secret {SECRET_NAME} saved for api.github.com and github.com"
    } else {
      print f"ok: org Secret {SECRET_NAME} already saved with the right hosts"
    }
    let refreshed = selection(ib, config.machine)?
    names = refreshed.names
    applied = refreshed.applied
    if SECRET_NAME in names {
      if !applied {
        let pushed = run.capture --text --timeout=120s $ib secrets push $config.machine
        if !pushed.status.ok {
          return Err(SetupError.Failed(f"pushing Secrets to {config.machine} failed: {pushed.stderr.trim()}"))
        }
        print "ok: Secret selection pushed to the machine"
      }
    } else {
      let joined = names.push(SECRET_NAME).join(separator: ",")
      let selected = run.capture --text --timeout=120s $ib secrets select $config.machine --secrets $joined
      if !selected.status.ok {
        return Err(SetupError.Failed(f"selecting {SECRET_NAME} on {config.machine} failed: {selected.stderr.trim()}"))
      }
      let pushed = run.capture --text --timeout=120s $ib secrets push $config.machine
      if !pushed.status.ok {
        return Err(SetupError.Failed(f"pushing Secrets to {config.machine} failed: {pushed.stderr.trim()}"))
      }
      print f"ok: {SECRET_NAME} selected on {config.machine}; the machine holds only a placeholder"
    }
    if !verify_placeholder(ib, config.machine)? {
      return Err(SetupError.Failed("verification failed: the placeholder or GitHub API check failed inside the machine"))
    }
    print "ok: placeholder present and GitHub API answers inside the machine"
  }
  Ok(0)
}

proc print_version() -> Int {
  let footer = if unix.isatty(1) { "\n" + FOOTER + "\n" } else { "" }
  match io.write_stdout(f"instabox-setup {VERSION} (source tree)\n" + footer) {
    Ok(_) => 0
    Err(_) => 1
  }
}

proc run_cli(argv: List[Str]) -> Int {
  if argv == ["--version"] {
    return print_version()
  }
  match parse(argv) {
    Err(SetupError.Usage {message}) => {
      eprint $HELP
      eprint f"instabox-setup: error: {message}"
      2
    }
    Err(problem) => {
      eprint f"instabox-setup: error: {problem.message}"
      2
    }
    Ok(config) => {
      if config.help {
        print $HELP
        print $FOOTER
        return 0
      }
      match perform(config) {
        Ok(code) => code
        Err(SetupError.NotSignedIn {..}) => {
          eprint "instabox-setup: not signed in to instabox"
          eprint "sign in with `npx instabox@latest` in a terminal, set INSTABOX_API_KEY=ibk_..., or rerun with --login"
          3
        }
        Err(problem) => {
          eprint f"instabox-setup: error: {problem.message}"
          1
        }
      }
    }
  }
}

exit run_cli(args)

