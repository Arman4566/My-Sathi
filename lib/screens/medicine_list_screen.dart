import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';
import '../models/medicine.dart';
import '../models/interaction_check.dart';
import '../services/database_service.dart';
import '../services/notification_service.dart';
import '../services/local_file_storage_service.dart';
import '../services/settings_service.dart';
import '../services/app_text.dart';
import '../services/ai_backend_service.dart';
import '../widgets/interaction_warning_dialog.dart';

const _weekdayLabels = {
  1: 'Mon',
  2: 'Tue',
  3: 'Wed',
  4: 'Thu',
  5: 'Fri',
  6: 'Sat',
  7: 'Sun',
};

class MedicineListScreen extends StatefulWidget {
  const MedicineListScreen({super.key});
  @override
  State<MedicineListScreen> createState() => _MedicineListScreenState();
}

class _MedicineListScreenState extends State<MedicineListScreen> {
  List<Medicine> _medicines = [];

  @override
  void initState() {
    super.initState();
    _load();
    // Cheap self-healing pass so a reminder for a medicine deleted
    // elsewhere (or in a previous session, before this reconciliation
    // existed) doesn't keep firing just because this screen wasn't
    // reopened since app startup — see NotificationService.init().
    NotificationService.instance.reconcileAllReminders();
  }

  Future<void> _load() async {
    final meds = await DatabaseService.instance.getActiveMedicines();
    setState(() => _medicines = meds);
  }

  Future<void> _stopMedicine(Medicine m) async {
    await NotificationService.instance.cancelMedicineReminders(m);
    await DatabaseService.instance.deactivateMedicine(m.id);
    _load();
  }

