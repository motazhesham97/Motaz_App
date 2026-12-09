import 'package:flutter_test/flutter_test.dart';
import 'package:motaz_app_flutter/core/background/background_tasks.dart';
import 'package:workmanager/workmanager.dart';

class _Scheduler implements Workmanager {
  final calls = <Invocation>[];
  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls.add(invocation);
    return Future<void>.value();
  }
}

void main() {
  test(
    'pending sync keeps running work and falls back when expedited quota is exhausted',
    () async {
      final scheduler = _Scheduler();
      await BackgroundTasks.enqueueSync(scheduler);
      final call = scheduler.calls.single;
      expect(call.memberName, #registerOneOffTask);
      expect(call.namedArguments[#existingWorkPolicy], ExistingWorkPolicy.keep);
      expect(
        call.namedArguments[#outOfQuotaPolicy],
        OutOfQuotaPolicy.runAsNonExpeditedWorkRequest,
      );
      expect(
        (call.namedArguments[#constraints] as Constraints).networkType,
        NetworkType.connected,
      );
      await BackgroundTasks.enqueueSync(scheduler, expedited: false);
      expect(scheduler.calls.last.namedArguments[#outOfQuotaPolicy], isNull);
    },
  );
  test(
    'periodic downloads need network but local reminders work offline',
    () async {
      final scheduler = _Scheduler();
      await BackgroundTasks.registerPeriodicWork(scheduler);
      expect(scheduler.calls, hasLength(2));
      final sync = scheduler.calls.first;
      final reminder = scheduler.calls.last;
      expect(sync.memberName, #registerPeriodicTask);
      expect(sync.positionalArguments[1], BackgroundTasks.syncTask);
      expect(
        (sync.namedArguments[#constraints] as Constraints).networkType,
        NetworkType.connected,
      );
      expect(sync.namedArguments[#frequency], const Duration(minutes: 15));
      expect(reminder.positionalArguments[1], BackgroundTasks.reminderTask);
      expect(reminder.namedArguments[#constraints], isNull);
      expect(
        reminder.namedArguments[#existingWorkPolicy],
        ExistingPeriodicWorkPolicy.keep,
      );
    },
  );
}
