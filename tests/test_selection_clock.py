"""用隔离的计划库和可控时间验证教务校时，不访问学校。"""
from email.utils import formatdate

import pytest
import requests

from app import config, db, selection_assistant
from app import course_selection as cs
from app.selection.clock import OpeningClock
from tests import test_local_priority as sim

clock = sim.clock
START = sim.START
NOW = START - 10


def _response(second, url=cs.ENTRY_URL):
    response = requests.Response()
    response.url = url
    response.status_code = 200
    response.headers["Date"] = formatdate(second, usegmt=True)
    return response


@pytest.mark.parametrize("headers", [
    {},
    {"Date": "invalid"},
    {"Date": formatdate(NOW - 3, usegmt=True)[:-4]},
    {"Date": ", ".join([formatdate(NOW - 3, usegmt=True)] * 2)},
    {"Date": formatdate(NOW - 3, usegmt=True), "Age": "2"},
    {"Date": formatdate(NOW - 3, usegmt=True), "X-Cache": "HIT from proxy"},
])
def test_ignores_unreliable_headers(headers):
    opening = OpeningClock(START, START + 60)
    response = _response(NOW - 3)
    response.headers.clear()
    response.headers.update(headers)
    opening.observe(response, NOW, NOW + .25)
    assert opening.trigger_at == START


@pytest.mark.parametrize(("url", "status", "redirect"), [
    (cs.ENTRY_URL, 200, True),
    (cs.ENTRY_URL, 503, False),
    ("https://authserver.nufe.edu.cn/login", 200, False),
    (cs.API_BASE + "/students", 200, False),
])
def test_ignores_unrelated_or_failed_responses(url, status, redirect):
    opening = OpeningClock(START, START + 60)
    response = _response(NOW - 3, url)
    response.status_code = status
    if redirect:
        response.history = [requests.Response()]
    opening.observe(response, NOW, NOW + .25)
    assert opening.trigger_at == START


@pytest.mark.parametrize(("seconds", "duration", "window"), [
    pytest.param([0], .25, 60, id="synchronized"),
    pytest.param([1], .875, 60, id="cross-second"),
    pytest.param([-3], 1.125, 60, id="slow"),
    pytest.param([-3], -.5, 60, id="clock-jump"),
    pytest.param([28800], .25, 60, id="outlier"),
    pytest.param([3, -3], .25, 60, id="conflicting-clocks"),
    pytest.param([-3], .25, 1, id="past-end"),
])
def test_inconclusive_or_excessive_shift_keeps_published_time(seconds, duration, window):
    opening = OpeningClock(START, START + window)
    for delta in seconds:
        opening.observe(_response(NOW + delta), NOW + .25, NOW + .25 + duration)
    assert opening.trigger_at == START


@pytest.fixture
def school(clock, monkeypatch):
    clock[0] = NOW
    monkeypatch.setattr(config, "SCHOOL_NODE_PLANS", False)
    monkeypatch.setattr(cs.time, "sleep", lambda delay: clock.__setitem__(0, clock[0] + delay))
    monkeypatch.setattr(cs.service, "refresh_user", lambda *a, **kw: None)
    calls = []
    dates = []

    def send(session, request, **kwargs):
        calls.append((request.url, db.now(), session.get_adapter(request.url).start_at))
        response = _response(db.now(), request.url)
        if request.url == cs.ENTRY_URL:
            response._content = b"'https://jwxt.nufe.edu.cn/course-selection/?token=" + b"x" * 100 + b".b.c'"
        elif "/selected-lessons/" in request.url:
            response._content = b'{"data":[]}'
        elif request.url.endswith("/add-request"):
            response._content = b'{"data":"request"}'
        elif "/add-drop-response/" in request.url:
            response._content = b'{"data":{"success":true}}'
        else:
            pytest.fail(request.url)
        if dates:
            second, delay = dates.pop(0)
            response.headers["Date"] = formatdate(second, usegmt=True)
            clock[0] += delay
        return response

    monkeypatch.setattr(requests.Session, "send", send)
    return calls, dates


