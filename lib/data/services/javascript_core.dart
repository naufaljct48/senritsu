import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _Ptr = Pointer<Void>;

class JavaScriptCoreException implements Exception {
  JavaScriptCoreException(this.message);

  final String message;

  @override
  String toString() => 'JavaScriptCoreException: $message';
}

/// Thin `dart:ffi` wrapper around Apple's JavaScriptCore C API.
///
/// JavaScriptCore finds live JS values by scanning C thread stacks, not the
/// Dart heap, so any `JSValueRef` held only by Dart could be collected mid-call.
/// Values therefore stay rooted in JS globals (`setString` assigns via source
/// because `JSStringRef` is reference-counted; `readString` reads a global),
/// and exception values are passed to `JSValueProtect` as the very next call.
class JavaScriptCore {
  JavaScriptCore._(this._lib, Duration executionTimeLimit)
      : _createContext = _lib.lookupFunction<_Ptr Function(_Ptr),
            _Ptr Function(_Ptr)>('JSGlobalContextCreate'),
        _releaseContext = _lib.lookupFunction<Void Function(_Ptr),
            void Function(_Ptr)>('JSGlobalContextRelease'),
        _getGroup = _lib.lookupFunction<_Ptr Function(_Ptr),
            _Ptr Function(_Ptr)>('JSContextGetGroup'),
        _createString = _lib.lookupFunction<
            _Ptr Function(Pointer<Uint16>, Size),
            _Ptr Function(Pointer<Uint16>, int)>('JSStringCreateWithCharacters'),
        _releaseString = _lib.lookupFunction<Void Function(_Ptr),
            void Function(_Ptr)>('JSStringRelease'),
        _stringLength = _lib.lookupFunction<Size Function(_Ptr),
            int Function(_Ptr)>('JSStringGetLength'),
        _stringChars = _lib.lookupFunction<Pointer<Uint16> Function(_Ptr),
            Pointer<Uint16> Function(_Ptr)>('JSStringGetCharactersPtr'),
        _evaluateScript = _lib.lookupFunction<
            _Ptr Function(_Ptr, _Ptr, _Ptr, _Ptr, Int32, Pointer<_Ptr>),
            _Ptr Function(
              _Ptr,
              _Ptr,
              _Ptr,
              _Ptr,
              int,
              Pointer<_Ptr>,
            )>('JSEvaluateScript'),
        _valueToStringCopy = _lib.lookupFunction<
            _Ptr Function(_Ptr, _Ptr, Pointer<_Ptr>),
            _Ptr Function(_Ptr, _Ptr, Pointer<_Ptr>)>('JSValueToStringCopy'),
        _valueProtect = _lib.lookupFunction<Void Function(_Ptr, _Ptr),
            void Function(_Ptr, _Ptr)>('JSValueProtect'),
        _valueUnprotect = _lib.lookupFunction<Void Function(_Ptr, _Ptr),
            void Function(_Ptr, _Ptr)>('JSValueUnprotect') {
    _ctx = _createContext(nullptr);
    if (_ctx == nullptr) {
      throw JavaScriptCoreException('JSGlobalContextCreate returned null');
    }
    try {
      final setLimit = _lookupExecutionTimeLimit(_lib);
      if (setLimit != null && executionTimeLimit > Duration.zero) {
        final group = _getGroup(_ctx);
        if (group != nullptr) {
          setLimit(
            group,
            executionTimeLimit.inMicroseconds / 1000000.0,
            nullptr,
            nullptr,
          );
        }
      }
    } catch (e) {
      _releaseContext(_ctx);
      _closed = true;
      rethrow;
    }
  }

  static bool get isAvailable => Platform.isIOS || Platform.isMacOS;

  factory JavaScriptCore.open({
    String? libraryPath,
    Duration executionTimeLimit = const Duration(seconds: 12),
  }) {
    final DynamicLibrary lib;
    try {
      lib = libraryPath != null
          ? DynamicLibrary.open(libraryPath)
          : _openDefaultLibrary();
    } catch (e) {
      throw JavaScriptCoreException('Could not load JavaScriptCore: $e');
    }
    try {
      return JavaScriptCore._(lib, executionTimeLimit);
    } catch (e) {
      if (e is JavaScriptCoreException) rethrow;
      throw JavaScriptCoreException('Could not initialize JavaScriptCore: $e');
    }
  }

  static DynamicLibrary _openDefaultLibrary() {
    try {
      return DynamicLibrary.open('JavaScriptCore.framework/JavaScriptCore');
    } catch (_) {
      return DynamicLibrary.open(
        '/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore',
      );
    }
  }

