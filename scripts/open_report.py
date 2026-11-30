#!/usr/bin/env python3
"""Opens a report's sealed words, which only the holder of the private key can do.

Usage: REPORT_REVIEW_PRIVATE_KEY=<base64> uv run python scripts/open_report.py < sealed.txt

Through uv, since it needs `cryptography`, which the project's environment has
and a bare python3 usually doesn't. Generate the pair with
`uv run python scripts/open_report.py --generate`. The public half goes in
REPORT_REVIEW_KEY on the API, and the private half stays off every server.

When it won't open, the words were sealed to another key or the text changed on
the way here. `--public` prints the public half of REPORT_REVIEW_PRIVATE_KEY, to
compare with the one the environment seals to
(secrets/coaching/report-review-key.txt in its static bucket). And take `sealed`
from psql unformatted, since its aligned output wraps a long value:

    psql -At -c "SELECT sealed FROM reports WHERE id = '<id>'" > sealed.txt

The format is what api/lib/notifications/sealing.dart writes.
"""

import base64
import binascii
import os
import sys

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF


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


def public_of(private_key: str) -> str:
    """The public half of a private key, base64: what REPORT_REVIEW_KEY holds."""
    private = X25519PrivateKey.from_private_bytes(base64.b64decode(private_key))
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


def main(argv: list[str], sealed: str, private_key: str | None) -> str:
    """What to print, or SystemExit with what went wrong."""
    if "--generate" in argv:
        private, public = generate()
        return f"private: {private}\npublic:  {public}"
    if private_key is None:
        raise SystemExit("set REPORT_REVIEW_PRIVATE_KEY to the private half of the review key")
    if "--public" in argv:
        return public_of(private_key)
    try:
        return open_sealed(sealed, private_key)
    except binascii.Error as error:
        raise SystemExit(f"the sealed text is not the base64 that was stored ({error}): copy it again") from None
    except InvalidTag:
        raise SystemExit(
            "it would not open: these words were sealed to another key, or the text changed on the way here.\n"
            f"  this key's public half is {public_of(private_key)}\n"
            "  compare it with the environment's secrets/coaching/report-review-key.txt, "
            "and copy `sealed` with psql -At"
        ) from None


if __name__ == "__main__":
    args = sys.argv[1:]
    stdin = "" if {"--generate", "--public"} & set(args) else sys.stdin.read()
    print(main(args, stdin, os.environ.get("REPORT_REVIEW_PRIVATE_KEY")))
