"""Checking a generated library's media links (scripts/check_library_links.py,
heart-api#518). Nothing is requested: the check is handed in.

Run scoped: uv run pytest scripts/tests -o pythonpath=scripts -q
"""

import http.client
import urllib.error
from email.message import Message

import check_library_links
from check_library_links import failures, head, media_links, report


def _library(*links: tuple[str | None, str | None]) -> dict:
    return {
        'exercises': [
            {'asset': asset and {'link': asset}, 'thumbnail': thumbnail and {'link': thumbnail}}
            for asset, thumbnail in links
        ]
    }


def test_links_are_both_media_of_every_exercise_that_has_them():
    library = _library(('https://a.example/1.gif', 'https://a.example/1.jpg'), (None, None))
    assert media_links(library) == {'https://a.example/1.gif', 'https://a.example/1.jpg'}


def test_failures_are_grouped_by_host_with_their_reason():
    def check(link: str) -> str | None:
        return 'no such host' if 'gone.example' in link else None

    links = {'https://gone.example/1.gif', 'https://gone.example/1.jpg', 'https://media.example/2.gif'}
    assert failures(links, check) == {
        'gone.example': {'https://gone.example/1.gif': 'no such host', 'https://gone.example/1.jpg': 'no such host'},
    }


def test_nothing_fails_when_every_link_loads():
    assert failures({'https://media.example/2.gif'}, lambda _: None) == {}


def test_the_report_lists_what_failed_by_host_and_names_the_way_out():
    failed = {'gone.example': {'https://gone.example/1.gif': 'no such host', 'https://gone.example/1.jpg': 'x'}}
    lines = report(failed, total=5).splitlines()
    assert lines[:4] == [
        "2 of 5 media links don't load:",
        '  gone.example: 2',
        '    https://gone.example/1.gif (no such host)',
        '    https://gone.example/1.jpg (x)',
    ]
    assert 'scripts/restamp_media.py' in lines[-1]
    assert not any('Nothing loaded at all' in line for line in lines)


def test_a_long_list_is_cut_and_counted():
    failed = {'gone.example': {f'https://gone.example/{n:02}.gif': 'x' for n in range(13)}}
    lines = report(failed, total=20).splitlines()
    assert lines[2] == '    https://gone.example/00.gif (x)'
    assert lines[2 + check_library_links.LISTED] == '    and 3 more'


def test_when_nothing_loads_the_report_says_to_check_the_machine_first():
    failed = {'media.example': {'https://media.example/1.gif': 'CERTIFICATE_VERIFY_FAILED'}}
    assert 'Nothing loaded at all' in report(failed, total=1)


def _refusing(monkeypatch, answers: list[Exception | str]) -> list[str]:
    """urlopen that raises each exception of `answers` in turn, or opens with that
    content type, and never sleeps."""
    asked: list[str] = []

    class _Opened:
        def __init__(self, kind: str):
            self.headers = Message()
            self.headers['Content-Type'] = kind

        def __enter__(self):
            return self

        def __exit__(self, *_):
            return False

    def urlopen(request, timeout):
        asked.append(request.get_method())
        answer = answers[len(asked) - 1]
        if isinstance(answer, Exception):
            raise answer
        return _Opened(answer)

    monkeypatch.setattr(check_library_links.urllib.request, 'urlopen', urlopen)
    monkeypatch.setattr(check_library_links.time, 'sleep', lambda _: None)
    return asked


def _http(code: int) -> urllib.error.HTTPError:
    return urllib.error.HTTPError('https://media.example/1.gif', code, 'x', None, None)


def test_a_link_that_opens_on_an_image_loads_and_is_asked_for_by_head(monkeypatch):
    asked = _refusing(monkeypatch, ['image/gif'])
    assert head('https://media.example/1.gif') is None
    assert asked == ['HEAD']


def test_a_page_where_an_image_should_be_does_not_load(monkeypatch):
    asked = _refusing(monkeypatch, ['text/html; charset=utf-8'])
    assert head('https://www.example/exercises/x/asset.gif') == 'not an image: text/html'
    assert len(asked) == 1


def test_a_missing_object_fails_at_once(monkeypatch):
    asked = _refusing(monkeypatch, [_http(403)])
    assert head('https://media.example/1.gif') == 'HTTP 403'
    assert len(asked) == 1


def test_a_server_error_is_tried_again_and_can_pass(monkeypatch):
    asked = _refusing(monkeypatch, [_http(503), 'image/jpeg'])
    assert head('https://media.example/1.gif') is None
    assert len(asked) == 2


def test_a_throttled_request_is_tried_again(monkeypatch):
    asked = _refusing(monkeypatch, [_http(429), _http(408), 'image/gif'])
    assert head('https://media.example/1.gif') is None
    assert len(asked) == 3


def test_a_dropped_connection_is_tried_again(monkeypatch):
    dropped = http.client.RemoteDisconnected('Remote end closed connection without response')
    asked = _refusing(monkeypatch, [ConnectionResetError(54, 'Connection reset by peer'), dropped, 'image/gif'])
    assert head('https://media.example/1.gif') is None
    assert len(asked) == 3


def test_a_host_that_never_resolves_fails_after_every_attempt(monkeypatch):
    gone = urllib.error.URLError('nodename nor servname provided')
    asked = _refusing(monkeypatch, [gone, gone, gone])
    assert head('https://gone.example/1.gif') == 'nodename nor servname provided'
    assert len(asked) == check_library_links.ATTEMPTS


def test_what_is_not_a_link_is_a_failure_and_not_a_crash(monkeypatch):
    monkeypatch.setattr(check_library_links.time, 'sleep', lambda _: None)
    # nothing is patched: urllib refuses these before any request
    assert head('exercises/x/asset.gif').startswith('not a link: ')
    assert head('https://media.example/a b.gif').startswith('not a link: ')
