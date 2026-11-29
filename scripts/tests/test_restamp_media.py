"""Re-stamping exercise media links (scripts/restamp_media.py, heart-api#518).
No database and no AWS: rows are handed in, and the clients are fakes.

Run scoped: uv run pytest scripts/tests -o pythonpath=scripts -q
"""

import restamp_media
from restamp_media import drained, hosts, readers, reports, skipped


def _row(key: str, host: str | None, ext: str = 'gif') -> tuple:
    if host is None:
        return (key, None, None)
    return (
        key,
        {'link': f'https://{host}/exercises/{key}/asset.{ext}', 'width': 628, 'height': 353},
        {'link': f'https://{host}/exercises/{key}/thumbnail.jpg', 'width': 320, 'height': 180},
    )


def test_a_report_is_what_the_assets_lambda_sends_with_no_host_in_it():
    assert reports([_row('ab-wheel', 'gone.example')]) == [
        {
            'type': 'exercise.asset.processed',
            'key': 'ab-wheel',
            'asset': {'key': 'exercises/ab-wheel/asset.gif', 'width': 628, 'height': 353},
            'thumbnail': {'key': 'exercises/ab-wheel/thumbnail.jpg', 'width': 320, 'height': 180},
        }
    ]


def test_an_exercise_with_one_of_its_media_gets_no_report_and_is_named():
    key, asset, _ = _row('ab-wheel', 'gone.example')
    sizeless = ('arnold-press', {'link': 'https://gone.example/exercises/arnold-press/asset.gif'}, asset)
    rows = [(key, asset, None), sizeless, _row('bench-press', 'media.example', 'png')]
    assert [report['key'] for report in reports(rows)] == ['bench-press']
    assert skipped(rows) == ['ab-wheel', 'arnold-press']


def test_hosts_count_every_link_the_rows_hold():
    key, asset, _ = _row('ab-wheel', 'gone.example')
    rows = [(key, asset, None), _row('arnold-press', 'gone.example'), _row('bench-press', 'media.example')]
    assert hosts(rows) == {'gone.example': 3, 'media.example': 2}


class _Sqs:
    """Answers each read of the queue's counts with the next of `counts`."""

    def __init__(self, counts: list[tuple[int, int]] | None = None):
        self.counts = list(counts or [])
        self.asked: list[list[str]] = []

    def get_queue_attributes(self, QueueUrl, AttributeNames):  # noqa: N803 (boto3's own names)
        self.asked.append(AttributeNames)
        if AttributeNames == ['QueueArn']:
            return {'Attributes': {'QueueArn': 'arn:aws:sqs:x:1:heart-api-events'}}
        waiting, flying = self.counts.pop(0) if len(self.counts) > 1 else self.counts[0]
        return {
            'Attributes': {
                'ApproximateNumberOfMessages': str(waiting),
                'ApproximateNumberOfMessagesNotVisible': str(flying),
            }
        }


class _Lambda:
    def __init__(self, states: list[str]):
        self.states = states
        self.asked: list[str] = []

    def list_event_source_mappings(self, EventSourceArn):  # noqa: N803
        self.asked.append(EventSourceArn)
        return {'EventSourceMappings': [{'State': state} for state in self.states]}


def test_readers_are_the_states_of_what_is_mapped_to_the_queue():
    awslambda = _Lambda(['Disabled'])
    assert readers(_Sqs(), awslambda, 'https://queue') == ['Disabled']
    assert awslambda.asked == ['arn:aws:sqs:x:1:heart-api-events']
    assert readers(_Sqs(), _Lambda([]), 'https://queue') == []


def test_drained_wants_the_queue_empty_twice_running(monkeypatch):
    monkeypatch.setattr(restamp_media.time, 'sleep', lambda _: None)
    # empty once, then a message in flight again: the first empty read was not the end
    sqs = _Sqs([(3, 2), (0, 0), (0, 1), (0, 0), (0, 0)])
    assert drained(sqs, 'https://queue') is True
    assert len(sqs.asked) == 5


def test_a_queue_that_never_empties_is_not_drained(monkeypatch):
    monkeypatch.setattr(restamp_media.time, 'sleep', lambda _: None)
    clock = iter(range(100))
    monkeypatch.setattr(restamp_media.time, 'monotonic', lambda: next(clock))
    assert drained(_Sqs([(4, 0)]), 'https://queue', timeout=5) is False
