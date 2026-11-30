"""What scripts/coaching_keys.py stores reads back the way the API parses it
(MessageTags.parse in api/lib/notifications/sealing.dart): `id:base64` pairs,
comma-separated, newest first.

Run scoped: uv run pytest scripts/tests -o pythonpath=scripts -q
"""

import base64
import sys
from datetime import UTC, datetime

import coaching_keys
import pytest
from coaching_keys import review_plan, tag_keys, valid_public_key
from fake_bucket import Bucket
from open_report import generate, public_of

NOW = datetime(2026, 11, 8, 21, 30, tzinfo=UTC)


def pairs(value: str) -> list[tuple[str, bytes]]:
    return [(entry.split(':')[0], base64.b64decode(entry.split(':')[1])) for entry in value.split(',')]


def test_a_new_environment_gets_one_32_byte_key_named_for_the_minute():
    [(key_id, key)] = pairs(tag_keys(None, rotate=False, now=NOW))
    assert key_id == 'k202611082130'
    assert len(key) == 32


def test_keys_already_there_are_kept():
    assert tag_keys('k202611010000:' + base64.b64encode(b'x' * 32).decode(), rotate=False, now=NOW) is None


def test_rotating_puts_the_new_key_first_and_keeps_the_old():
    old = 'k202611010000:' + base64.b64encode(b'x' * 32).decode()
    rotated = tag_keys(old, rotate=True, now=NOW)
    assert [key_id for key_id, _ in pairs(rotated)] == ['k202611082130', 'k202611010000']
    assert rotated.endswith(old)


def test_two_rotations_in_one_minute_are_refused_rather_than_shadowing_a_key():
    once = tag_keys(None, rotate=False, now=NOW)
    with pytest.raises(SystemExit):
        tag_keys(once, rotate=True, now=NOW)


def test_a_review_key_is_a_32_byte_public_half():
    _, public = generate()
    assert valid_public_key(public)
    assert not valid_public_key('not base64!')
    assert not valid_public_key(base64.b64encode(b'short').decode())


def _plan(**given) -> tuple[str, str]:
    return review_plan(**({'public': None, 'private': None, 'given': None, 'replace': False} | given))


def test_a_new_environment_gets_a_pair_with_both_halves_stored():
    action, said = _plan()
    assert action == 'make'
    assert 'both halves stored' in said


def test_a_whole_pair_is_kept_however_its_halves_were_written_down():
    private, public = generate()
    assert _plan(public=public, private=private)[0] == 'keep'
    # the same bytes without their padding are the same key to S3's reader, not to a string compare
    assert _plan(public=public, private=private, given=public)[0] == 'keep'


def test_a_public_half_with_no_private_half_is_kept_and_said():
    _, public = generate()
    action, said = _plan(public=public)
    assert action == 'keep'
    assert 'not in the bucket' in said
    assert '--replace-review-key' in said


def test_a_public_half_that_went_missing_is_put_back_and_the_private_half_is_never_made_over():
    private, public = generate()
    action, said = _plan(private=private)
    assert action == 'restore'
    assert 'put back' in said
    assert _plan(private=private, given=public)[0] == 'restore'
    _, other = generate()
    with pytest.raises(SystemExit, match='not the pair of the one given'):
        _plan(private=private, given=other)


def test_replacing_says_what_became_of_the_old_private_half():
    private, public = generate()
    assert 'kept under retired/' in _plan(public=public, private=private, replace=True)[1]
    assert 'never in the bucket' in _plan(public=public, replace=True)[1]
    action, said = _plan(replace=True)
    assert action == 'make'
    assert 'none to replace' in said
    with pytest.raises(SystemExit, match='makes its own pair'):
        _plan(public=public, given=public, replace=True)


def test_a_private_half_of_another_pair_stops_the_run_and_replacing_is_the_way_on():
    other, _ = generate()
    _, public = generate()
    with pytest.raises(SystemExit, match='not the pair'):
        _plan(public=public, private=other)
    assert _plan(public=public, private=other, replace=True)[0] == 'make'


@pytest.mark.parametrize('damaged', ['private: AFqMMM/gnt6MAqUESQEsuTP9VSYqzRsRCEl4ISIseWY=', 'AFqMMM', 'not base64!'])
def test_a_private_half_that_is_not_a_key_is_said_and_not_a_crash(damaged):
    _, public = generate()
    with pytest.raises(SystemExit, match='not the pair'):
        _plan(public=public, private=damaged)
    with pytest.raises(SystemExit, match='not a key'):
        _plan(private=damaged)
    assert _plan(public=public, private=damaged, replace=True)[0] == 'make'


