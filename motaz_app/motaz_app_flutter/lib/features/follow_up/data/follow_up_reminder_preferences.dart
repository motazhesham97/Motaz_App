import 'package:shared_preferences/shared_preferences.dart';

class DailyReminderTime {
  const DailyReminderTime({this.hour = 18, this.minute = 0})
    : assert(hour >= 0 && hour < 24),
      assert(minute >= 0 && minute < 60);

  final int hour;
  final int minute;
  int get minutesSinceMidnight => hour * 60 + minute;

  @override
  bool operator ==(Object other) =>
      other is DailyReminderTime &&
      hour == other.hour &&
      minute == other.minute;
  @override
  int get hashCode => Object.hash(hour, minute);
}

class FollowUpReminderPreferences {
  static const storageKey = 'fastika_follow_up_reminder_minutes';

  Future<DailyReminderTime> load() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final value = prefs.getInt(storageKey);
    if (value == null || value < 0 || value >= 24 * 60) {
      return const DailyReminderTime();
    }
    return DailyReminderTime(hour: value ~/ 60, minute: value % 60);
  }

  Future<void> save(DailyReminderTime time) async {
    if (time.hour < 0 ||
        time.hour > 23 ||
        time.minute < 0 ||
        time.minute > 59) {
      throw ArgumentError('Invalid daily reminder time');
    }
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setInt(storageKey, time.minutesSinceMidnight)) {
      throw StateError('Could not save the daily reminder time');
    }
  }
}
