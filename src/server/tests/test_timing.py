from holo.timing import StageTimer


def test_a_stage_run_beside_others_reports_what_it_takes_alone():
    timer = StageTimer()
    with timer("add-on kidney"):
        pass
    with timer("meshing"):
        pass
    timer.alone["add-on kidney"] = 12.345

    stages = timer.report()["stages"]

    assert stages["add-on kidney"]["alone_seconds"] == 12.35
    assert "alone_seconds" not in stages["meshing"]
