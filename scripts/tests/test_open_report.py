"""The script opens what the API seals. The fixture was written by
api/lib/notifications/sealing.dart with the private key below."""

import base64
import importlib.util
from pathlib import Path

_spec = importlib.util.spec_from_file_location("open_report", Path(__file__).parent.parent / "open_report.py")
open_report = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(open_report)


def test_it_opens_what_the_api_sealed():
    # a throwaway pair, used for nothing else
    sealed = (
        "eK4he6cpv4uyXS4bLubBPopcc6EMno+aYt8OnQw4ii1IDNPFg1Ge6Fnj1oTm"
        "Y7g9wO1xkohiAR+vu5vVaZX8nHtZh2ZUnnQHrSb4HM9rbw=="
    )
    private = "AFqMMM/gnt6MAqUESQEsuTP9VSYqzRsRCEl4ISIseWY="
    assert open_report.open_sealed(sealed, private) == '[{"words":"words"}]'


def test_a_generated_pair_is_32_bytes_each():
    private, public = open_report.generate()
    assert len(base64.b64decode(private)) == 32
    assert len(base64.b64decode(public)) == 32


_SEALED = "eK4he6cpv4uyXS4bLubBPopcc6EMno+aYt8OnQw4ii1IDNPFg1Ge6Fnj1oTmY7g9wO1xkohiAR+vu5vVaZX8nHtZh2ZUnnQHrSb4HM9rbw=="
_PRIVATE = "AFqMMM/gnt6MAqUESQEsuTP9VSYqzRsRCEl4ISIseWY="


def _refusal(*args) -> str:
    try:
        open_report.main(*args)
    except SystemExit as stop:
        return str(stop)
    raise AssertionError("it opened")


def test_the_public_half_of_a_private_key_is_its_pair():
    private, public = open_report.generate()
    assert open_report.public_of(private) == public
    assert open_report.main(["--public"], "", private) == public


def test_a_copy_broken_across_lines_still_opens():
    wrapped = _SEALED[:40] + "\n  " + _SEALED[40:] + "\n"
    assert open_report.main([], wrapped, _PRIVATE) == '[{"words":"words"}]'


def test_another_key_is_refused_with_its_public_half_to_compare():
    other, public = open_report.generate()
    said = _refusal([], _SEALED, other)
    assert "sealed to another key" in said
    assert public in said


def test_a_copy_that_picked_up_something_else_is_not_blamed_on_the_key():
    assert "not the base64 that was stored" in _refusal([], _SEALED[:40] + "|" + _SEALED[40:], _PRIVATE)


def test_no_key_is_said_plainly():
    assert "REPORT_REVIEW_PRIVATE_KEY" in _refusal([], _SEALED, None)
