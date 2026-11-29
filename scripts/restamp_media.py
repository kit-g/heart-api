"""
Put every library exercise's media links back on the host the API serves media
from today (heart-api#518).

exercises.asset / .thumbnail hold whole links. The API builds each one once,
from its MEDIA_DISTRIBUTION, when the assets pipeline reports an upload
processed (`exercise.asset.processed`). A media host that moves after that
leaves those links behind, on a name that may no longer resolve: the dev host
was renamed on 2026-10-08, its old zone destroyed on 2026-10-10, and 261 of the
281 exercises that have media kept the old name.

This sends that same report again for every exercise that has media, with the
keys and sizes its row holds now. The API rebuilds the links exactly as it did
the first time, so no host is named here and no row is written from here.
Sending it twice changes nothing.

Reads:
  - exercises (global, user_id IS NULL): key, asset, thumbnail, as they are now
  - Supabase creds: s3://SECRETS_BUCKET/secrets/supabase.json (as library_locales.connect)

Sends, only with --apply:
  - one `exercise.asset.processed` per exercise with both media, to the API's
    events queue, a few a second: the consumer takes ten records a batch and a
    failed record redelivers its whole batch

Without --apply it says what it would send, which hosts the links are on now,
and whether anything reads the queue. With it, it refuses when nothing does
(dev keeps its consumers off, `events_enabled` in the environment's tfvars, and
the queue drops an unread message after a day), sends, waits for the queue to
drain, and reads the rows again to show where the links are. After a media host
moves, per environment:

    AWS_PROFILE=heart-dev SECRETS_BUCKET=583168578067-ca-central-1-static \\
        uv run python scripts/restamp_media.py [--apply]
    AWS_PROFILE=heart-prod SECRETS_BUCKET=922419543441-ca-central-1-static \\
        uv run python scripts/restamp_media.py [--apply]

then publish the library again: run the "Sync Exercise library" workflow for
that environment by hand. Its publish step requests every media link before it
uploads (scripts/check_library_links.py), and refuses a library whose links
don't load.

Env:
  SECRETS_BUCKET  the environment's static bucket; unset, the local database
                  (PG* env) is read
"""

import argparse
import json
import sys
import time
from collections import Counter
from urllib.parse import urlsplit

import boto3
from library_locales import connect

QUEUE = 'heart-api-events'
PACE = 0.2
DRAIN_TIMEOUT = 600
_ROWS = """
SELECT key, asset, thumbnail
FROM exercises
WHERE user_id IS NULL
  AND (asset IS NOT NULL OR thumbnail IS NOT NULL)
ORDER BY key
"""

Row = tuple[str, dict | None, dict | None]


def _whole(media: dict | None) -> bool:
    return bool(media) and all(media.get(field) for field in ('link', 'width', 'height'))


def _descriptor(media: dict) -> dict:
    """What the assets Lambda sends for one object: its S3 key and its size."""
    return {'key': urlsplit(media['link']).path.lstrip('/'), 'width': media['width'], 'height': media['height']}


def reports(rows: list[Row]) -> list[dict]:
    """One `exercise.asset.processed` per exercise that has both of its media."""
    return [
        {
            'type': 'exercise.asset.processed',
            'key': key,
            'asset': _descriptor(asset),
            'thumbnail': _descriptor(thumbnail),
        }
        for key, asset, thumbnail in rows
        if _whole(asset) and _whole(thumbnail)
    ]


def skipped(rows: list[Row]) -> list[str]:
    """Exercises holding media a report can't be made from: one of the two, or one
    with no link or size. The API takes both or neither, so these are left as they
    are, and said."""
    return [key for key, asset, thumbnail in rows if not (_whole(asset) and _whole(thumbnail))]


def hosts(rows: list[Row]) -> Counter:
    """How many media links the rows have on each host."""
    return Counter(
        urlsplit(media['link']).netloc
        for _, asset, thumbnail in rows
        for media in (asset, thumbnail)
        if media and media.get('link')
    )


def readers(sqs, awslambda, url: str) -> list[str]:
    """The states of whatever consumes the queue: empty when nothing is mapped to it."""
    arn = sqs.get_queue_attributes(QueueUrl=url, AttributeNames=['QueueArn'])['Attributes']['QueueArn']
    mappings = awslambda.list_event_source_mappings(EventSourceArn=arn)['EventSourceMappings']
    return [mapping['State'] for mapping in mappings]


def drained(sqs, url: str, timeout: float = DRAIN_TIMEOUT, pause: float = 5) -> bool:
    """Waits until the queue has shown nothing waiting and nothing in flight twice
    running (its counts are approximate), or the timeout passes."""
    empty = 0
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        counts = sqs.get_queue_attributes(
            QueueUrl=url,
            AttributeNames=['ApproximateNumberOfMessages', 'ApproximateNumberOfMessagesNotVisible'],
        )['Attributes']
        empty = empty + 1 if not any(int(count) for count in counts.values()) else 0
        if empty == 2:
            return True
        time.sleep(pause)
    return False


def _read() -> list[Row]:
    with connect() as conn:
        return conn.execute(_ROWS).fetchall()


def _say(rows: list[Row]) -> None:
    for host, count in hosts(rows).most_common():
        print(f'  {count:>4} links on {host}')


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--queue', default=QUEUE, help=f"the API's events queue (default {QUEUE})")
    parser.add_argument('--apply', action='store_true', help='send the reports; without it, only say what would go')
    args = parser.parse_args()

    rows = _read()
    messages = reports(rows)
    print(f'{len(messages)} exercises with media')
    _say(rows)
    for key in skipped(rows):
        print(f'  skipped {key}: it does not hold both an asset and a thumbnail with a link and a size')

    sqs = boto3.client('sqs')
    url = sqs.get_queue_url(QueueName=args.queue)['QueueUrl']
    states = readers(sqs, boto3.client('lambda'), url)
    reading = any(state in {'Enabled', 'Enabling', 'Updating'} for state in states)
    print(f'{args.queue} is read by: {", ".join(states) or "nothing"}')

    if not args.apply:
        print('nothing sent: pass --apply to send them')
        return
    if not reading:
        sys.exit(f'nothing sent: nothing reads {args.queue}, and it drops a message after a day. Enable its consumer.')

    for message in messages:
        sqs.send_message(QueueUrl=url, MessageBody=json.dumps(message))
        time.sleep(PACE)
    print(f'sent {len(messages)} to {args.queue}; waiting for it to drain')

    if not drained(sqs, url):
        sys.exit(f'{args.queue} has not drained in {DRAIN_TIMEOUT}s: look at it and its dead-letter queue')
    print('drained; the links are now:')
    _say(_read())
    print('publish the library again')


if __name__ == '__main__':
    main()
