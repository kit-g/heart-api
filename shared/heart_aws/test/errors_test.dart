import 'package:heart_aws/heart_aws.dart';
import 'package:test/test.dart';

AWSHttpException _answered(String text) => AWSHttpException(
  AWSHttpRequest(method: AWSHttpMethod.get, uri: Uri.parse('https://example.amazonaws.com/')),
  text,
);

void main() {
  test('reads the status and the code of an XML answer', () {
    final error = _answered('AWS API Error: 404\nBody: <Error><Code>NoSuchKey</Code></Error>');
    expect(error.status, 404);
    expect(error.errorCode, 'NoSuchKey');
    expect(error.transient, isFalse);
  });

  test('reads the code of a JSON answer', () {
    final error = _answered('AWS API Error: 400\nBody: {"__type":"com.amazonaws.sqs#ThrottlingException"}');
    expect(error.errorCode, 'ThrottlingException');
    expect(error.transient, isTrue, reason: 'throttling answers 400');
  });

  test("what is a moment's trouble and what isn't", () {
    expect(_answered('AWS API Error: 503\nBody: <Error><Code>SlowDown</Code></Error>').transient, isTrue);
    expect(_answered('AWS API Error: 400\nBody: <Error><Code>RequestTimeout</Code></Error>').transient, isTrue);
    expect(_answered('AWS API Error: 429\nBody: ').transient, isTrue);
    expect(_answered('AWS API Error: 403\nBody: <Error><Code>AccessDenied</Code></Error>').transient, isFalse);
    expect(AWSHttpException(AWSHttpRequest(method: AWSHttpMethod.get, uri: Uri.parse('https://x/'))).transient, isTrue);
  });
}
