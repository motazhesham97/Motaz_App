import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/database_provider.dart';
import '../../../features/returns/application/return_providers.dart';
import '../data/follow_up_repository.dart';
import '../data/follow_up_task.dart';
import '../data/follow_up_reminder_preferences.dart';
import 'follow_up_reminder_service.dart';

final followUpReminderPreferencesProvider =
    Provider<FollowUpReminderPreferences>(
      (ref) => FollowUpReminderPreferences(),
    );

final followUpReminderTimeProvider = FutureProvider<DailyReminderTime>((ref) {
  return ref.watch(followUpReminderPreferencesProvider).load();
});

final followUpReminderServiceProvider = Provider<FollowUpReminderService>((
  ref,
) {
  return FollowUpReminderService(
    ref.watch(appDatabaseProvider),
    ref.watch(followUpRepositoryProvider),
    preferences: ref.watch(followUpReminderPreferencesProvider),
  );
});

final followUpRepositoryProvider = Provider<FollowUpRepository>((ref) {
  return FollowUpRepository(
    ref.watch(appDatabaseProvider),
    ref.watch(returnRepositoryProvider),
  );
});

final followUpTasksProvider = StreamProvider<List<FollowUpTask>>((ref) {
  return ref.watch(followUpRepositoryProvider).watchTasks();
});
