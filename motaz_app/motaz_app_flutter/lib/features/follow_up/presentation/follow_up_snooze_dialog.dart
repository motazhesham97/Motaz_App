import 'package:flutter/material.dart';

import '../application/follow_up_reminder_plan.dart';
import '../data/follow_up_reminder_preferences.dart';

Future<DateTime?> showFollowUpSnoozeDialog(
  BuildContext context, {
  DateTime? now,
  DailyReminderTime time = const DailyReminderTime(),
}) {
  final today = now ?? DateTime.now();
  var selected = 0;
  DateTime? pickedDate;
  const labels = ['يوم', 'يومين', 'ثلاثة أيام', 'أسبوع', 'شهر', 'اختيار تاريخ'];
  return showDialog<DateTime>(
    context: context,
    builder: (dialogContext) {
      return StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('ذكرني بعد'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LayoutBuilder(
                  builder: (context, constraints) => Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (var index = 0; index < labels.length; index++)
                        SizedBox(
                          width: (constraints.maxWidth - 8) / 2,
                          child: ChoiceChip(
                            label: Text(labels[index]),
                            selected: selected == index,
                            onSelected: (_) async {
                              if (index == 5) {
                                final earliest = nextDailyReminder(
                                  today,
                                  time: time,
                                );
                                final date = await showDatePicker(
                                  context: dialogContext,
                                  initialDate: pickedDate ?? earliest,
                                  firstDate: DateTime(
                                    earliest.year,
                                    earliest.month,
                                    earliest.day,
                                  ),
                                  lastDate: DateTime(today.year + 10, 12, 31),
                                );
                                if (date == null || !dialogContext.mounted) {
                                  return;
                                }
                                setState(() {
                                  pickedDate = date;
                                  selected = index;
                                });
                              } else {
                                setState(() => selected = index);
                              }
                            },
                          ),
                        ),
                    ],
                  ),
                ),
                if (selected == 5 && pickedDate != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    '${pickedDate!.year}-${pickedDate!.month.toString().padLeft(2, '0')}-${pickedDate!.day.toString().padLeft(2, '0')}',
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                final date = switch (selected) {
                  0 => DateTime(
                    today.year,
                    today.month,
                    today.day + 1,
                    today.hour,
                    today.minute,
                  ),
                  1 => DateTime(
                    today.year,
                    today.month,
                    today.day + 2,
                    today.hour,
                    today.minute,
                  ),
                  2 => DateTime(
                    today.year,
                    today.month,
                    today.day + 3,
                    today.hour,
                    today.minute,
                  ),
                  3 => DateTime(
                    today.year,
                    today.month,
                    today.day + 7,
                    today.hour,
                    today.minute,
                  ),
                  4 => snoozeForMonth(today),
                  _ => DateTime(
                    pickedDate!.year,
                    pickedDate!.month,
                    pickedDate!.day,
                    time.hour,
                    time.minute,
                  ),
                };
                Navigator.of(dialogContext).pop(date);
              },
              child: const Text('موافق'),
            ),
          ],
        ),
      );
    },
  );
}
