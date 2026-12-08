part of '../heart_aws.dart';

/// What an AWS service answered when a signed request failed: read off the
/// [AWSHttpException] the signer throws for a status that isn't 2xx.
extension AwsAnswer on AWSHttpException {
  /// The HTTP status, or null when the request never got an answer.
  int? get status {
    return switch (RegExp(r'^AWS API Error: (\d{3})').firstMatch('$underlyingException')) {
      final RegExpMatch match => int.parse(match[1]!),
      null => null,
    };
  }

  /// The service's error code: `<Code>` in an XML body (S3), the last part of
  /// `__type` or `code` in a JSON one (SQS, SNS, Scheduler). Null when the
  /// body names none.
  String? get errorCode {
    final body = '$underlyingException';
    if (RegExp(r'<Code>([^<]+)</Code>').firstMatch(body) case final RegExpMatch match) return match[1];
    if (RegExp(r'"(?:__type|code)"\s*:\s*"([^"]+)"').firstMatch(body) case final RegExpMatch match) {
      return match[1]!.split('#').last;
    }
    return null;
  }

  /// Whether the same request could go through another time: no answer, a
  /// 5xx, a timeout or throttling, or one of the 4xx codes services use for a
  /// moment's trouble (throttling, an expired signature).
  bool get transient {
    final code = errorCode ?? '';
    return switch (status) {
      null => true,
      final int status when status >= 500 || status == 408 || status == 429 => true,
      _ =>
        code.contains('Throttl') ||
            const {
              'SlowDown',
              'RequestTimeout',
              'RequestLimitExceeded',
              'ExpiredToken',
              'RequestExpired',
            }.contains(code),
    };
  }
}
