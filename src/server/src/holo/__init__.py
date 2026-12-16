from holo.memory import limit_arenas

limit_arenas()  # first, before any thread (torch's, the server's) allocates: see holo.memory
