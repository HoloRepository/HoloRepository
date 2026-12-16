"""How much freed memory the process keeps.

glibc's malloc gives threads that allocate at the same time their own arenas (up to 8 per core) and keeps memory freed
in each for reuse, so a server running many jobs, each with several threads (add-ons, meshing, I/O), holds more after
every job. 50 jobs in one process on cream (Linux, 48 cores), add-ons 3 at once: 28.6 GB held before the last ones,
peaks up to 35.5 GB; with 2 arenas set here at startup 15.8-17.5 GB held (two runs), peaks up to 25.1 GB, and the
same job times (48.4 and 48.4-48.8 s). MALLOC_ARENA_MAX=2 set before Python starts does better: 12.9 GB, peaks up to
20.1 GB.
"""

import ctypes
import ctypes.util
import os
import sys

M_ARENA_MAX = -8  # mallopt's parameter (malloc.h)
ARENAS = 2


def limit_arenas() -> bool:
    """Caps glibc's arenas at ARENAS for the threads that start allocating from now on, so call it before they start.
    False where there's no glibc (macOS, Windows, musl), it refuses, or MALLOC_ARENA_MAX is set (that one wins)."""
    if not sys.platform.startswith("linux") or "MALLOC_ARENA_MAX" in os.environ:
        return False
    try:
        libc = ctypes.CDLL(ctypes.util.find_library("c") or "libc.so.6")
    except OSError:
        return False
    mallopt = getattr(libc, "mallopt", None)
    return mallopt is not None and mallopt(M_ARENA_MAX, ARENAS) == 1
