#!/usr/bin/env python3
"""Puts coaching's keys where Terraform and the owner read them, so messages and reports turn on.

Usage:
    uv run scripts/coaching_keys.py dev|prod [--rotate] [--replace-review-key] [--review-key PUBLIC] [--dry-run]

Each environment's static bucket holds them, as text/plain (Terraform reads any
other type back as empty):

- secrets/coaching/message-tag-keys.txt: the HMAC keys that tag messages,
  `id:base64` pairs, newest first. Made here when missing, one per environment.
  `--rotate` puts a new pair in front and keeps the old ones, because a message
  is checked with the key it was tagged with.
- secrets/coaching/report-review-key.txt: the public half of the key reports are
  sealed to, which Terraform puts on the API. Made here when missing.
- secrets/review/report-review-private-key.txt: its private half, which opens a
  report (open_report.py --env). Stored when the pair is made, under a prefix of
  its own that the API and CI are kept out of (docs/2026-11-01.coaching.md).
- secrets/review/retired/: private halves a replacement took out of use. A
  report sealed before the replacement still needs one, and open_report.py
  tries them.

Nothing here throws a private half away. A public half whose private half is
not in the bucket is said, and left: if it is held nowhere else, no report
sealed to it can be opened. `--replace-review-key` makes a new pair; the private
half it replaces, if the bucket has one, moves to retired/. A public half that
went missing while its private half stayed is put back from it. `--review-key`
stores a public half made elsewhere, whose private half then stays wherever
that was.

Everything is worked out before anything is written, so a run that stops has
changed nothing, and running it twice changes nothing. Nothing secret is printed
or touches the disk: the keys go from memory to S3.

Order, in an environment that gets a private half for the first time: apply
Terraform in infrastructure/global/environments/<env> first, which keeps the
deploy role out of secrets/review/; then run this (`--dry-run` says what it
would do); then apply Terraform in infrastructure/app/environments/<env>, which
puts the public half and the tag keys on the Lambdas. Until that last apply the
API seals reports to the public half it had.
"""

import argparse
import base64
import os
from datetime import UTC, datetime

import boto3
from botocore.exceptions import ClientError
from open_report import PRIVATE_KEY, REGION, RETIRED, generate, is_key, public_of, static_bucket

PREFIX = 'secrets/coaching/'
TAG_KEYS = PREFIX + 'message-tag-keys.txt'
REVIEW_KEY = PREFIX + 'report-review-key.txt'


def new_tag_pair(now: datetime) -> str:
    """One `id:base64` pair: 32 random bytes, named for the minute it was made."""
    return f'k{now:%Y%m%d%H%M}:{base64.b64encode(os.urandom(32)).decode()}'


def tag_keys(existing: str | None, *, rotate: bool, now: datetime) -> str | None:
    """The tag keys to store, or None to leave what's there."""
    if existing and not rotate:
        return None
    pair = new_tag_pair(now)
    if existing and pair.split(':', 1)[0] in {entry.split(':', 1)[0] for entry in existing.split(',')}:
        raise SystemExit('a key was already made this minute; rotate again in a minute')
    return f'{pair},{existing}' if existing else pair


def valid_public_key(value: str) -> bool:
    return is_key(value)


def _same(a: str, b: str) -> bool:
    """Two halves are the same key when their bytes are, however each was written down."""
    return is_key(a) and is_key(b) and base64.b64decode(a) == base64.b64decode(b)


