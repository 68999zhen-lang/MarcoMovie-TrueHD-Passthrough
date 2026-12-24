// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

/// Windows display refresh-rate matching (fork feature).
///
/// Switches the TV/monitor refresh rate to the closest integer multiple of
/// the video frame rate (23.976 fps -> the "23 Hz" mode, which Windows
/// actually drives at 23.976 Hz; 25 -> 25/50; 30 -> 30/60) and restores the
/// original mode afterwards. Uses ChangeDisplaySettingsExW without
/// CDS_UPDATEREGISTRY so the change is temporary for this session, and the
/// original DEVMODE is re-applied explicitly on [restore].
///
/// All failures are silent (logged only) so playback is never blocked.
class WindowsRefreshRateMatcher {
  WindowsRefreshRateMatcher._();
  static final WindowsRefreshRateMatcher instance =
      WindowsRefreshRateMatcher._();

  _Bindings? _bindings;
  String? _deviceName;
  Uint8List? _originalDevMode;
  int? _appliedFrequency;
  double? _appliedFps;

  bool get isApplied => _originalDevMode != null;
  int? get appliedFrequency => _appliedFrequency;

  /// Match the display refresh rate to [fps]. No-op when already matched
  /// for (nearly) the same fps, when not on Windows, or on any failure.
  void matchForFps(double fps) {
    if (!Platform.isWindows) return;
    if (fps < 15 || fps > 121) return;
    if (_appliedFps != null && (fps - _appliedFps!).abs() < 0.5) return;
    try {
      final b = _bindings ??= _Bindings.load();
      final display = _pickDisplay(b);
      if (display == null) {
        debugPrint('[refresh-rate] no attached display found');
        return;
      }
      final (deviceName, current) = display;
      final width = _u32(current, _offPelsWidth);
      final height = _u32(current, _offPelsHeight);
      final bits = _u32(current, _offBitsPerPel);
      final currentFreq = _u32(current, _offDisplayFrequency);

      // Enumerate modes at the current resolution / colour depth.
      final modes = <int, Uint8List>{};
      for (var i = 0; i < 512; i++) {
        final mode = b.enumSettings(deviceName, i);
        if (mode == null) break;
        if (_u32(mode, _offPelsWidth) != width ||
            _u32(mode, _offPelsHeight) != height ||
            _u32(mode, _offBitsPerPel) != bits) {
          continue;
        }
        final freq = _u32(mode, _offDisplayFrequency);
        if (freq > 0) modes[freq] = mode;
      }
      if (modes.isEmpty) {
        debugPrint('[refresh-rate] no modes at ${width}x$height');
        return;
      }

      final target = _bestFrequency(modes.keys, fps);
      if (target == null) return;
      if (target == currentFreq) {
        debugPrint(
          '[refresh-rate] already at ${currentFreq}Hz for ${fps}fps',
        );
        _appliedFps = fps;
        return;
      }

      final mode = Uint8List.fromList(modes[target]!);
      // Only the frequency field is meaningful for the switch; keep the
      // rest of the enumerated mode intact.
      _setU32(
        mode,
        _offFields,
        _u32(mode, _offFields) | _dmDisplayFrequency,
      );
      final test = b.changeSettings(deviceName, mode, _cdsTest);
      if (test != _dispChangeSuccessful) {
        debugPrint('[refresh-rate] CDS_TEST failed rc=$test for ${target}Hz');
        return;
      }
      // Remember the pre-match mode once, so restore() returns to the
      // user's original refresh rate even across episode/fps changes.
      _originalDevMode ??= current;
      _deviceName = deviceName;
      final rc = b.changeSettings(deviceName, mode, 0);
      if (rc != _dispChangeSuccessful) {
        debugPrint('[refresh-rate] change failed rc=$rc for ${target}Hz');
        return;
      }
      _appliedFrequency = target;
      _appliedFps = fps;
      debugPrint(
        '[refresh-rate] ${fps}fps -> ${target}Hz on $deviceName '
        '(${width}x$height, was ${currentFreq}Hz)',
      );
    } catch (e) {
      debugPrint('[refresh-rate] match failed: $e');
    }
  }

  /// Restore the refresh rate that was active before the first match.
  void restore() {
    final original = _originalDevMode;
    final deviceName = _deviceName;
    _originalDevMode = null;
    _deviceName = null;
    _appliedFrequency = null;
    _appliedFps = null;
    if (!Platform.isWindows || original == null || deviceName == null) {
      return;
    }
    try {
      final b = _bindings ??= _Bindings.load();
      final mode = Uint8List.fromList(original);
      _setU32(
        mode,
        _offFields,
        _u32(mode, _offFields) | _dmDisplayFrequency,
      );
      final rc = b.changeSettings(deviceName, mode, 0);
      debugPrint(
        '[refresh-rate] restored ${_u32(original, _offDisplayFrequency)}Hz '
        'on $deviceName rc=$rc',
      );
    } catch (e) {
      debugPrint('[refresh-rate] restore failed: $e');
    }
  }

