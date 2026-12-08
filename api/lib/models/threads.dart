import 'package:heart_models/heart_models.dart';

/// Reads a thread's items as the build asking can show them.
abstract interface class ApiThreadService implements ThreadService {
  /// As [ThreadService.getThreadItems], holding only items of [kinds], the
  /// kinds the reader's build shows. A build that shows every kind it is sent
  /// as a message must never be sent another.
  @override
  Future<Page<ThreadItem>> getThreadItems({
    required String userId,
    required String threadId,
    String? since,
    String? before,
    String? subjectType,
    String? subjectId,
    int limit,
    Set<String> kinds,
  });
}
