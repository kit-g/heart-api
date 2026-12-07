import 'package:heart/oauth/protocol.dart';
import 'package:heart_models/heart_models.dart';

abstract class ApiException implements Model {
  int get statusCode;

  /// A stable, machine-readable identifier for this failure, emitted as `code`
  /// in every error body. Unlike the human `reason`/`message`, it is never
  /// reworded, so a client can branch on it — e.g. tell the `goal_limit`
  /// rejection apart from any other 400 without matching prose. It always
  /// defaults to the category (`bad_request`, `not_found`, …); specific
  /// failures override it.
  String get code;
}

class NotFound implements ApiException {
  final String type;
  final String id;
  @override
  final String code;

  const new({
    required this.type,
    required this.id,
    this.code = 'not_found',
  });

  @override
  String toString() {
    return '$type #$id not found';
  }

  @override
  Map<String, dynamic> toMap() {
    return {'error': 'not found', 'code': code, 'message': toString()};
  }

  @override
  int get statusCode => 404;
}

class NoContent implements ApiException {
  const new();

  @override
  String get code => 'no_content';

  @override
  Map<String, dynamic> toMap() {
    throw UnimplementedError(); // no body
  }

  @override
  int get statusCode => 204;
}

class BadRequest implements ApiException {
  final String reason;
  @override
  final String code;
  final Map? payload;

  const new({
    required this.reason,
    this.code = 'bad_request',
    this.payload,
  });

  @override
  Map<String, dynamic> toMap() {
    return {'error': 'bad request', 'code': code, 'reason': reason};
  }

  @override
  int get statusCode => 400;

  @override
  String toString() {
    if (payload != null) {
      return '$runtimeType: $reason, $payload';
    }
    return '$runtimeType: $reason';
  }
}

class Conflict implements ApiException {
  final String reason;
  @override
  final String code;

  /// What the caller needs to try again, such as the current revision.
  final Map<String, dynamic> payload;

  const new({required this.reason, this.code = 'conflict', this.payload = const {}});

  @override
  int get statusCode => 409;

  @override
  Map<String, dynamic> toMap() => {'error': 'conflict', 'code': code, 'reason': reason, ...payload};
}

class Forbidden implements ApiException {
  final String reason;
  @override
  final String code;

  /// What else the refusal says, beside the code, such as when it ends.
  final Map<String, dynamic> payload;

  const new({required this.reason, this.code = 'forbidden', this.payload = const {}});

  @override
  int get statusCode => 403;

  @override
  Map<String, dynamic> toMap() {
    return {
      'error': 'forbidden',
      'code': code,
      'reason': reason,
      ...payload,
    };
  }
}

/// A good token without the scope a route needs: a `403` with the
/// `insufficient_scope` challenge, naming what the token holds and [needed].
class InsufficientScope implements ApiException {
  final List<String> held;
  final Scope needed;

  const new({required this.held, required this.needed});

  @override
  int get statusCode => 403;

  @override
  String get code => 'insufficient_scope';

  @override
  Map<String, dynamic> toMap() {
    return {
      'error': 'forbidden',
      'code': code,
      'reason': 'this needs the ${needed.value} scope',
    };
  }
}

class UnsupportedMediaType implements ApiException {
  final String reason;
  @override
  final String code;

  const new({required this.reason, this.code = 'unsupported_media_type'});

  @override
  int get statusCode => 415;

  @override
  Map<String, dynamic> toMap() {
    return {
      'error': 'unsupported media type',
      'code': code,
      'reason': reason,
    };
  }

  @override
  String toString() => '$runtimeType: $reason';
}

/// `/events` failed on a record that may go through another time: the one
/// answer the Lambda adapter turns into a failed invocation
/// (`AWS_LWA_ERROR_STATUS_CODES`), so SQS delivers the message again and, past
/// its tries, parks it in the dead-letter queue. No other route answers it.
class RetryEvent implements ApiException {
  final String reason;

  const new({required this.reason});

  static const status = 599;

  @override
  int get statusCode => status;

  @override
  String get code => 'retry_event';

  @override
  Map<String, dynamic> toMap() => {'error': 'retry', 'code': code, 'reason': reason};

  @override
  String toString() => '$runtimeType: $reason';
}

class NotImplemented implements ApiException {
  final String reason;
  @override
  final String code;

  const new({required this.reason, this.code = 'not_implemented'});

  @override
  int get statusCode => 501;

  @override
  Map<String, dynamic> toMap() {
    return {
      'error': 'not implemented',
      'code': code,
      'reason': reason,
    };
  }
}

class Unauthorized implements ApiException {
  final String reason;
  @override
  final String code;

  const new({required this.reason, this.code = 'unauthorized'});

  @override
  int get statusCode => 401;

  @override
  Map<String, dynamic> toMap() {
    return {'error': 'unauthorized', 'code': code, 'reason': reason};
  }
}

class TooManyRequests implements ApiException {
  final String reason;

  /// Whole seconds until the window that ran out restarts; the `Retry-After`.
  final int retryAfter;

  @override
  final String code;

  const new({required this.reason, required this.retryAfter, this.code = 'rate_limited'});

  @override
  int get statusCode => 429;

  @override
  Map<String, dynamic> toMap() {
    return {'error': 'too many requests', 'code': code, 'reason': reason, 'retryAfter': retryAfter};
  }
}
