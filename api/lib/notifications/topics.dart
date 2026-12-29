import 'package:heart_models/heart_models.dart';

/// Every push Heart can send. A new one is an entry here and its copy in
/// `templates.dart`: no migration and no app release.
enum PushTopic {
  commentCreated(
    key: 'comment.created',
    group: 'comments',
    fallback: instant,
    options: [instant, off],
    channel: 'comments',
    perPersonAs: [.coach, .student, .peer],
  ),
  reactionCreated(
    key: 'reaction.created',
    group: 'reactions',
    fallback: instant,
    options: [instant, off],
    channel: 'reactions',
    perPersonAs: [.coach, .student, .peer],
  ),
  coachingMessage(
    key: 'coaching.message',
    group: 'coaching',
    fallback: instant,
    options: [instant, off],
    channel: 'messages',
    perPersonAs: [.coach, .student, .peer],
  ),
  coachingWorkoutDigest(
    key: 'coaching.workout_digest',
    group: 'coaching',
    fallback: daily,
    options: [daily, off],
    channel: 'coaching',
    collapses: true,
  ),
  invitationAccepted(
    key: 'coaching.invitation_accepted',
    group: 'coaching',
    fallback: instant,
    options: [instant, off],
    channel: 'coaching',
  ),
  programReceived(
    key: 'coaching.program_received',
    group: 'coaching',
    fallback: instant,
    options: [instant, off],
    channel: 'coaching',
    perPersonAs: [.student],
  ),

  /// The plans say nothing a push could, so one waiting for an offline phone stands
  /// for the ones after it.
  plansReceived(
    key: 'coaching.plans_received',
    group: 'coaching',
    fallback: instant,
    options: [instant, off],
    channel: 'coaching',
    collapses: true,
    perPersonAs: [.student],
  ),

  /// One waiting for an offline phone stands for the ones after it from the same client.
  checkInReceived(
    key: 'coaching.check_in_received',
    group: 'coaching',
    fallback: instant,
    options: [instant, off],
    channel: 'coaching',
    collapses: true,
    perPersonAs: [.coach],
  ),

  /// Only to a client who asked for it. The second one for a date, or the next date's,
  /// says what the one still waiting does.
  checkInDue(
    key: 'coaching.check_in_due',
    group: 'coaching',
    fallback: instant,
    options: [instant, off],
    channel: 'coaching',
    collapses: true,
    perPersonAs: [.student],
  ),

  /// Wakes the app to fetch what changed. It says nothing, so nothing to choose.
  programChanged(key: 'coaching.program_changed', group: 'coaching', silent: true),

  /// Wakes the app to drop a conversation someone deleted for both sides.
  threadCleared(key: 'coaching.thread_cleared', group: 'coaching', silent: true),

  /// Wakes the app to look at the other person's devices.
  devicesChanged(key: 'security.devices_changed', group: 'security', silent: true),

  /// Wakes the app to read its key queue: something arrived for one of its devices.
  /// Each for one device says the same, so one waiting for an offline phone stands
  /// for them all; one for another device of the account doesn't ([collapseKey]).
  queueWaiting(key: 'security.queue_waiting', group: 'security', silent: true, collapses: true),
  ;

  static const instant = 'instant';
  static const daily = 'daily';
  static const off = 'off';

  final String key;
  final String group;
  final String fallback;
  final List<String> options;
  final bool silent;
  final String? channel;

  /// Whether a newer push of this topic replaces one still waiting for an
  /// offline device. Only for a topic whose pushes all say the same thing: two
  /// messages, or two people's device changes, are two things to hear about.
  final bool collapses;

  /// The reader's roles in a connection for which a choice about one person reaches
  /// a push: the side this topic is sent to, about that person (`notify`'s
  /// `actorId`, or the connection it names). Empty where no such choice can matter:
  /// the daily digest, which goes while the topic or anyone at all still wants it,
  /// and `coaching.invitation_accepted`, which goes once, before anyone could
  /// choose for that person.
  final List<ConnectionRole> perPersonAs;

  new({
    required this.key,
    required this.group,
    this.fallback = instant,
    this.options = const [],
    this.silent = false,
    this.channel,
    this.collapses = false,
    this.perPersonAs = const [],
  });

  /// What a newer push of this topic replaces a waiting one under, when it
  /// [collapses]. A wake names a device, and every app of the account hears it and
  /// acts only on its own, so a wake for the tablet must not replace the one still
  /// waiting for the phone. Plans from one coach say nothing of another's, nor a
  /// check-in from one client of another's.
  String collapseKey(Map<String, String> data) {
    return switch ((this, data)) {
      (queueWaiting, {'deviceId': final String deviceId}) => '$key:$deviceId',
      (plansReceived, {'coachId': final String coachId}) => '$key:$coachId',
      (checkInReceived, {'clientId': final String clientId}) => '$key:$clientId',
      (checkInDue, {'connectionId': final String connectionId}) => '$key:$connectionId',
      _ => key,
    };
  }

  static PushTopic? of(String key) {
    for (final topic in values) {
      if (topic.key == key) return topic;
    }
    return null;
  }

  /// What a person can change: a silent push isn't theirs to choose.
  static Iterable<PushTopic> get settable => values.where((topic) => !topic.silent);

  /// What [forPerson] and [forTopic] make of this topic. A word this topic doesn't
  /// offer, such as one a later version stored, falls back to the default.
  String deliveryFor({String? forPerson, String? forTopic}) {
    for (final said in [forPerson, forTopic]) {
      if (said != null && options.contains(said)) return said;
    }
    return fallback;
  }
}
