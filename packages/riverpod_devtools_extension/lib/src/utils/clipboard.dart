import 'package:flutter/services.dart';

/// Copies [text] for the copy buttons; completes when the copy was handed
/// off, and throws if it failed.
///
/// Inside DevTools the extension runs in an iframe that may not write to the
/// clipboard, so `main.dart` replaces this with DevTools' own copy
/// (`extensionManager.copyToClipboard`), which copies from the DevTools page
/// (and from an IDE's web view) and shows a notification. Tests and the mock
/// app keep the platform clipboard.
Future<void> Function(String text) copyText = copyWithPlatformClipboard;

/// The platform clipboard: what [copyText] does outside DevTools.
Future<void> copyWithPlatformClipboard(String text) =>
    Clipboard.setData(ClipboardData(text: text));
