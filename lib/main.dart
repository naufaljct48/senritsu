import 'dart:async';
import 'dart:io';
import 'package:audio_service/audio_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'app.dart';
import 'core/app_log.dart';
import 'core/constants/app_constants.dart';
import 'data/services/audio_handler.dart';
import 'state/providers.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  unawaited(appLog.init());
  appLog.attachLifecycleListener();
  logEvent(
    'app',
    'start version=${AppConstants.appVersion} '
        'os=${Platform.operatingSystem} '
        'osVersion=${Platform.operatingSystemVersion}',
  );
  MediaKit.ensureInitialized();

  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)
      .catchError((Object e) {
    logEvent('app', 'edge-to-edge unavailable: ${e.runtimeType}');
  }));
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarContrastEnforced: false,
    ),
  );

  // The UI and platform controls share one player, even if the platform
  // takes a long time to register the background playback service.
  final audioHandler = SenritsuAudioHandler();
  unawaited(_registerAudioService(audioHandler));

  runApp(
    ProviderScope(
      overrides: [
        audioHandlerProvider.overrideWithValue(audioHandler),
      ],
      child: const SenritsuApp(),
    ),
  );
}

Future<void> _registerAudioService(SenritsuAudioHandler handler) async {
  try {
    await AudioService.init(
      builder: () => handler,
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'dev.senritsu.audio',
        androidNotificationChannelName: 'Senritsu Playback',
        androidNotificationOngoing: true,
      ),
    );
    logEvent('audio', 'background controls ready');
  } catch (e) {
    logEvent('audio', 'background controls unavailable: ${e.runtimeType}');
  }
}
