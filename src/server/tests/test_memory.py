import ctypes

from holo import memory


class Libc:
    def __init__(self, answer: int = 1) -> None:
        self.calls: list[tuple[int, int]] = []
        self.answer = answer

    def mallopt(self, parameter: int, value: int) -> int:
        self.calls.append((parameter, value))
        return self.answer


def on_linux(monkeypatch, libc: object) -> None:
    monkeypatch.setattr(memory.sys, "platform", "linux")
    monkeypatch.delenv("MALLOC_ARENA_MAX", raising=False)
    monkeypatch.setattr(memory.ctypes, "CDLL", lambda _name: libc)


def test_linux_caps_mallocs_arenas_at_two(monkeypatch):
    libc = Libc()
    on_linux(monkeypatch, libc)

    assert memory.limit_arenas()
    assert libc.calls == [(-8, 2)]


def test_an_arena_limit_already_in_the_environment_is_left_alone(monkeypatch):
    libc = Libc()
    on_linux(monkeypatch, libc)
    monkeypatch.setenv("MALLOC_ARENA_MAX", "4")

    assert not memory.limit_arenas()
    assert libc.calls == []


def test_a_libc_without_mallopt_or_refusing_it_changes_nothing(monkeypatch):
    on_linux(monkeypatch, object())  # musl: no mallopt
    assert not memory.limit_arenas()

    on_linux(monkeypatch, Libc(answer=0))
    assert not memory.limit_arenas()


def test_no_libc_to_load_changes_nothing(monkeypatch):
    on_linux(monkeypatch, None)

    def missing(_name):
        raise OSError("no libc")

    monkeypatch.setattr(memory.ctypes, "CDLL", missing)
    assert not memory.limit_arenas()


def test_macos_and_windows_are_left_alone(monkeypatch):
    for platform in ("darwin", "win32"):
        monkeypatch.setattr(memory.sys, "platform", platform)
        assert not memory.limit_arenas()
    assert ctypes.CDLL  # untouched
