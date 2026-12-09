import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/models/theme_settings.dart';
import '../data/services/innertube_service.dart';
import '../data/services/network_type.dart';
import '../data/storage/local_storage.dart';
import 'providers.dart';

class ThemeController extends StateNotifier<ThemeSettings> {
  final LocalStorage _storage;
  final DataSaverPolicy _dataSaver;
  final InnerTubeService _innerTube;

  ThemeController(this._storage, this._dataSaver, this._innerTube)
      : super(const ThemeSettings()) {
    _load();
  }

  Future<void> _load() async {
    state = await _storage.getThemeSettings();
    _dataSaver.mode = state.dataSaverMode;
    _innerTube.allowVideoFallback = state.allowVideoFallback;
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    state = state.copyWith(themeMode: mode);
    await _storage.saveThemeSettings(state);
  }

  Future<void> setPalette(AppPalette palette) async {
    state = state.copyWith(palette: palette);
    await _storage.saveThemeSettings(state);
  }

  Future<void> setBackgroundStyle(BackgroundStyle style) async {
    state = state.copyWith(backgroundStyle: style);
    await _storage.saveThemeSettings(state);
  }

  Future<void> setCustomPhoto(String path) async {
    state = state.copyWith(
      backgroundStyle: BackgroundStyle.customPhoto,
      customPhotoPath: path,
    );
    await _storage.saveThemeSettings(state);
  }

  Future<void> clearCustomPhoto() async {
    state = state.copyWith(
      backgroundStyle: BackgroundStyle.albumFluid,
      clearCustomPhoto: true,
    );
    await _storage.saveThemeSettings(state);
  }

  Future<void> setBlur(double value) async {
    state = state.copyWith(backgroundBlur: value);
    await _storage.saveThemeSettings(state);
  }

  Future<void> setDim(double value) async {
    state = state.copyWith(backgroundDim: value);
    await _storage.saveThemeSettings(state);
  }

  Future<void> setAutoQueue(bool enabled) async {
    state = state.copyWith(autoQueueEnabled: enabled);
    await _storage.saveThemeSettings(state);
  }

  Future<void> setDataSaverMode(DataSaverMode mode) async {
    state = state.copyWith(dataSaverMode: mode);
    _dataSaver.mode = mode;
    await _storage.saveThemeSettings(state);
  }

  Future<void> setAllowVideoFallback(bool enabled) async {
    state = state.copyWith(allowVideoFallback: enabled);
    _innerTube.allowVideoFallback = enabled;
    await _storage.saveThemeSettings(state);
  }

  Future<void> setMaxStreamCacheMb(int mb) async {
    state = state.copyWith(maxStreamCacheMb: mb);
    await _storage.saveThemeSettings(state);
  }

  Future<void> setShowRomanized(bool enabled) async {
    state = state.copyWith(showRomanized: enabled);
    await _storage.saveThemeSettings(state);
  }
}

final themeControllerProvider =
    StateNotifierProvider<ThemeController, ThemeSettings>((ref) {
  return ThemeController(
    ref.read(localStorageProvider),
    ref.read(dataSaverPolicyProvider),
    ref.read(innerTubeServiceProvider),
  );
});
