import 'package:heart/db/db.dart' show apiExceptionForDbError;
import 'package:heart/models/errors.dart';
import 'package:heart_aws/heart_aws.dart';

/// What an event handler's failure means for its record.
extension EventFailure on Object {
  /// Whether it will fail the same way however often the record is tried: the
  /// caller's mistake, a shape this build can't read, a row that will never
  /// resolve, an AWS answer that isn't a moment's trouble. Anything else (a
  /// pool timeout, a 5xx, throttling) is worth another try.
  bool get permanent {
    return switch (this) {
      ApiException(statusCode: 408 || 429) => false,
      ApiException(:final statusCode) => (statusCode >= 400 && statusCode < 500) || statusCode == 501,
      TypeError() || FormatException() || ArgumentError() => true,
      final AWSHttpException e => !e.transient,
      final Object e => apiExceptionForDbError(e) != null,
    };
  }
}