  static void Function(_Ptr, double, _Ptr, _Ptr)? _lookupExecutionTimeLimit(
    DynamicLibrary lib,
  ) {
    try {
      return lib.lookupFunction<
          Void Function(_Ptr, Double, _Ptr, _Ptr),
          void Function(
            _Ptr,
            double,
            _Ptr,
            _Ptr,
          )>('JSContextGroupSetExecutionTimeLimit');
    } catch (_) {
      return null;
    }
  }

  final DynamicLibrary _lib;
  final _Ptr Function(_Ptr) _createContext;
  final void Function(_Ptr) _releaseContext;
  final _Ptr Function(_Ptr) _getGroup;
  final _Ptr Function(Pointer<Uint16>, int) _createString;
  final void Function(_Ptr) _releaseString;
  final int Function(_Ptr) _stringLength;
  final Pointer<Uint16> Function(_Ptr) _stringChars;
  final _Ptr Function(_Ptr, _Ptr, _Ptr, _Ptr, int, Pointer<_Ptr>)
      _evaluateScript;
  final _Ptr Function(_Ptr, _Ptr, Pointer<_Ptr>) _valueToStringCopy;
  final void Function(_Ptr, _Ptr) _valueProtect;
  final void Function(_Ptr, _Ptr) _valueUnprotect;

  late final _Ptr _ctx;
  bool _closed = false;

  void _ensureOpen() {
    if (_closed) {
      throw JavaScriptCoreException('JavaScriptCore context is closed');
    }
  }

  _Ptr _toJsString(String value) {
    if (value.isEmpty) {
      return _createString(nullptr, 0);
    }
    final units = value.codeUnits;
    final buf = malloc<Uint16>(units.length);
    try {
      buf.asTypedList(units.length).setAll(0, units);
      return _createString(buf, units.length);
    } finally {
      malloc.free(buf);
    }
  }

  String _readJsString(_Ptr jsString) {
    if (jsString == nullptr) return '';
    final length = _stringLength(jsString);
    if (length <= 0) return '';
    final ptr = _stringChars(jsString);
    if (ptr == nullptr) return '';
    return String.fromCharCodes(ptr.asTypedList(length));
  }

  String _valueToDartString(_Ptr value) {
    if (value == nullptr) return '';
    final jsStr = _valueToStringCopy(_ctx, value, nullptr);
    if (jsStr == nullptr) return '';
    try {
      return _readJsString(jsStr);
    } finally {
      _releaseString(jsStr);
    }
  }

  String _readProtectedException(_Ptr excValue) {
    _valueProtect(_ctx, excValue);
    try {
      final text = _valueToDartString(excValue).trim();
      if (text.isEmpty) return 'JavaScript exception';
      return text.length <= 500 ? text : text.substring(0, 500);
    } finally {
      _valueUnprotect(_ctx, excValue);
    }
  }

  static String _jsStringLiteral(String value) => jsonEncode(value)
      .replaceAll('\u2028', r'\u2028')
      .replaceAll('\u2029', r'\u2029');

  /// Runs [source] and ignores its return value; throws [JavaScriptCoreException].
  void run(String source) {
    _ensureOpen();
    final jsSource = _toJsString(source);
    final exc = calloc<_Ptr>();
    try {
      exc.value = nullptr;
      _evaluateScript(_ctx, jsSource, nullptr, nullptr, 1, exc);
      if (exc.value != nullptr) {
        throw JavaScriptCoreException(_readProtectedException(exc.value));
      }
    } finally {
      calloc.free(exc);
      _releaseString(jsSource);
    }
  }

  /// Sets global variable [name] to [value] via a string literal in source.
  void setString(String name, String value) {
    run('globalThis[${_jsStringLiteral(name)}] = ${_jsStringLiteral(value)};');
  }

  /// Returns the string text of global variable [name]; throws if it does not exist.
  String readString(String name) {
    _ensureOpen();
    final key = _jsStringLiteral(name);
    final source = '(function(){'
        'if(!Object.prototype.hasOwnProperty.call(globalThis,$key))'
        'throw new ReferenceError("Missing global: "+$key);'
        'var v=globalThis[$key];'
        'globalThis.__senritsuRead=typeof v==="string"?v:String(v);'
        'return globalThis.__senritsuRead;'
        '})()';
    final jsSource = _toJsString(source);
    final exc = calloc<_Ptr>();
    try {
      exc.value = nullptr;
      final value = _evaluateScript(_ctx, jsSource, nullptr, nullptr, 1, exc);
      if (exc.value != nullptr) {
        throw JavaScriptCoreException(_readProtectedException(exc.value));
      }
      if (value == nullptr) return '';
      _valueProtect(_ctx, value);
      try {
        return _valueToDartString(value);
      } finally {
        _valueUnprotect(_ctx, value);
      }
    } finally {
      calloc.free(exc);
      _releaseString(jsSource);
    }
  }

  /// Releases the underlying JavaScriptCore context.
  void close() {
    if (_closed) return;
    _closed = true;
    _releaseContext(_ctx);
  }
}
