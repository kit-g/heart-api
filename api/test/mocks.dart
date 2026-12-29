import 'package:heart/db/db.dart';
import 'package:heart/globals/config.dart';
import 'package:heart/middleware/events.dart';
import 'package:heart/models/anomalies.dart';
import 'package:heart/models/apple.dart';
import 'package:heart/models/creates.dart';
import 'package:heart/models/threads.dart';
import 'package:heart/models/exercise_preferences.dart';
import 'package:heart/models/exercises.dart';
import 'package:heart/models/exports.dart';
import 'package:heart/models/images.dart';
import 'package:heart/models/imports.dart';
import 'package:heart/models/profile.dart';
import 'package:heart/models/programs.dart';
import 'package:heart/models/day_plans.dart';
import 'package:heart/models/sealed_entries.dart';
import 'package:heart/models/check_ins.dart';
import 'package:heart/models/skips.dart';
import 'package:heart/models/tokens.dart';
import 'package:heart/models/workouts.dart';
import 'package:heart/storage/s3.dart';
import 'package:heart_models/heart_models.dart' hide ExerciseService, WorkoutService, TemplateService;
import 'package:heart/models/coach_library.dart';
import 'package:heart/models/program_changes.dart';
import 'package:heart/models/roster.dart';
import 'package:mockito/annotations.dart';

@GenerateMocks([
  AppConfig,
  Database,
  Storage,
  ApiProfileService,
  ApiAnomalyService,
  ApiImageDbService,
  ApiImageStorageService,
  ApiWorkoutService,
  IdempotentTemplateService,
  IdempotentTemplateFolderService,
  ExerciseService,
  ChartPreferenceService,
  ApiExercisePreferenceService,
  IdempotentGoalService,
  ProgramService,
  SkipService,
  DayPlanService,
  SealedEntryService,
  CheckInService,
  CommentService,
  ReactionService,
  ConnectionsService,
  InvitationService,
  PushService,
  KeyService,
  ApiThreadService,
  RosterService,
  CoachLibraryService,
  ProgramChangeService,
  CoachNoteService,
  ReportService,
  DeviceService,
  EventPublisher,
  AppleIdentityService,
  ApiTokenService,
  ExportStorage,
  ImportStorage,
])
void main() {}