@pytest.mark.parametrize(("skew", "shift"), [(3, -2.875), (-3, 3.125), (0, 0), (60, 0)])
def test_sequential_submit_uses_school_clock_without_extra_requests(school, skew, shift):
    calls, dates = school
    dates.append((NOW + skew, .125))
    cs._execute(cs._claim(1, 1, manual=False))
    assert len(calls) == 4 and calls[0][0] == cs.ENTRY_URL
    assert calls[2] == (cs.API_BASE + "/add-request", START + shift, START + shift)
    assert sim._plan()["status"] == "success"
    assert cs.plans(1)[0]["start_at"] == START


def test_parallel_second_sample_refines_wait_and_window(school, monkeypatch):
    calls, dates = school
    # 首个样本在秒末，第二个样本刚跨秒，后一个样本能收窄偏差范围。
    dates.extend([(NOW + 3, .875), (NOW + 4, .25)])
    cs._upsert_plan(1, 21, 30, 42, sim.TURN, {"mode": "race", "lessons": [sim.LESSON, {"id": 102}]})
    row = cs._claim(1, 1, manual=False)
    session, _, runner = cs._prepare_execution(row, cs._payload(row))
    assert len(calls) == 2 and "/selected-lessons/" in calls[1][0]
    expected = START - 2.875
    assert db.now() == sim._plan()["trigger_at"] == session.selection_start_at == expected
    with session.selection_worker(lambda: True) as worker:
        assert worker.get_adapter(cs.API_BASE).start_at == expected
    windows = []
    monkeypatch.setattr(cs.race, "run_window", lambda *args: windows.append(args[-1]))
    runner.run(session)
    assert windows == [expected]


def test_retry_does_not_wait_again_or_reset_window_and_edit_clears_clock(clock, school):
    calls, dates = school
    dates.append((NOW + 4, .125))
    row = cs._claim(1, 1, manual=False)
    cs._prepare_execution(row, cs._payload(row))
    cs._retry(1, "retry", .25)
    clock[0] += .25
    dates.append((NOW - 1, .125))
    retry = cs._claim(1, 1, manual=False)
    assert retry["executor"] == "server"
    cs._execute(retry)
    assert calls[3] == (cs.API_BASE + "/add-request", START - 3.5, START - 3.875)
    cs._upsert_plan(1, 21, 30, 42, sim.TURN, cs._payload(row))
    assert sim._plan()["trigger_at"] is None


def test_retry_after_failed_warmup_still_calibrates(clock, school, monkeypatch):
    calls, dates = school
    with monkeypatch.context() as patch:
        def timeout(*args, **kwargs):
            raise requests.Timeout()

        patch.setattr(requests.Session, "send", timeout)
        cs._execute(cs._claim(1, 1, manual=False))
    assert sim._plan()["trigger_at"] is None
    clock[0] += 1
    dates.append((NOW + 4, .125))
    cs._execute(cs._claim(1, 1, manual=False))
    assert calls[2] == (cs.API_BASE + "/add-request", START - 2.875, START - 2.875)


def test_late_first_claim_can_still_wait_for_slower_school(clock, school):
    calls, dates = school
    clock[0] = START + 1
    dates.append((START - 2, .125))
    cs._execute(cs._claim(1, 1, manual=False))
    assert calls[2] == (cs.API_BASE + "/add-request", START + 3.125, START + 3.125)


def test_helper_reclaim_uses_previous_trigger_but_summary_keeps_published_time(clock, school):
    _, dates = school
    dates.append((NOW + 4, .125))
    row = cs._claim(1, 1, manual=False)
    cs._prepare_execution(row, cs._payload(row))
    cs._retry(1, "retry", .25)
    clock[0] += .25
    claim = selection_assistant.claim(1)
    assert claim["plan"]["start_at"] == START - 3.875
    assert claim["upcoming"][0]["start_at"] == START
