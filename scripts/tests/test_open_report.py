"""The script opens what the API seals. The fixture was written by
api/lib/notifications/sealing.dart with the private key below."""

import base64
import importlib.util
from pathlib import Path

import pytest
from fake_bucket import Bucket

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
_WORDS = '[{"words":"words"}]'
_IN_USE = "secrets/review/report-review-private-key.txt"
_RETIRED = "secrets/review/retired/report-review-private-key."


def _main(*argv: str, environ: dict | None = None, sealed: str = _SEALED, bucket: Bucket | None = None) -> str:
    return open_report.main(list(argv), environ or {}, lambda: sealed, bucket)


def _refusal(*argv: str, **given) -> str:
    with pytest.raises(SystemExit) as stop:
        _main(*argv, **given)
    return str(stop.value)


def test_the_public_half_of_a_private_key_is_its_pair():
    private, public = open_report.generate()
    assert open_report.public_of(private) == public
    assert _main("--public", environ={"REPORT_REVIEW_PRIVATE_KEY": private}) == public


def test_the_variable_opens_a_report_without_an_environment():
    assert _main(environ={"REPORT_REVIEW_PRIVATE_KEY": _PRIVATE}) == _WORDS


def test_a_copy_broken_across_lines_still_opens():
    wrapped = _SEALED[:40] + "\n  " + _SEALED[40:] + "\n"
    assert _main(environ={"REPORT_REVIEW_PRIVATE_KEY": _PRIVATE}, sealed=wrapped) == _WORDS


def test_another_key_is_refused_with_its_public_half_and_where_it_came_from():
    other, public = open_report.generate()
    said = _refusal(environ={"REPORT_REVIEW_PRIVATE_KEY": other})
    assert "sealed to another key" in said
    assert public in said
    assert "came from REPORT_REVIEW_PRIVATE_KEY" in said


def test_a_copy_that_picked_up_something_else_is_not_blamed_on_the_key():
    damaged = _SEALED[:40] + "|" + _SEALED[40:]
    assert "not the base64 that was stored" in _refusal(environ={"REPORT_REVIEW_PRIVATE_KEY": _PRIVATE}, sealed=damaged)
    assert "too short" in _refusal(environ={"REPORT_REVIEW_PRIVATE_KEY": _PRIVATE}, sealed="AAAA")


@pytest.mark.parametrize("damaged", ["private: " + _PRIVATE, _PRIVATE[:-1], _PRIVATE[:-4], "nonsense"])
def test_a_damaged_private_half_is_blamed_on_the_key_and_not_on_the_sealed_text(damaged):
    said = _refusal(environ={"REPORT_REVIEW_PRIVATE_KEY": damaged})
    assert "the private half from REPORT_REVIEW_PRIVATE_KEY is not a key" in said


@pytest.mark.parametrize("environ", [{}, {"REPORT_REVIEW_PRIVATE_KEY": ""}])
def test_no_key_is_said_plainly_with_both_ways_to_give_one(environ):
    said = _refusal(environ=environ)
    assert "--env dev|prod" in said
    assert "REPORT_REVIEW_PRIVATE_KEY" in said


def test_env_reads_the_bucket_of_that_environment_in_either_spelling():
    for argv in (["--env", "dev"], ["--env=dev"]):
        bucket = Bucket({_IN_USE: _PRIVATE + "\n"})
        assert _main(*argv, bucket=bucket) == _WORDS


def test_env_wins_over_a_variable_left_in_the_shell():
    other, _ = open_report.generate()
    bucket = Bucket({_IN_USE: _PRIVATE})
    assert _main("--env", "prod", environ={"REPORT_REVIEW_PRIVATE_KEY": other}, bucket=bucket) == _WORDS


def test_env_takes_dev_or_prod_and_nothing_else():
    with pytest.raises(SystemExit):
        _main("--env", "staging", environ={"REPORT_REVIEW_PRIVATE_KEY": _PRIVATE})


def test_a_bucket_with_no_private_half_says_which_bucket():
    said = _refusal("--env", "dev", bucket=Bucket())
    assert "s3://000000000000-ca-central-1-static/secrets/review/ holds no private half" in said


def test_a_report_sealed_before_a_replacement_opens_with_the_retired_half():
    newer, public = open_report.generate()
    bucket = Bucket(
        {
            _IN_USE: newer,
            _RETIRED + "20261101000000.txt": "not a key",
            _RETIRED + "20261129000000.txt": _PRIVATE,
        }
    )
    assert _main("--env", "dev", bucket=bucket) == _WORDS
    # and --public is the half in use
    assert _main("--env", "dev", "--public", bucket=bucket) == public


def test_a_refusal_from_the_bucket_names_every_half_it_tried():
    one, public_one = open_report.generate()
    two, public_two = open_report.generate()
    bucket = Bucket({_IN_USE: one, _RETIRED + "20261129000000.txt": two})
    said = _refusal("--env", "dev", bucket=bucket)
    assert public_one in said and public_two in said
    assert "came from s3://000000000000-ca-central-1-static/secrets/review/" in said
