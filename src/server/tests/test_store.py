import threading
from pathlib import Path

import pytest

from holo.jobs import store
from holo.models import Status

RECORD = store.RunRecord(job="0" * 32, status=Status.in_progress)


def test_status_can_be_saved_and_read_at_the_same_time(tmp_path):
    # Windows refuses to replace a file that is open: a status request during a save failed the job.
    store.write_run(tmp_path, RECORD)
    saved, unreadable = threading.Event(), []

    def read():
        while not saved.is_set():
            if store.read_run(tmp_path) is None:
                unreadable.append(1)

    reader = threading.Thread(target=read)
    reader.start()
    try:
        for _ in range(200):
            store.write_run(tmp_path, RECORD)
    finally:
        saved.set()
        reader.join()
    assert not unreadable
    assert [path.name for path in tmp_path.iterdir()] == [store.RUN]


@pytest.mark.parametrize("refusals", [2, store.REPLACE_TRIES])
def test_saving_waits_for_another_program_that_has_the_record_open(tmp_path, monkeypatch, refusals):
    store.write_run(tmp_path, RECORD)
    replace, refused, waits = Path.replace, [], []

    def busy(path, target):
        if len(refused) < refusals:
            refused.append(target)
            raise PermissionError(13, "Access is denied")
        return replace(path, target)

    monkeypatch.setattr(Path, "replace", busy)
    monkeypatch.setattr(store, "sleep", waits.append)
    done = RECORD.model_copy(update={"status": Status.done})
    if refusals < store.REPLACE_TRIES:
        store.write_run(tmp_path, done)
        assert store.read_run(tmp_path).status == Status.done
        assert waits == [0.05, 0.1]
    else:  # still open after every try: the error is reported and the old record kept
        with pytest.raises(PermissionError):
            store.write_run(tmp_path, done)
        assert store.read_run(tmp_path).status == Status.in_progress
    assert [path.name for path in tmp_path.iterdir()] == [store.RUN]