def review_plan(*, public: str | None, private: str | None, given: str | None, replace: bool) -> tuple[str, str]:
    """What to do about the review key, from what the bucket holds: (action, what to
    say). `make` stores a new pair (retiring a stored private half), `restore` puts
    the public half back from the stored private one, `given` stores the public
    half handed in, and `keep` writes nothing. What can't be told apart from a
    mistake stops, before anything is written."""
    if replace and given:
        raise SystemExit('  review key: --replace-review-key makes its own pair; drop --review-key')
    # the public half the stored private one makes, when it is a key at all
    pair = public_of(private) if private is not None and is_key(private) else None

    if replace:
        if public is None and private is None:
            return 'make', 'made, both halves stored (there was none to replace)'
        if private is None:
            return 'make', (
                'replaced, both halves stored. Reports sealed to the old one open only with its private half, '
                'which was never in the bucket'
            )
        return 'make', 'replaced, both halves stored; the private half it replaces is kept under retired/'

    if public is None:
        if private is None:
            if given:
                return 'given', 'given; its private half is not stored here, so it stays where the pair was made'
            return 'make', 'made, both halves stored'
        if pair is None:
            raise SystemExit(
                '  review key: the bucket holds a private half that is not a key, and no public half. '
                'Look at it; --replace-review-key makes a new pair and keeps it under retired/'
            )
        if given and not _same(given, pair):
            raise SystemExit('  review key: the private half in the bucket is not the pair of the one given')
        return 'restore', 'its public half was missing, and is put back from the private half in the bucket'

    if given and not _same(given, public):
        raise SystemExit(
            '  review key: this environment already has one, and it is not the one given. Nothing is changed: '
            'reports are sealed to the one it has'
        )
    if private is None:
        return 'keep', (
            'kept, but its private half is not in the bucket. Unless it is held somewhere else, no report '
            'sealed to it can be opened: --replace-review-key makes a new pair'
        )
    if pair is not None and _same(pair, public):
        return 'keep', 'kept, both halves in the bucket'
    raise SystemExit(
        '  review key: the private half in the bucket is not the pair of the public one. Look at both; '
        '--replace-review-key makes a new pair and keeps this private half under retired/'
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('env', choices=['dev', 'prod'])
    parser.add_argument('--rotate', action='store_true', help='put a new tag key in front of the old ones')
    parser.add_argument('--review-key', help="a report review key's public half, made elsewhere")
    parser.add_argument(
        '--replace-review-key',
        action='store_true',
        help='make a new review pair; a private half it replaces is kept under retired/',
    )
    parser.add_argument('--dry-run', action='store_true', help='say what would change, change nothing')
    args = parser.parse_args()

    if args.review_key and not valid_public_key(args.review_key):
        raise SystemExit('--review-key must be the base64 public half open_report.py --generate printed')

    session = boto3.Session(profile_name=f'heart-{args.env}', region_name=REGION)
    bucket = static_bucket(session)
    s3 = session.client('s3')

    def read(key: str) -> str | None:
        try:
            return s3.get_object(Bucket=bucket, Key=key)['Body'].read().decode().strip() or None
        except ClientError as error:
            if error.response['Error']['Code'] in ('NoSuchKey', '404'):
                return None
            raise

    def write(key: str, value: str) -> None:
        if args.dry_run:
            return
        s3.put_object(Bucket=bucket, Key=key, Body=value.encode(), ContentType='text/plain')

    print(f'{args.env}: s3://{bucket}/secrets/')

    # everything is read and decided before the first write: a run that stops has changed nothing
    now = datetime.now(UTC)
    existing_tags = read(TAG_KEYS)
    stored_private = read(PRIVATE_KEY)
    tags = tag_keys(existing_tags, rotate=args.rotate, now=now)
    action, said = review_plan(
        public=read(REVIEW_KEY),
        private=stored_private,
        given=args.review_key,
        replace=args.replace_review_key,
    )

    if tags is None:
        print(f'  tag keys: kept ({len(existing_tags.split(","))} key(s), newest {existing_tags.split(":")[0]})')
    else:
        write(TAG_KEYS, tags)
        print(f'  tag keys: {"rotated" if existing_tags else "made"}, newest {tags.split(":")[0]}')

    if action == 'make':
        private, public = generate()
        if stored_private is not None:
            write(f'{RETIRED}report-review-private-key.{now:%Y%m%d%H%M%S}.txt', stored_private)
        # the private half before the public one: a public half with nothing to open it is the state to stay out of
        write(PRIVATE_KEY, private)
        write(REVIEW_KEY, public)
    elif action == 'restore':
        write(REVIEW_KEY, public_of(stored_private))
    elif action == 'given':
        write(REVIEW_KEY, args.review_key)
    print(f'  review key: {said}')

    if args.dry_run:
        print('dry run: nothing written')
        return
    if tags is not None or action != 'keep':
        print(f'\nNext: terraform -chdir=infrastructure/app/environments/{args.env} apply')


if __name__ == '__main__':
    main()
