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

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await appLog.init();
  appLog.attachLifecycleListener();
  logEvent(
    'app',
    'start version=${AppConstants.appVersion} '
        'os=${Platform.operatingSystem} '
        'osVersion=${Platform.operatingSystemVersion}',
  );
  MediaKit.ensureInitialized();

  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarContrastEnforced: false,
    ),
  );

  final audioHandler = await AudioService.init(
    builder: () => SenritsuAudioHandler(),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'dev.senritsu.audio',
      androidNotificationChannelName: 'Senritsu Playback',
      androidNotificationOngoing: true,
    ),
  );

  runApp(
    ProviderScope(
      overrides: [
        audioHandlerProvider.overrideWithValue(audioHandler),
      ],
      child: const SenritsuApp(),
    ),
  );
}
