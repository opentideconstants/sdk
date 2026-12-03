"""Nullable lookups through real SDK runner processes (no fake SDK).

The Python runner runs by default. OTC_NULL_LOOKUP_RUNNERS can supply a JSON
object of language names to command arrays for the same checks on built runners.
"""
from __future__ import annotations

import json
import os
import sys

import pytest

from _util import CONF

sys.path.insert(0, str(CONF))
import driver  # noqa: E402

RUNNERS = json.loads(os.environ.get("OTC_NULL_LOOKUP_RUNNERS", "null")) or {
    "python": [sys.executable, str(CONF / "runners/python/runner.py")],
}
PREDICTIONS = ["heights", "heights_at", "extremes", "currents", "current_events"]
ASTRO = ["valid_range", "equilibrium_argument", "node_factor",
         "equilibrium_for_year", "node_factor_for_year"]
AT = "2010-03-01T00:00:00Z"


def prediction_args(op, station_id):
    if op == "heights_at":
        return {"station_id": station_id, "times": [AT]}
    return {"station_id": station_id, "start": AT, "stop": "2010-03-01T00:10:00Z"}


@pytest.fixture(params=sorted(RUNNERS))
def real_runner(request, tmp_path):
    env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
    env.pop("OTC_RUBY_USE_INSTALLED", None)
    runner = driver.Runner(RUNNERS[request.param], env, tmp_path / "stderr", CONF.parent)

    def call(op, args=None, on=None):
        message = {"op": op, "args": args or {}}
        if on is not None:
            message["on"] = on
        runner.send(message)
        return runner.read(30)

    try:
        hello = runner.read(30)
        assert hello["hello"]["runner"] == request.param
        opened = call("open", {"file": str(CONF / "fixtures/predict/OTC_20991231.7.jsonl"),
                               "mode": "stream"})
        assert opened["ok"], opened
        yield call
    finally:
        assert runner.close() == 0


@pytest.mark.parametrize("on", [None, "held"])
@pytest.mark.parametrize("op", PREDICTIONS)
def test_unknown_station_prediction_is_null(real_runner, op, on):
    if on is not None:
        assert real_runner("hold_release", {"name": on})["ok"]
    assert real_runner(op, prediction_args(op, "OTC-NOT-PRESENT"), on) == {
        "ok": True, "result": {"prediction": None},
    }


@pytest.mark.parametrize("on", [None, "held"])
@pytest.mark.parametrize("op", ASTRO)
def test_absent_table_projection_is_null(real_runner, op, on):
    if on is not None:
        assert real_runner("hold_release", {"name": on})["ok"]
    args = {"id": "no-such-table", "name": "M2", "at": AT, "year": 2010}
    expected = {"first_year": None, "last_year": None} if op == "valid_range" else {"value": None}
    assert real_runner(op, args, on) == {"ok": True, "result": expected}


def test_existing_prediction_and_table_still_work(real_runner):
    reply = real_runner("heights_at", prediction_args("heights_at", "OTC-P-0001"))
    assert reply["ok"], reply
    assert reply["result"]["prediction"]["station_id"] == "OTC-P-0001"
    assert len(reply["result"]["prediction"]["items"]) == 1
    reply = real_runner("valid_range")
    assert reply["ok"], reply
    assert isinstance(reply["result"]["first_year"], int)
    reply = real_runner("node_factor", {"name": "M2", "at": AT})
    assert reply["ok"], reply
    assert isinstance(reply["result"]["value"], (int, float))


@pytest.mark.parametrize("op,args,error", [
    ("heights_at", {**prediction_args("heights_at", "OTC-P-0001"), "set_id": "no-such-set"}, "invalid_argument"),
    ("node_factor", {"name": "NOT_A_CONSTITUENT", "at": AT}, "unsupported_constituent"),
    ("valid_range", {"id": 5}, "invalid_argument"),
])
def test_native_errors_are_preserved(real_runner, op, args, error):
    reply = real_runner(op, args)
    assert reply["ok"] is False, reply
    assert reply["error"]["code"] == error, reply


@pytest.mark.parametrize("op", PREDICTIONS)
def test_removed_station_preserves_native_error(real_runner, op):
    # a tombstone with no merged_into is a removal (OTC-T-0023 of bad/tombstone-no-merged-into)
    opened = real_runner("open", {"file": str(CONF / "fixtures/bad/tombstone-no-merged-into/OTC_20991231.jsonl"),
                                  "mode": "stream"})
    assert opened["ok"], opened
    reply = real_runner(op, prediction_args(op, "OTC-T-0023"))
    assert reply["ok"] is False, reply
    assert reply["error"]["code"] == "station_removed", reply


def test_merged_station_predicts_for_its_survivor(real_runner):
    # OTC-P-0097 is a tombstone merged into OTC-P-0016: a prediction by its id is the survivor's
    via = real_runner("currents", prediction_args("currents", "OTC-P-0097"))   # OTC-P-0016 is a current station
    direct = real_runner("currents", prediction_args("currents", "OTC-P-0016"))
    assert via["ok"] and direct["ok"], (via, direct)
    assert via["result"]["prediction"] == direct["result"]["prediction"]


@pytest.mark.parametrize("real_runner", sorted(set(RUNNERS) & {"python", "ruby", "typescript"}), indirect=True)
@pytest.mark.parametrize("station_id", ["OTC-NOT-PRESENT", "OTC-P-0001/no-such-set"])
def test_prediction_attempt_replaces_held_result(real_runner, station_id):
    empty = real_runner("to_local", {"tz": "America/Los_Angeles"})
    assert empty["ok"] is False, empty
    first = real_runner("heights_at", {**prediction_args("heights_at", "OTC-P-0001"), "units": "feet"})
    assert first["ok"] and first["result"]["prediction"]["units"] == "feet", first
    if station_id == "OTC-NOT-PRESENT":
        latest = real_runner("heights_at", prediction_args("heights_at", station_id))
        assert latest == {"ok": True, "result": {"prediction": None}}
    else:   # a failed attempt (an unknown set): invalid_argument
        latest = real_runner("heights_at", {**prediction_args("heights_at", "OTC-P-0001"), "set_id": "no-such-set"})
        assert latest["ok"] is False and latest["error"]["code"] == "invalid_argument", latest
    assert real_runner("to_local", {"tz": "America/Los_Angeles"}) == empty
    subsequent = real_runner("heights_at", prediction_args("heights_at", "OTC-P-0001"))
    assert subsequent["ok"], subsequent
    assert subsequent["result"]["prediction"]["station_id"] == "OTC-P-0001"
    assert "units" not in subsequent["result"]["prediction"]
