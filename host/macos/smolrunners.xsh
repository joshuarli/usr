##! Provision the non-login smolrunners service identity on an approved Apple Silicon Mac.

## Whether a dscl user or group listing leaves the service name and ID free.
export pure vacant(listing: Str) -> Bool {
  !rx"(?m)^(_smolrunners\s|\S+\s+490\s*$)".matches(listing)
}

proc main(...argv: List[Str]) [process, fs, io, error] {
  let create = match argv {
    ["--check"] => false
    ["--create"] => true
    else => {
      fail "usage: smolrunners.xsh --check | --create"
    }
  }
  let host = run.text /usr/bin/uname -sm
  let supported = host.trim() == "Darwin arm64"
  if !supported {
    fail "requires an Apple Silicon Mac"
  }
  let users = run.text /usr/bin/dscl . -list /Users UniqueID
  let groups = run.text /usr/bin/dscl . -list /Groups PrimaryGroupID
  if !vacant(users) or !vacant(groups) {
    fail "refusing to adopt an existing account, group or numeric ID 490"
  }
  for directory in [Path("/private/var/db/smolrunners"), Path("/private/etc/smolrunners")] {
    match fs.stat(directory) {
      Err(is NotFound) => {}
      Err(error) => {
        return Err(error)
      }
      Ok(_) => fail f"refusing existing path {directory}"
    }
  }
  if !create {
    print "smolrunners: service identity and directories are available"
    return
  }
  let _ = run.text /usr/bin/sudo -n /usr/bin/dscl . -create /Groups/_smolrunners PrimaryGroupID 490
  let attributes: Map[Str] = {UserShell: "/usr/bin/false", IsHidden: "1", NFSHomeDirectory: "/private/var/db/smolrunners", PrimaryGroupID: "490", UniqueID: "490"}
  for {key: field, value} in attributes {
    let _ = run.text /usr/bin/sudo -n /usr/bin/dscl . -create /Users/_smolrunners $field $value
  }
  let _ = run.text /usr/bin/sudo -n /usr/bin/install -d -o _smolrunners -g _smolrunners -m 0700 /private/var/db/smolrunners
  let _ = run.text /usr/bin/sudo -n /usr/bin/install -d -o root -g _smolrunners -m 0750 /private/etc/smolrunners
  let uid = run.text /usr/bin/id -u _smolrunners
  if uid.trim() != "490" {
    fail "could not verify _smolrunners uid"
  }
  print "smolrunners: created service identity and private directories"
}