  Future<void> _deleteMedicine(Medicine m) async {
    final lang = context.read<SettingsService>().languageCode;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppText.t('delete_medicine_q', lang)),
        content: Text(
            AppText.t('delete_medicine_body', lang).replaceFirst('{name}', m.name)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(AppText.t('cancel', lang))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(AppText.t('delete', lang),
                style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await NotificationService.instance.cancelMedicineReminders(m);
    await DatabaseService.instance.deleteMedicine(m.id);
    _load();
  }

  /// Runs the "AI Safety & Interaction Guard" check for [newMedicine]
  /// against the patient's current active medicines and shows the
  /// result as a dialog. Returns true if the caller should proceed with
  /// saving (either no warnings, or the user chose to continue anyway),
  /// false if they want to go back and review the medicine first.
  ///
  /// A failed check (AI overloaded/offline/etc.) never blocks saving —
  /// it's shown as a neutral "couldn't check" notice instead, matching
  /// how the rest of the app treats optional AI features as
  /// best-effort. See AiBackendService.checkInteractions.
  Future<bool> _runInteractionCheck(
    BuildContext dialogCtx, {
    required String lang,
    required Medicine newMedicine,
  }) async {
    InteractionCheckResult? result;
    var unavailable = false;
    try {
      result = await AiBackendService.instance.checkInteractions(
        newMedicines: [
          {'name': newMedicine.name, 'dosage': newMedicine.dosage}
        ],
        currentMedicines: _medicines
            .where((m) => m.id != newMedicine.id)
            .map((m) => {'name': m.name, 'dosage': m.dosage})
            .toList(),
      );
    } catch (_) {
      unavailable = true;
    }

    if (!dialogCtx.mounted) return true;
    return showInteractionWarningDialog(
      dialogCtx,
      lang: lang,
      result: result,
      unavailable: unavailable,
    );
  }

  /// Shared dialog for adding a new medicine and editing an existing one.
  Future<void> _showMedicineDialog({Medicine? existing}) async {
    final lang = context.read<SettingsService>().languageCode;
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final dosageCtrl = TextEditingController(text: existing?.dosage ?? '');
    final instructionsCtrl =
        TextEditingController(text: existing?.instructions ?? '');
    final List<TimeOfDay> times = existing != null
        ? existing.times.map((t) {
            final parts = t.split(':');
            return TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1]));
          }).toList()
        : [];
    MedicineFrequency frequency = existing?.frequency ?? MedicineFrequency.daily;
    final Set<int> customDays = {...(existing?.customDays ?? [])};
    DateTime? endDate = existing?.endDate;
    String? photoPath = existing?.photoPath;
    // Generated up front (not at save time) so the photo, if one is
    // picked, can be persisted under this medicine's own id right away.
    final medicineId = existing?.id ?? const Uuid().v4();

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setStateDialog) => AlertDialog(
          title: Text(existing == null
              ? AppText.t('add_medicine', lang)
              : AppText.t('edit_medicine', lang)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Stack(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: photoPath != null && File(photoPath!).existsSync()
                            ? Image.file(File(photoPath!),
                                width: 90, height: 90, fit: BoxFit.cover)
                            : Container(
                                width: 90,
                                height: 90,
                                color: Theme.of(ctx).colorScheme.primaryContainer,
                                child: Icon(Icons.medication,
                                    color: Theme.of(ctx).colorScheme.primary, size: 36),
                              ),
                      ),
                      Positioned(
                        bottom: 0,
                        right: 0,
                        child: InkWell(
                          onTap: () async {
                            final picked = await ImagePicker().pickImage(
                                source: ImageSource.camera, imageQuality: 85);
                            if (picked != null) {
                              // Persist immediately out of the OS temp
                              // location — see local_file_storage_service.dart.
                              final ext = picked.path.contains('.')
                                  ? picked.path.split('.').last
                                  : 'jpg';
                              final persistentPath = await LocalFileStorageService.instance
                                  .savePickedFile(File(picked.path),
                                      subfolder: 'medicines', filename: '$medicineId.$ext');
                              setStateDialog(() => photoPath = persistentPath);
                            }
                          },
                          borderRadius: BorderRadius.circular(16),
                          child: Container(
                            padding: const EdgeInsets.all(6),
                            decoration: const BoxDecoration(
                              color: Color(0xFF5B7CFA),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.camera_alt,
                                color: Colors.white, size: 16),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: nameCtrl,
                  decoration: InputDecoration(labelText: AppText.t('medicine_name', lang)),
                ),
                TextField(
                  controller: dosageCtrl,
                  decoration:
                      InputDecoration(labelText: AppText.t('dosage_hint', lang)),
                ),
                TextField(
                  controller: instructionsCtrl,
                  decoration: InputDecoration(
                      labelText: AppText.t('instructions_hint', lang)),
                ),
                const SizedBox(height: 14),
                Text(AppText.t('reminder_times', lang), style: Theme.of(ctx).textTheme.labelLarge),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final t in times)
                      Chip(
                        label: Text(t.format(ctx)),
                        onDeleted: () => setStateDialog(() => times.remove(t)),
                      ),
                    ActionChip(
                      avatar: const Icon(Icons.add, size: 18),
                      label: Text(AppText.t('add_time', lang)),
                      onPressed: () async {
                        final picked = await showTimePicker(
                            context: ctx, initialTime: TimeOfDay.now());
                        if (picked != null) {
                          setStateDialog(() => times.add(picked));
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(AppText.t('frequency', lang), style: Theme.of(ctx).textTheme.labelLarge),
                RadioGroup<MedicineFrequency>(
                  groupValue: frequency,
                  onChanged: (v) => setStateDialog(() => frequency = v!),
                  child: Column(
                    children: [
                      RadioListTile<MedicineFrequency>(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(AppText.t('every_day', lang)),
                        value: MedicineFrequency.daily,
                      ),
                      RadioListTile<MedicineFrequency>(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(AppText.t('custom_days', lang)),
                        value: MedicineFrequency.custom,
                      ),
                    ],
                  ),
                ),
                if (frequency == MedicineFrequency.custom)
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final day in _weekdayLabels.keys)
                        FilterChip(
                          label: Text(_weekdayLabels[day]!),
                          selected: customDays.contains(day),
                          onSelected: (sel) => setStateDialog(() {
                            if (sel) {
                              customDays.add(day);
                            } else {
                              customDays.remove(day);
                            }
                          }),
                        ),
                    ],
                  ),
                const SizedBox(height: 14),
                Text(AppText.t('stop_after_optional', lang),
                    style: Theme.of(ctx).textTheme.labelLarge),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Flexible(
                    child: TextButton.icon(
                      icon: const Icon(Icons.event),
                      label: Text(endDate == null
                          ? AppText.t('no_end_date', lang)
                          : '${endDate!.day}/${endDate!.month}/${endDate!.year}'),
                      onPressed: () async {
                        final picked = await showDatePicker(
                          context: ctx,
                          initialDate: DateTime.now().add(const Duration(days: 7)),
                          firstDate: DateTime.now(),
                          lastDate: DateTime.now().add(const Duration(days: 3650)),
                        );
                        if (picked != null) setStateDialog(() => endDate = picked);
                      },
                    ),
                    ),
                    if (endDate != null)
                      IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () => setStateDialog(() => endDate = null),
                      ),
                  ],
                ),
                Text(
                  AppText.t('end_date_note', lang),
                  style: TextStyle(color: Theme.of(ctx).hintColor, fontSize: 12),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(AppText.t('cancel', lang))),
            ElevatedButton(
              onPressed: () async {
                if (nameCtrl.text.trim().isEmpty || times.isEmpty) return;
                if (frequency == MedicineFrequency.custom && customDays.isEmpty) {
                  return;
                }

                final medicine = Medicine(
                  id: medicineId,
                  name: nameCtrl.text.trim(),
                  dosage: dosageCtrl.text.trim(),
                  instructions: instructionsCtrl.text.trim(),
                  times: times
                      .map((t) =>
                          '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}')
                      .toList(),
                  startDate: existing?.startDate ?? DateTime.now(),
                  endDate: endDate,
                  frequency: frequency,
                  customDays: customDays.toList()..sort(),
                  photoPath: photoPath,
                );

                // AI Safety & Interaction Guard — only for genuinely new
                // medicines. Editing an existing one doesn't introduce a
                // new drug into the mix, so re-checking it against
                // itself would just be noise (and an extra AI call) on
                // every routine edit like changing a reminder time.
                if (existing == null) {
                  final proceed = await _runInteractionCheck(
                    ctx,
                    lang: lang,
                    newMedicine: medicine,
                  );
                  if (!proceed) return;
                }

                // Save the medicine itself FIRST and unconditionally. Reminder
                // scheduling is handled separately below so that a permission
                // problem or other notification error can never block saving
                // your data or leave the dialog stuck open with no feedback.
                try {
                  if (existing != null) {
                    await DatabaseService.instance.updateMedicine(medicine);
                  } else {
                    await DatabaseService.instance.insertMedicine(medicine);
                  }
                } catch (e) {
                  if (ctx.mounted) {
                    ScaffoldMessenger.of(ctx).showSnackBar(
                        SnackBar(content: Text(AppText.t('could_not_save', lang).replaceFirst('{error}', '$e'))));
                  }
                  return; // don't close the dialog if the save itself failed
                }

                if (ctx.mounted) Navigator.pop(ctx);
                _load();

                // Reminder scheduling happens after the dialog closes, so a
                // failure here (e.g. exact-alarm permission not granted)
                // only shows a warning — it never prevents the medicine
                // itself from being saved.
                try {
                  if (existing != null) {
                    await NotificationService.instance
                        .cancelMedicineReminders(existing);
                  }
                  await NotificationService.instance
                      .scheduleMedicineReminders(medicine);
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                      content: Text(AppText.t('saved_reminders_failed', lang)),
                      duration: const Duration(seconds: 5),
                    ));
                  }
                }
              },
              child: Text(AppText.t('save', lang)),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lang = context.watch<SettingsService>().languageCode;
    return Scaffold(
      appBar: AppBar(title: Text(AppText.t('my_medicines', lang))),
      body: _medicines.isEmpty
          ? Center(child: Text(AppText.t('no_active_medicines', lang)))
          : ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: _medicines.length,
              itemBuilder: (context, i) {
                final m = _medicines[i];
                final freqLabel = m.frequency == MedicineFrequency.daily
                    ? AppText.t('every_day', lang)
                    : AppText.t('on_days', lang).replaceFirst('{days}',
                        m.customDays.map((d) => _weekdayLabels[d]).join(", "));
                final endLabel = m.endDate != null
                    ? AppText.t('until_date', lang).replaceFirst('{date}',
                        '${m.endDate!.day}/${m.endDate!.month}/${m.endDate!.year}')
                    : '';

                return Card(
                  child: ListTile(
                    leading: (m.photoPath != null && File(m.photoPath!).existsSync())
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.file(File(m.photoPath!),
                                width: 44, height: 44, fit: BoxFit.cover),
                          )
                        : const Icon(Icons.medication, color: Color(0xFF5B7CFA)),
                    title: Text(m.name),
                    subtitle: Text(
                        '${m.dosage} • ${m.instructions}\n$freqLabel at ${m.times.join(", ")}$endLabel'),
                    isThreeLine: true,
                    onTap: () => _showMedicineDialog(existing: m),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.edit, size: 20),
                          tooltip: AppText.t('edit', lang),
                          onPressed: () => _showMedicineDialog(existing: m),
                        ),
                        IconButton(
                          icon: const Icon(Icons.stop_circle_outlined, size: 20),
                          tooltip: AppText.t('stop_keep_history', lang),
                          onPressed: () => _stopMedicine(m),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline,
                              size: 20, color: Colors.redAccent),
                          tooltip: AppText.t('delete_permanently', lang),
                          onPressed: () => _deleteMedicine(m),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showMedicineDialog(),
        icon: const Icon(Icons.add),
        label: Text(AppText.t('add_medicine', lang)),
      ),
    );
  }
}
