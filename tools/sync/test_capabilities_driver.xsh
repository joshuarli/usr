##! Print sync_capabilities' doctor lines for test_xsh_capabilities.py.

use sync_capabilities

for line in sync_capabilities.unverified(Path(args[0]), Path(args[1]))? { print $line }