  /// Effective refresh rate of a Windows integer mode. The fractional
  /// broadcast rates are reported rounded down: 23 = 23.976, 29 = 29.97,
  /// 59 = 59.94 (same convention mpv/Kodi rely on).
  static double _effectiveHz(int freq) => switch (freq) {
        23 => 23.976,
        29 => 29.97,
        59 => 59.94,
        _ => freq.toDouble(),
      };

  /// Pick the mode whose effective rate is the closest integer multiple
  /// of [fps], preferring the smallest multiple (23.976 -> 23 Hz mode,
  /// 25 -> 25 before 50, 30 -> 30 before 60).
  static int? _bestFrequency(Iterable<int> frequencies, double fps) {
    int? best;
    var bestError = double.infinity;
    var bestMultiple = 1 << 30;
    for (final freq in frequencies) {
      final hz = _effectiveHz(freq);
      final multiple = (hz / fps).round();
      if (multiple < 1) continue;
      final error = (hz - fps * multiple).abs();
      // Accept only near-exact multiples (within 0.6 Hz).
      if (error > 0.6) continue;
      if (error < bestError - 0.01 ||
          ((error - bestError).abs() <= 0.01 && multiple < bestMultiple)) {
        best = freq;
        bestError = error;
        bestMultiple = multiple;
      }
    }
    return best;
  }

  /// Pick the display to switch: prefer an attached 3840x2160 display
  /// (the TV), then the primary display, then the first attached one.
  (String, Uint8List)? _pickDisplay(_Bindings b) {
    (String, Uint8List)? firstAttached;
    (String, Uint8List)? primary;
    (String, Uint8List)? tv4k;
    for (var i = 0; i < 32; i++) {
      final device = b.enumDevices(i);
      if (device == null) break;
      final (name, flags) = device;
      if (flags & _displayDeviceAttachedToDesktop == 0) continue;
      final current = b.enumSettings(name, _enumCurrentSettings);
      if (current == null) continue;
      firstAttached ??= (name, current);
      if (flags & _displayDevicePrimaryDevice != 0) {
        primary ??= (name, current);
      }
      if (_u32(current, _offPelsWidth) == 3840 &&
          _u32(current, _offPelsHeight) == 2160) {
        // Prefer a primary 4K display if several exist.
        if (tv4k == null || flags & _displayDevicePrimaryDevice != 0) {
          tv4k = (name, current);
        }
      }
    }
    return tv4k ?? primary ?? firstAttached;
  }

  static int _u32(Uint8List bytes, int offset) =>
      ByteData.sublistView(bytes).getUint32(offset, Endian.little);

  static void _setU32(Uint8List bytes, int offset, int value) =>
      ByteData.sublistView(bytes).setUint32(offset, value, Endian.little);

  // DEVMODEW field offsets (struct is 220 bytes).
  static const int _devModeSize = 220;
  static const int _offFields = 72;
  static const int _offBitsPerPel = 168;
  static const int _offPelsWidth = 172;
  static const int _offPelsHeight = 176;
  static const int _offDisplayFrequency = 184;

  static const int _dmDisplayFrequency = 0x00400000;
  static const int _enumCurrentSettings = -1;
  static const int _cdsTest = 0x00000002;
  static const int _dispChangeSuccessful = 0;
  static const int _displayDeviceAttachedToDesktop = 0x00000001;
  static const int _displayDevicePrimaryDevice = 0x00000004;
}

typedef _GetProcessHeapNative = ffi.Pointer<ffi.Void> Function();
typedef _HeapAllocNative = ffi.Pointer<ffi.Void> Function(
  ffi.Pointer<ffi.Void>,
  ffi.Uint32,
  ffi.IntPtr,
);
typedef _HeapAllocDart = ffi.Pointer<ffi.Void> Function(
  ffi.Pointer<ffi.Void>,
  int,
  int,
);
typedef _HeapFreeNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Uint32,
  ffi.Pointer<ffi.Void>,
);
typedef _HeapFreeDart = int Function(
  ffi.Pointer<ffi.Void>,
  int,
  ffi.Pointer<ffi.Void>,
);
typedef _EnumDisplayDevicesNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint16>,
  ffi.Uint32,
  ffi.Pointer<ffi.Uint8>,
  ffi.Uint32,
);
typedef _EnumDisplayDevicesDart = int Function(
  ffi.Pointer<ffi.Uint16>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
);
typedef _EnumDisplaySettingsNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint16>,
  ffi.Int32,
  ffi.Pointer<ffi.Uint8>,
);
typedef _EnumDisplaySettingsDart = int Function(
  ffi.Pointer<ffi.Uint16>,
  int,
  ffi.Pointer<ffi.Uint8>,
);
typedef _ChangeDisplaySettingsExNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint16>,
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<ffi.Void>,
  ffi.Uint32,
  ffi.Pointer<ffi.Void>,
);
typedef _ChangeDisplaySettingsExDart = int Function(
  ffi.Pointer<ffi.Uint16>,
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<ffi.Void>,
  int,
  ffi.Pointer<ffi.Void>,
);

