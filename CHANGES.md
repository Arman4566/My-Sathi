# Responsiveness and error-handling pass

Static review only: no Flutter/Dart SDK was available, so the app was NOT compiled or run.
Run `flutter pub get && flutter analyze && flutter run` before relying on it.

## Responsive
- **Alarm screen**: layout now scrolls instead of overflowing on short screens, landscape, split-screen and large fonts.
- **Global text scaling** capped at 0.85x-1.3x (main.dart) so large system fonts cannot break fixed-size cards.
- **Rows that could overflow** (long Hindi/English text) now use Flexible/Expanded/Wrap: chatbot confirm buttons,
  doctor reviews line, lab-range label, X-ray report header, "Simulated call" notice, end-date pickers.
- **Home quick-action cards** are now equal height when labels wrap onto two lines.

## Error handling
- **Network timeouts** added to all 21 HTTP calls that had none (45s; 60s for AI/PDF). Previously a weak connection could spin forever.
- **friendlyError()** (services/error_text.dart): offline/timeout/bad-response now show a readable message instead of
  "ClientException with SocketException..." on 9 screens. The chatbot keeps its "contact your doctor if urgent" fallback.
- **setState after dispose**: login, signup, forgot-password and chatbot called setState after navigating away. Now guarded with `mounted`.
- **Alarm reliability**: one failed metadata read no longer kills the alarm listener; a fallback alarm screen is shown instead.
  A failed DB write no longer blocks dismissing the alarm.
- **Backend**: JSON 404, global error handler (invalid JSON -> 400, oversized upload -> 413, others -> 500),
  `/health` route, and process-level guards so a stray rejected promise cannot crash the server.

## Housekeeping
- pubspec SDK constraint raised to `>=3.6.0` (the code already used `Color.withValues`, which needs Flutter 3.27+).
- Replaced deprecated `withOpacity` / `surfaceVariant` with `withValues` / `surfaceContainerHighest`.

## Not changed / known
- Reminders only ring as a full-screen alarm if "Reminder alarm sound" is ON in Settings (it was OFF in your screenshot).
- Hardcoded English strings remain in a few places (e.g. "Simulated - no real call was placed", the X-ray header).
