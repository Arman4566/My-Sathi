# Android review: what changed and what to know

Not built here (no Flutter/Android SDK in my sandbox). Copy the 3 files into your project's
`android/` folder, then run `flutter clean && flutter run`.

## Changed
1. app/src/main/AndroidManifest.xml
   - Added FOREGROUND_SERVICE + FOREGROUND_SERVICE_MEDIA_PLAYBACK (alarm package, Android 14+).
   - Added <queries> for speech recognition (chatbot mic) and https / tel / geo links.
   - Removed the duplicated WRITE_EXTERNAL_STORAGE line.
   - android:allowBackup="false" so health data in SQLite isn't auto-backed-up to Google Drive.
2. gradle.properties - lower memory use (Kotlin daemon 1 GB, 2 workers, metaspace 512m).
   Your old hs_err log was an out-of-memory crash on a ~6 GB machine.
3. .gitignore - ignore hs_err_pid*.log, .kotlin/, *.iml.

## Delete (leftovers, safe to remove)
- android/hs_err_pid20880.log
- android/.kotlin/errors/*.log
- android/my_sathi_android.iml (IDE file)

## Not changed - your decision
- applicationId "com.example.my_sathi": Google Play rejects "com.example". Rename before publishing.
- Release builds are signed with the DEBUG key. Create a real keystore before publishing.
- MainActivity has showWhenLocked + turnScreenOn. Good for the alarm screen, but any launch while the
  phone is locked can show the app over the lock screen. Consider a separate activity for alarms later.
- USE_EXACT_ALARM / USE_FULL_SCREEN_INTENT are restricted by Google Play policy (alarm/calendar apps only).
  A medicine-reminder app can qualify, but you may be asked to justify it in Play Console.
- lib/services/ai_backend_service.dart still has baseUrl = 'https://YOUR-BACKEND-URL.example.com'.
  Make sure your real backend URL is set in the build you actually run.
