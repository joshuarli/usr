# Delegation

Historical: host selection now delegates to iac; the application keeps build, activation and rollback.

`make -C tailscale apply` resolves `iac` through `IAC_ROOT` or `PATH` and requires the `usr` scope before running the policy apply. Policy bytes and the installers stay in this repository.
