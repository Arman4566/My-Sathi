import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Turns any thrown object into a short message that is safe to show a
/// patient. Without this, a dropped connection or a slow server shows up
/// on screen as raw text like "ClientException with SocketException:
/// Failed host lookup" or "TimeoutException after 0:00:45.000000".
String friendlyError(Object error) {
  if (error is TimeoutException) {
    return 'The server is taking too long to respond. '
        'Please check your connection and try again.';
  }
  if (error is SocketException ||
      error is http.ClientException ||
      error is HandshakeException) {
    return "Can't reach the server. "
        'Check your internet connection and try again.';
  }
  if (error is FormatException) {
    return 'Something went wrong reading the server response. '
        'Please try again.';
  }
  final message = error.toString().replaceFirst('Exception: ', '').trim();
  return message.isEmpty ? 'Something went wrong. Please try again.' : message;
}

/// True for failures caused by the connection itself (offline, DNS, slow
/// server) rather than a message the server deliberately sent back.
bool isNetworkError(Object error) =>
    error is TimeoutException ||
    error is SocketException ||
    error is http.ClientException ||
    error is HandshakeException;