class _Bindings {
  final ffi.Pointer<ffi.Void> heap;
  final _HeapAllocDart heapAlloc;
  final _HeapFreeDart heapFree;
  final _EnumDisplayDevicesDart enumDisplayDevices;
  final _EnumDisplaySettingsDart enumDisplaySettings;
  final _ChangeDisplaySettingsExDart changeDisplaySettingsEx;

  _Bindings._({
    required this.heap,
    required this.heapAlloc,
    required this.heapFree,
    required this.enumDisplayDevices,
    required this.enumDisplaySettings,
    required this.changeDisplaySettingsEx,
  });

  factory _Bindings.load() {
    final kernel32 = ffi.DynamicLibrary.open('kernel32.dll');
    final user32 = ffi.DynamicLibrary.open('user32.dll');
    final getProcessHeap = kernel32.lookupFunction<_GetProcessHeapNative,
        _GetProcessHeapNative>('GetProcessHeap');
    return _Bindings._(
      heap: getProcessHeap(),
      heapAlloc:
          kernel32.lookupFunction<_HeapAllocNative, _HeapAllocDart>(
        'HeapAlloc',
      ),
      heapFree: kernel32.lookupFunction<_HeapFreeNative, _HeapFreeDart>(
        'HeapFree',
      ),
      enumDisplayDevices: user32.lookupFunction<_EnumDisplayDevicesNative,
          _EnumDisplayDevicesDart>('EnumDisplayDevicesW'),
      enumDisplaySettings: user32.lookupFunction<_EnumDisplaySettingsNative,
          _EnumDisplaySettingsDart>('EnumDisplaySettingsW'),
      changeDisplaySettingsEx: user32.lookupFunction<
          _ChangeDisplaySettingsExNative,
          _ChangeDisplaySettingsExDart>('ChangeDisplaySettingsExW'),
    );
  }

  ffi.Pointer<ffi.Uint8> _alloc(int bytes) {
    final ptr = heapAlloc(heap, 0x8, bytes).cast<ffi.Uint8>();
    if (ptr == ffi.nullptr) throw StateError('HeapAlloc failed');
    return ptr;
  }

  ffi.Pointer<ffi.Uint16> _allocUtf16(String text) {
    final units = text.codeUnits;
    final ptr = _alloc((units.length + 1) * 2).cast<ffi.Uint16>();
    final view = ptr.asTypedList(units.length + 1);
    view.setAll(0, units);
    view[units.length] = 0;
    return ptr;
  }

  /// Returns (deviceName, stateFlags) or null when [index] is exhausted.
  (String, int)? enumDevices(int index) {
    // DISPLAY_DEVICEW is 840 bytes.
    const size = 840;
    final ptr = _alloc(size);
    try {
      ByteData.sublistView(ptr.asTypedList(size))
          .setUint32(0, size, Endian.little);
      final rc = enumDisplayDevices(ffi.nullptr, index, ptr, 0);
      if (rc == 0) return null;
      final bytes = Uint8List.fromList(ptr.asTypedList(size));
      final nameUnits = <int>[];
      for (var off = 4; off < 4 + 64; off += 2) {
        final unit = bytes[off] | (bytes[off + 1] << 8);
        if (unit == 0) break;
        nameUnits.add(unit);
      }
      final flags =
          ByteData.sublistView(bytes).getUint32(324, Endian.little);
      return (String.fromCharCodes(nameUnits), flags);
    } finally {
      heapFree(heap, 0, ptr.cast());
    }
  }

  /// Returns the raw DEVMODEW bytes for [modeNum] (-1 = current).
  Uint8List? enumSettings(String deviceName, int modeNum) {
    final namePtr = _allocUtf16(deviceName);
    final ptr = _alloc(WindowsRefreshRateMatcher._devModeSize);
    try {
      // dmSize at offset 68.
      ByteData.sublistView(
        ptr.asTypedList(WindowsRefreshRateMatcher._devModeSize),
      ).setUint16(68, WindowsRefreshRateMatcher._devModeSize, Endian.little);
      final rc = enumDisplaySettings(namePtr, modeNum, ptr);
      if (rc == 0) return null;
      return Uint8List.fromList(
        ptr.asTypedList(WindowsRefreshRateMatcher._devModeSize),
      );
    } finally {
      heapFree(heap, 0, namePtr.cast());
      heapFree(heap, 0, ptr.cast());
    }
  }

  int changeSettings(String deviceName, Uint8List devMode, int flags) {
    final namePtr = _allocUtf16(deviceName);
    final ptr = _alloc(devMode.length);
    try {
      ptr.asTypedList(devMode.length).setAll(0, devMode);
      return changeDisplaySettingsEx(
        namePtr,
        ptr,
        ffi.nullptr,
        flags,
        ffi.nullptr,
      );
    } finally {
      heapFree(heap, 0, namePtr.cast());
      heapFree(heap, 0, ptr.cast());
    }
  }
}
