#!/usr/bin/env python3
"""Opens a report's sealed words, which only the holder of the private key can do.

Usage: uv run python scripts/open_report.py --env dev|prod < sealed.txt

Through uv, since it needs `cryptography`, which the project's environment has
and a bare python3 usually doesn't.

`--env` reads the private half from that environment's static bucket
(secrets/review/, with the heart-<env> profile), where scripts/coaching_keys.py
put it when it made the pair, and tries the halves it retired after it, so a
report sealed before a replacement still opens. Why the API can't read that
prefix is in docs/2026-11-01.coaching.md. Without `--env`,
REPORT_REVIEW_PRIVATE_KEY is the private half.

When it won't open, the words were sealed to another key or the text changed on
the way here. `--public` prints the public half of the private key, to compare
with the one the environment seals to (secrets/coaching/report-review-key.txt,
and REPORT_REVIEW_KEY on the API). And take `sealed` from psql unformatted,
since its aligned output wraps a long value:

    psql -At -c "SELECT sealed FROM reports WHERE id = '<id>'" > sealed.txt

`--generate` prints a new pair and stores nothing; coaching_keys.py is what
makes an environment's.

The format is what api/lib/notifications/sealing.dart writes.
"""

import argparse
import base64
import binascii
import os
import sys

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

REGION = "ca-central-1"
PRIVATE_KEY = "secrets/review/report-review-private-key.txt"
RETIRED = "secrets/review/retired/"
VARIABLE = "REPORT_REVIEW_PRIVATE_KEY"


def generate() -> tuple[str, str]:
    """A new pair, as (private, public), base64."""
    private = X25519PrivateKey.generate()
    return (
        base64.b64encode(
            private.private_bytes(
                serialization.Encoding.Raw, serialization.PrivateFormat.Raw, serialization.NoEncryption()
            )
        ).decode(),
        base64.b64encode(
            private.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        ).decode(),
    )


def static_bucket(session) -> str:
    account = session.client("sts").get_caller_identity()["Account"]
    return f"{account}-{REGION}-static"


def stored(env: str, session=None) -> tuple[str | None, list[str], str]:
    """What an environment's bucket holds: the private half in use (None when it
    holds none), the ones retired before it, newest first, and where that is."""
    from botocore.exceptions import ClientError

    if session is None:
        import boto3

        session = boto3.Session(profile_name=f"heart-{env}", region_name=REGION)
    bucket, s3 = static_bucket(session), session.client("s3")

    def read(key: str) -> str | None:
        try:
            return s3.get_object(Bucket=bucket, Key=key)["Body"].read().decode().strip() or None
        except ClientError as error:
            if error.response["Error"]["Code"] in ("NoSuchKey", "404"):
                return None
            raise

    listed = s3.list_objects_v2(Bucket=bucket, Prefix=RETIRED).get("Contents", [])
    retired = [read(item["Key"]) for item in sorted(listed, key=lambda item: item["Key"], reverse=True)]
    return read(PRIVATE_KEY), [key for key in retired if key], f"s3://{bucket}/secrets/review/"


def is_key(value: str) -> bool:
    """Whether this is 32 bytes of base64, which is all a half of the pair is."""
    try:
        return len(base64.b64decode(value, validate=True)) == 32
    except ValueError:
        return False


def public_of(private_key: str) -> str:
    """The public half of a private key, base64: what REPORT_REVIEW_KEY holds."""
    private = X25519PrivateKey.from_private_bytes(base64.b64decode(private_key, validate=True))
    return base64.b64encode(
        private.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    ).decode()


def open_sealed(sealed: str, private_key: str) -> str:
    # strict, and whitespace apart: a copy that picked up anything else must not
    # decode to different bytes and fail as if the key were wrong
    raw = base64.b64decode("".join(sealed.split()), validate=True)
    ephemeral, nonce, box = raw[:32], raw[32:44], raw[44:]
    shared = X25519PrivateKey.from_private_bytes(base64.b64decode(private_key)).exchange(
        X25519PublicKey.from_public_bytes(ephemeral)
    )
    key = HKDF(algorithm=hashes.SHA256(), length=32, salt=None, info=b"heart-report").derive(shared)
    return ChaCha20Poly1305(key).decrypt(nonce, box, None).decode()


def private_halves(env: str | None, environ: dict[str, str], session=None) -> tuple[list[str], str]:
    """The private halves to try, the one in use first, and where they came from.
    `--env` is the bucket and nothing else; without it, the variable."""
    if env:
        current, retired, where = stored(env, session)
        if not current and not retired:
            raise SystemExit(f"{where} holds no private half: scripts/coaching_keys.py {env} says what it has")
        halves = [current, *retired] if current else retired
    elif environ.get(VARIABLE):
        halves, where = [environ[VARIABLE].strip()], VARIABLE
    else:
        raise SystemExit(f"no private half: pass --env dev|prod to read that environment's bucket, or set {VARIABLE}")
    if not is_key(halves[0]):
        raise SystemExit(f"the private half from {where} is not a key: it is 32 bytes of base64 and nothing else")
    return [half for half in halves if is_key(half)], where


def opened(sealed: str, halves: list[str], where: str) -> str:
    """The words, opened with whichever half opens them, or SystemExit with why not."""
    try:
        if len(base64.b64decode("".join(sealed.split()), validate=True)) < 60:
            raise SystemExit("the sealed text is too short to be a report: copy it again")
    except binascii.Error as error:
        raise SystemExit(f"the sealed text is not the base64 that was stored ({error}): copy it again") from None
    for half in halves:
        try:
            return open_sealed(sealed, half)
        except InvalidTag:
            continue
    tried = ", ".join(public_of(half) for half in halves)
    raise SystemExit(
        "it would not open: these words were sealed to another key, or the text changed on the way here.\n"
        f"  the private half came from {where}; its public half is {tried}\n"
        "  compare that with the environment's secrets/coaching/report-review-key.txt, "
        "and copy `sealed` with psql -At"
    )


def main(argv: list[str], environ: dict[str, str], read_sealed, session=None) -> str:
    """What to print, or SystemExit with what went wrong."""
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--env", choices=["dev", "prod"], help="read the private half from this environment's bucket")
    parser.add_argument("--public", action="store_true", help="print the private half's public half, open nothing")
    parser.add_argument("--generate", action="store_true", help="print a new pair, store nothing")
    args = parser.parse_args(argv)

    if args.generate:
        private, public = generate()
        return f"private: {private}\npublic:  {public}"
    halves, where = private_halves(args.env, environ, session)
    if args.public:
        return public_of(halves[0])
    return opened(read_sealed(), halves, where)


if __name__ == "__main__":
    print(main(sys.argv[1:], dict(os.environ), sys.stdin.read))
