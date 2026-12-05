"""Keep the XSH prepared-program cache of a test process out of the homes the tests build."""

import atexit
import os
import shutil
import tempfile


def pin() -> None:
    """Point XSH_PREPARED_CACHE at a private scratch directory unless the caller already chose one."""
    if "XSH_PREPARED_CACHE" in os.environ:
        return
    path = tempfile.mkdtemp(prefix="xsh-prepared-")
    atexit.register(shutil.rmtree, path, True)
    os.environ["XSH_PREPARED_CACHE"] = path
