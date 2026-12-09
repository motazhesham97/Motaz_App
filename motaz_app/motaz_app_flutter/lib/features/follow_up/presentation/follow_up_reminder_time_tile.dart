import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/background/background_tasks.dart';
import '../application/follow_up_providers.dart';
import '../data/follow_up_reminder_preferences.dart';

class FollowUpReminderTimeTile extends ConsumerStatefulWidget {
  const FollowUpReminderTimeTile({super.key});
  @override
  ConsumerState<FollowUpReminderTimeTile> createState() =>
      _FollowUpReminderTimeTileState();
}

class _FollowUpReminderTimeTileState
    extends ConsumerState<FollowUpReminderTimeTile> {
  bool _saving = false;

  @override
  Widget build(BuildContext context) {
    final selected = ref.watch(followUpReminderTimeProvider);
    return ListTile(
      leading: const Icon(Icons.notifications_active_outlined),
      title: const Text('وقت التنبيه اليومي'),
      trailing: SizedBox(
        width: 112,
        height: 48,
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: _saving
              ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : selected.when(
                  data: (time) => TextButton.icon(
                    key: const ValueKey('follow-up-reminder-time'),
                    onPressed: () => _chooseTime(time),
                    icon: const Icon(Icons.schedule),
                    label: Text(
                      TimeOfDay(
                        hour: time.hour,
                        minute: time.minute,
                      ).format(context),
                    ),
                  ),
                  loading: () => const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  error: (_, _) => IconButton(
                    tooltip: 'إعادة تحميل الوقت',
                    icon: const Icon(Icons.refresh),
                    onPressed: () =>
                        ref.invalidate(followUpReminderTimeProvider),
                  ),
                ),
        ),
      ),
    );
  }

  Future<void> _chooseTime(DailyReminderTime current) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: current.hour, minute: current.minute),
      initialEntryMode: TimePickerEntryMode.input,
    );
    if (picked == null || !mounted) {
      return;
    }
    final next = DailyReminderTime(hour: picked.hour, minute: picked.minute);
    if (next == current) {
      return;
    }
    setState(() => _saving = true);
    try {
      final scheduled = await ref
          .read(followUpReminderServiceProvider)
          .updateTime(next);
      if (!mounted) {
        return;
      }
      ref.invalidate(followUpReminderTimeProvider);
      if (!scheduled) {
        await BackgroundTasks.requestReminders();
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              scheduled
                  ? 'تم تغيير وقت التنبيه وإعادة جدولة الإشعارات'
                  : 'تم حفظ الوقت، وستُعاد جدولة الإشعارات في الخلفية',
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ref.invalidate(followUpReminderTimeProvider);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('تعذر تحديث وقت التنبيه. أعد المحاولة.'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }
}
