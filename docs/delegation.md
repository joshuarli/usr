# Delegation

Historical: host selection now delegates to iac; the application keeps build, activation and rollback.

`make -C tailscale apply` and `sh host/setup-deploy` resolve `iac` through `IAC_ROOT` or `PATH` and require the `usr` scope before running the policy apply or the setup Worker deployment. Policy bytes, setup payload staging and the installers stay in this repository.
