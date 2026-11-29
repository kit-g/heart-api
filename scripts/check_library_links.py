"""
Request every media link in a generated exercise library, and fail if one
doesn't load (heart-api#518).

The library's `asset.link` and `thumbnail.link` are whole links, stored when
each upload was processed. Nothing else notices when they stop loading: a moved
media host or a deleted object leaves the API and the publish job as green as
before, and the app showing placeholders. scripts/publish_library.sh runs this
on what it generated, before it uploads anything.

Usage: python scripts/check_library_links.py <dir>

<dir> holds the generator's output: one <locale>.json per locale and index.json.
Each distinct link is requested once (HEAD), whichever locale files name it. A
link loads when it answers 2xx with an image: a host that answers a missing
object with a page does not pass.

Exit 1 lists what didn't load, by host. When a whole host is gone, the links
were left behind by a host move: scripts/restamp_media.py puts them on the host
the API serves from now.

What it does not do: tell a link on a host the API has moved away from, while
that host still serves it. Such a link still loads for the app; it fails here on
the day it stops.
"""

import http.client
import json
import sys
import time
import urllib.error
import urllib.request
from collections import defaultdict
from collections.abc import Callable, Iterable
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import urlsplit

ATTEMPTS = 3
TIMEOUT = 10
WORKERS = 16
# how many failing links of one host are listed before the rest are only counted
LISTED = 10
# statuses that say "not now" and not "no"
_RETRIED = {408, 429}


def media_links(library: dict) -> set[str]:
    """Every asset and thumbnail link a locale file names."""
    return {
        media['link']
        for exercise in library['exercises']
        for media in (exercise.get('asset'), exercise.get('thumbnail'))
        if media and media.get('link')
    }


def head(link: str) -> str | None:
    """Why the link doesn't load, or None when it does. A refusal that could pass
    on another try (a timeout, a dropped connection, a 5xx, a 429) gets ATTEMPTS
    of them; one that can't (a 403, a link that isn't one, a page where an image
    should be) is final."""
    reason = None
    for attempt in range(ATTEMPTS):
        if attempt:
            time.sleep(attempt)
        try:
            with urllib.request.urlopen(urllib.request.Request(link, method='HEAD'), timeout=TIMEOUT) as response:
                kind = response.headers.get_content_type()
                return None if kind.startswith('image/') else f'not an image: {kind}'
        except (ValueError, http.client.InvalidURL) as error:
            return f'not a link: {error}'
        except urllib.error.HTTPError as error:
            reason = f'HTTP {error.code}'
            if error.code < 500 and error.code not in _RETRIED:
                return reason
        except (OSError, http.client.HTTPException) as error:
            reason = str(getattr(error, 'reason', None) or error) or type(error).__name__
    return reason


def failures(links: Iterable[str], check: Callable[[str], str | None] = head) -> dict[str, dict[str, str]]:
    """The links that don't load, by host: {host: {link: reason}}."""
    ordered = sorted(links)
    with ThreadPoolExecutor(max_workers=WORKERS) as pool:
        reasons = list(pool.map(check, ordered))
    failed: dict[str, dict[str, str]] = defaultdict(dict)
    for link, reason in zip(ordered, reasons, strict=True):
        if reason is not None:
            failed[urlsplit(link).netloc][link] = reason
    return dict(failed)


def report(failed: dict[str, dict[str, str]], total: int) -> str:
    count = sum(map(len, failed.values()))
    lines = [f"{count} of {total} media links don't load:"]
    for host, links in sorted(failed.items()):
        lines.append(f'  {host}: {len(links)}')
        ordered = sorted(links.items())
        lines.extend(f'    {link} ({reason})' for link, reason in ordered[:LISTED])
        if len(ordered) > LISTED:
            lines.append(f'    and {len(ordered) - LISTED} more')
    if count == total:
        lines.append('Nothing loaded at all: first make sure this machine can reach the host.')
    lines.append('If a media host moved, scripts/restamp_media.py puts the links on the one the API serves from now.')
    return '\n'.join(lines)


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(f'usage: {sys.argv[0]} <dir>')
    files = sorted(path for path in Path(sys.argv[1]).glob('*.json') if path.name != 'index.json')
    if not files:
        sys.exit(f'no locale files in {sys.argv[1]}')

    links = set().union(*(media_links(json.loads(path.read_text())) for path in files))
    failed = failures(links)
    if failed:
        sys.exit(report(failed, len(links)))
    print(f'all {len(links)} media links load')


if __name__ == '__main__':
    main()
