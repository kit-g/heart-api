"""A boto3 session whose S3 is a dict, for running the key scripts end to end
with no AWS: it is its own `Session`, its own clients, and remembers each write."""

import io

from botocore.exceptions import ClientError


class Bucket:
    def __init__(self, objects: dict[str, str] | None = None):
        self.objects = dict(objects or {})
        self.puts: list[tuple[str, str]] = []
        self.profile = None

    def __call__(self, profile_name, region_name):
        self.profile = profile_name
        return self

    def client(self, name):
        return self

    def get_caller_identity(self):
        return {'Account': '000000000000'}

    def get_object(self, Bucket, Key):  # noqa: N803 (boto3's own names)
        if Key not in self.objects:
            raise ClientError({'Error': {'Code': 'NoSuchKey'}}, 'GetObject')
        return {'Body': io.BytesIO(self.objects[Key].encode())}

    def put_object(self, Bucket, Key, Body, ContentType):  # noqa: N803
        self.puts.append((Key, ContentType))
        self.objects[Key] = Body.decode()

    def list_objects_v2(self, Bucket, Prefix):  # noqa: N803
        found = [{'Key': key} for key in self.objects if key.startswith(Prefix)]
        return {'Contents': found} if found else {}
