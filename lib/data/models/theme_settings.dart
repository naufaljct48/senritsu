import 'package:material_ui/material_ui.dart';

enum AppPalette {
  warmAmber,
  matchaPastel,
}

extension AppPaletteMeta on AppPalette {
  String get label => switch (this) {
        AppPalette.warmAmber => 'Yoru / Komorebi',
        AppPalette.matchaPastel => 'Matcha Pastel',
      };

  String get japaneseTag => switch (this) {
        AppPalette.warmAmber => '琥珀',
        AppPalette.matchaPastel => '抹茶',
      };
}

enum BackgroundStyle {
  albumFluid,
  matchaRain,
  sunsetTram,
  midnightStudy,
  customPhoto,
}

extension BackgroundStyleMeta on BackgroundStyle {
  String get label => switch (this) {
        BackgroundStyle.albumFluid => 'Album Fluid',
        BackgroundStyle.matchaRain => 'Matcha Rain',
        BackgroundStyle.sunsetTram => 'Sunset Tram',
        BackgroundStyle.midnightStudy => 'Midnight Study',
        BackgroundStyle.customPhoto => 'Custom Photo',
      };

  String get japaneseTag => switch (this) {
        BackgroundStyle.albumFluid => '流動',
        BackgroundStyle.matchaRain => '抹茶雨',
        BackgroundStyle.sunsetTram => '夕暮れ',
        BackgroundStyle.midnightStudy => '夜更け',
        BackgroundStyle.customPhoto => '写真',
      };

  List<Color> presetColors(bool isDark) {
    return switch (this) {
      BackgroundStyle.matchaRain => isDark
          ? const [
              Color(0xFF1A2924),
              Color(0xFF283E35),
              Color(0xFF19242C),
              Color(0xFF131D1A),
            ]
          : const [
              Color(0xFFE7EFE4),
              Color(0xFFD5E3D4),
              Color(0xFFE9F0EC),
              Color(0xFFF4F1E8),
            ],
      BackgroundStyle.sunsetTram => isDark
          ? const [
              Color(0xFF2E1E24),
              Color(0xFF3E2925),
              Color(0xFF222238),
              Color(0xFF1A1622),
            ]
          : const [
              Color(0xFFF6E6DA),
              Color(0xFFEFD2C2),
              Color(0xFFE5DFEC),
              Color(0xFFF9F2E7),
            ],
      BackgroundStyle.midnightStudy => isDark
          ? const [
              Color(0xFF151929),
              Color(0xFF21263D),
              Color(0xFF2B2335),
              Color(0xFF12141E),
            ]
          : const [
              Color(0xFFE4E9F2),
              Color(0xFFDCE3EE),
              Color(0xFFEAE5F0),
              Color(0xFFF4F1EA),
            ],
      BackgroundStyle.albumFluid || BackgroundStyle.customPhoto => isDark
          ? const [
              Color(0xFF181C2A),
              Color(0xFF24293C),
              Color(0xFF282032),
              Color(0xFF141620),
            ]
          : const [
              Color(0xFFF5EFE3),
              Color(0xFFE8E2D5),
              Color(0xFFE2ECE6),
              Color(0xFFF7F2E8),
            ],
    };
  }
}

enum DataSaverMode { off, cellularOnly, always }

class ThemeSettings {
  final ThemeMode themeMode;
  final AppPalette palette;
  final BackgroundStyle backgroundStyle;
  final String? customPhotoPath;
  final double backgroundBlur;
  final double backgroundDim;
  final bool autoQueueEnabled;
  final DataSaverMode dataSaverMode;
  final bool allowVideoFallback;
  final int maxStreamCacheMb;
  final bool showRomanized;

  const ThemeSettings({
    this.themeMode = ThemeMode.dark,
    this.palette = AppPalette.warmAmber,
    this.backgroundStyle = BackgroundStyle.albumFluid,
    this.customPhotoPath,
    this.backgroundBlur = 18.0,
    this.backgroundDim = 0.35,
    this.autoQueueEnabled = true,
    this.dataSaverMode = DataSaverMode.cellularOnly,
    this.allowVideoFallback = false,
    this.maxStreamCacheMb = 500,
    this.showRomanized = true,
  });

  ThemeSettings copyWith({
    ThemeMode? themeMode,
    AppPalette? palette,
    BackgroundStyle? backgroundStyle,
    String? customPhotoPath,
    bool clearCustomPhoto = false,
    double? backgroundBlur,
    double? backgroundDim,
    bool? autoQueueEnabled,
    DataSaverMode? dataSaverMode,
    bool? allowVideoFallback,
    int? maxStreamCacheMb,
    bool? showRomanized,
  }) {
    return ThemeSettings(
      themeMode: themeMode ?? this.themeMode,
      palette: palette ?? this.palette,
      backgroundStyle: backgroundStyle ?? this.backgroundStyle,
      customPhotoPath:
          clearCustomPhoto ? null : (customPhotoPath ?? this.customPhotoPath),
      backgroundBlur: backgroundBlur ?? this.backgroundBlur,
      backgroundDim: backgroundDim ?? this.backgroundDim,
      autoQueueEnabled: autoQueueEnabled ?? this.autoQueueEnabled,
      dataSaverMode: dataSaverMode ?? this.dataSaverMode,
      allowVideoFallback: allowVideoFallback ?? this.allowVideoFallback,
      maxStreamCacheMb: maxStreamCacheMb ?? this.maxStreamCacheMb,
      showRomanized: showRomanized ?? this.showRomanized,
    );
  }

  Map<String, dynamic> toJson() => {
        'themeMode': themeMode.name,
        'palette': palette.name,
        'backgroundStyle': backgroundStyle.name,
        'customPhotoPath': customPhotoPath,
        'backgroundBlur': backgroundBlur,
        'backgroundDim': backgroundDim,
        'autoQueueEnabled': autoQueueEnabled,
        'dataSaverMode': dataSaverMode.name,
        'allowVideoFallback': allowVideoFallback,
        'maxStreamCacheMb': maxStreamCacheMb,
        'showRomanized': showRomanized,
      };

  factory ThemeSettings.fromJson(Map<String, dynamic> json) => ThemeSettings(
        themeMode: ThemeMode.values.firstWhere(
          (m) => m.name == json['themeMode'],
          orElse: () => ThemeMode.dark,
        ),
        palette: AppPalette.values.firstWhere(
          (p) => p.name == json['palette'],
          orElse: () => AppPalette.warmAmber,
        ),
        backgroundStyle: BackgroundStyle.values.firstWhere(
          (b) => b.name == json['backgroundStyle'],
          orElse: () => BackgroundStyle.albumFluid,
        ),
        customPhotoPath: json['customPhotoPath'] as String?,
        backgroundBlur: ((json['backgroundBlur'] as num?) ?? 18.0).toDouble(),
        backgroundDim: ((json['backgroundDim'] as num?) ?? 0.35).toDouble(),
        autoQueueEnabled: (json['autoQueueEnabled'] as bool?) ?? true,
        dataSaverMode: DataSaverMode.values.firstWhere(
          (m) => m.name == json['dataSaverMode'],
          orElse: () => DataSaverMode.cellularOnly,
        ),
        allowVideoFallback: (json['allowVideoFallback'] as bool?) ?? false,
        maxStreamCacheMb: (json['maxStreamCacheMb'] as int?) ?? 500,
        showRomanized: (json['showRomanized'] as bool?) ?? true,
      );
}
