##! sweep: clean package caches, stale project caches and Git repositories under the home directory.

use sweep_cli
use sweep_core

exit sweep_cli.execute(args, 0, sweep_core.plain_remove)