def test_a_given_public_half_is_stored_alone_and_never_over_another():
    _, public = generate()
    _, other = generate()
    action, said = _plan(given=public)
    assert action == 'given'
    assert 'not stored here' in said
    with pytest.raises(SystemExit, match='Nothing is changed'):
        _plan(public=other, given=public)


def _run(monkeypatch, bucket: Bucket, *argv: str) -> None:
    monkeypatch.setattr(coaching_keys.boto3, 'Session', bucket)
    monkeypatch.setattr(sys, 'argv', ['coaching_keys.py', *argv])
    coaching_keys.main()


TAGS = 'secrets/coaching/message-tag-keys.txt'
PUBLIC, PRIVATE = 'secrets/coaching/report-review-key.txt', 'secrets/review/report-review-private-key.txt'
RETIRED = 'secrets/review/retired/'
A_TAG = 'k1:' + base64.b64encode(b'x' * 32).decode()


def test_a_first_run_stores_both_halves_as_text_private_first_and_prints_neither(monkeypatch, capsys):
    bucket = Bucket()
    _run(monkeypatch, bucket, 'dev')
    assert bucket.profile == 'heart-dev'
    assert [key for key, _ in bucket.puts] == [TAGS, PRIVATE, PUBLIC]
    assert {kind for _, kind in bucket.puts} == {'text/plain'}
    assert public_of(bucket.objects[PRIVATE]) == bucket.objects[PUBLIC]
    printed = ''.join(capsys.readouterr())
    assert bucket.objects[PRIVATE] not in printed
    assert 'terraform' in printed


def test_a_second_run_writes_nothing(monkeypatch, capsys):
    bucket = Bucket()
    _run(monkeypatch, bucket, 'dev')
    bucket.puts.clear()
    _run(monkeypatch, bucket, 'dev')
    assert bucket.puts == []
    assert 'both halves in the bucket' in capsys.readouterr().out


def test_an_environment_made_before_private_halves_were_stored_is_said_then_replaced(monkeypatch, capsys):
    _, old = generate()
    bucket = Bucket({PUBLIC: old, TAGS: A_TAG})
    _run(monkeypatch, bucket, 'dev')
    assert bucket.puts == []
    assert 'not in the bucket' in capsys.readouterr().out

    _run(monkeypatch, bucket, 'dev', '--replace-review-key')
    assert [key for key, _ in bucket.puts] == [PRIVATE, PUBLIC]
    assert bucket.objects[PUBLIC] != old
    assert public_of(bucket.objects[PRIVATE]) == bucket.objects[PUBLIC]


def test_replacing_a_whole_pair_keeps_the_old_private_half(monkeypatch):
    bucket = Bucket()
    _run(monkeypatch, bucket, 'prod')
    old = bucket.objects[PRIVATE]
    bucket.puts.clear()

    _run(monkeypatch, bucket, 'prod', '--replace-review-key')
    retired, *rest = [key for key, _ in bucket.puts]
    assert retired.startswith(RETIRED + 'report-review-private-key.')
    assert rest == [PRIVATE, PUBLIC]
    assert bucket.objects[retired] == old
    assert bucket.objects[PRIVATE] != old


def test_a_missing_public_half_is_put_back_and_the_private_half_is_not_written(monkeypatch):
    bucket = Bucket()
    _run(monkeypatch, bucket, 'prod')
    private, public = bucket.objects[PRIVATE], bucket.objects.pop(PUBLIC)
    bucket.puts.clear()

    _run(monkeypatch, bucket, 'prod')
    assert [key for key, _ in bucket.puts] == [PUBLIC]
    assert bucket.objects[PUBLIC] == public
    assert bucket.objects[PRIVATE] == private


def test_a_run_that_stops_has_written_nothing_the_tag_keys_included(monkeypatch):
    private, public = generate()
    bucket = Bucket({TAGS: A_TAG, PRIVATE: private, PUBLIC: public})
    before = dict(bucket.objects)

    with pytest.raises(SystemExit, match='makes its own pair'):
        _run(monkeypatch, bucket, 'dev', '--rotate', '--replace-review-key', '--review-key', bucket.objects[PUBLIC])
    assert bucket.puts == []
    assert bucket.objects == before


def test_a_dry_run_writes_nothing(monkeypatch):
    bucket = Bucket()
    _run(monkeypatch, bucket, 'prod', '--dry-run')
    assert bucket.puts == [] and bucket.objects == {}
