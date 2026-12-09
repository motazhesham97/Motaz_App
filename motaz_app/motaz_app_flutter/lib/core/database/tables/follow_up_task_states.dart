import 'package:drift/drift.dart';

class FollowUpTaskStates extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get taskKey => text().unique()();
  TextColumn get episodeKey => text()();
  DateTimeColumn get firstSeenAt => dateTime()();
  DateTimeColumn get snoozedUntil => dateTime().nullable()();
  TextColumn get lastNotifiedDay => text().nullable()();
}
