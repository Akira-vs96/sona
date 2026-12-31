import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:sona/core/audio/sona_audio_engine.dart';
import 'package:sona/core/models/sona_models.dart';

/// Pure-Dart MPRIS2 D-Bus server for Linux (`org.mpris.MediaPlayer2.sona`).
/// Enables media keys, Bluetooth headset buttons, GNOME media widget, and `playerctl`.
class LinuxMprisService {
  LinuxMprisService({
    required this.engine,
    required this.onRaiseWindow,
    required this.onQuitApp,
  });

  final SonaAudioEngine engine;
  final VoidCallback onRaiseWindow;
  final VoidCallback onQuitApp;

  DBusClient? _client;
  _SonaMprisObject? _object;

  Future<void> start() async {
    if (!Platform.isLinux) return;
    try {
      final client = DBusClient.session();
      _client = client;
      final obj = _SonaMprisObject(
        engine: engine,
        onRaise: onRaiseWindow,
        onQuit: onQuitApp,
      );
      _object = obj;
      await client.registerObject(obj);
      await client.requestName('org.mpris.MediaPlayer2.sona');
      engine.addMetadataListener(_onMetadataChanged);
    } catch (e) {
      debugPrint('MPRIS init warning: $e');
    }
  }

  void _onMetadataChanged() => _object?.emitMetadataChanged();

  Future<void> dispose() async {
    engine.removeMetadataListener(_onMetadataChanged);
    if (_client != null) {
      try {
        await _client!.close();
      } catch (_) {}
      _client = null;
    }
  }
}

class _SonaMprisObject extends DBusObject {
  _SonaMprisObject({
    required this.engine,
    required this.onRaise,
    required this.onQuit,
  }) : super(DBusObjectPath('/org/mpris/MediaPlayer2'));

  final SonaAudioEngine engine;
  final VoidCallback onRaise;
  final VoidCallback onQuit;

  static const _rootIface = 'org.mpris.MediaPlayer2';
  static const _playerIface = 'org.mpris.MediaPlayer2.Player';

  DBusValue _buildMetadata() {
    final track = engine.currentTrack.value;
    if (track == null) {
      return DBusDict.stringVariant({
        'mpris:trackid': DBusObjectPath('/org/mpris/MediaPlayer2/TrackList/NoTrack'),
      });
    }
    final safeId = track.id.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_');
    final map = <String, DBusValue>{
      'mpris:trackid': DBusObjectPath('/dev/sona/track/$safeId'),
      'mpris:length': DBusInt64(track.durationMs * 1000),
      'xesam:title': DBusString(track.title),
      'xesam:artist': DBusArray.string([track.artist]),
      'xesam:album': DBusString(track.album),
    };
    if (track.artworkUrl != null && track.artworkUrl!.isNotEmpty) {
      map['mpris:artUrl'] = DBusString(track.artworkUrl!);
    }
    return DBusDict.stringVariant(map);
  }

  String _playbackStatus() => engine.isPlaying.value ? 'Playing' : 'Paused';

  String _loopStatus() => switch (engine.repeatMode.value) {
        SonaRepeatMode.off => 'None',
        SonaRepeatMode.all => 'Playlist',
        SonaRepeatMode.one => 'Track',
      };

  void emitMetadataChanged() {
    unawaited(emitPropertiesChanged(
      _playerIface,
      changedProperties: {
        'PlaybackStatus': DBusString(_playbackStatus()),
        'Metadata': _buildMetadata(),
        'Volume': DBusDouble(engine.volume.value),
        'Shuffle': DBusBoolean(engine.shuffle.value),
        'LoopStatus': DBusString(_loopStatus()),
        'CanGoNext': DBusBoolean(engine.canGoNext),
        'CanGoPrevious': DBusBoolean(engine.canGoPrevious),
      },
    ));
  }

  @override
  List<DBusIntrospectInterface> introspect() {
    return [
      DBusIntrospectInterface(
        _rootIface,
        methods: [
          DBusIntrospectMethod('Raise'),
          DBusIntrospectMethod('Quit'),
        ],
        properties: [
          DBusIntrospectProperty('CanQuit', DBusSignature('b'), access: DBusPropertyAccess.read),
          DBusIntrospectProperty('CanRaise', DBusSignature('b'), access: DBusPropertyAccess.read),
          DBusIntrospectProperty('HasTrackList', DBusSignature('b'), access: DBusPropertyAccess.read),
          DBusIntrospectProperty('Identity', DBusSignature('s'), access: DBusPropertyAccess.read),
          DBusIntrospectProperty('DesktopEntry', DBusSignature('s'), access: DBusPropertyAccess.read),
          DBusIntrospectProperty('SupportedUriSchemes', DBusSignature('as'), access: DBusPropertyAccess.read),
          DBusIntrospectProperty('SupportedMimeTypes', DBusSignature('as'), access: DBusPropertyAccess.read),
        ],
      ),
      DBusIntrospectInterface(
        _playerIface,
        methods: [
          DBusIntrospectMethod('Next'),
          DBusIntrospectMethod('Previous'),
          DBusIntrospectMethod('Pause'),
          DBusIntrospectMethod('PlayPause'),
          DBusIntrospectMethod('Stop'),
          DBusIntrospectMethod('Play'),
          DBusIntrospectMethod('Seek', args: [
            DBusIntrospectArgument(DBusSignature('x'), DBusArgumentDirection.in_, name: 'Offset'),
          ]),
          DBusIntrospectMethod('SetPosition', args: [
            DBusIntrospectArgument(DBusSignature('o'), DBusArgumentDirection.in_, name: 'TrackId'),
            DBusIntrospectArgument(DBusSignature('x'), DBusArgumentDirection.in_, name: 'Position'),
          ]),
        ],
        properties: [
          DBusIntrospectProperty('PlaybackStatus', DBusSignature('s'), access: DBusPropertyAccess.read),
          DBusIntrospectProperty('LoopStatus', DBusSignature('s'), access: DBusPropertyAccess.readwrite),
          DBusIntrospectProperty('Rate', DBusSignature('d'), access: DBusPropertyAccess.readwrite),
          DBusIntrospectProperty('Shuffle', DBusSignature('b'), access: DBusPropertyAccess.readwrite),
          DBusIntrospectProperty('Metadata', DBusSignature('a{sv}'), access: DBusPropertyAccess.read),
          DBusIntrospectProperty('Volume', DBusSignature('d'), access: DBusPropertyAccess.readwrite),
          DBusIntrospectProperty('Position', DBusSignature('x'), access: DBusPropertyAccess.read),
          DBusIntrospectProperty('CanGoNext', DBusSignature('b'), access: DBusPropertyAccess.read),
          DBusIntrospectProperty('CanGoPrevious', DBusSignature('b'), access: DBusPropertyAccess.read),
          DBusIntrospectProperty('CanPlay', DBusSignature('b'), access: DBusPropertyAccess.read),
          DBusIntrospectProperty('CanPause', DBusSignature('b'), access: DBusPropertyAccess.read),
          DBusIntrospectProperty('CanSeek', DBusSignature('b'), access: DBusPropertyAccess.read),
          DBusIntrospectProperty('CanControl', DBusSignature('b'), access: DBusPropertyAccess.read),
        ],
      ),
    ];
  }

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall methodCall) async {
    if (methodCall.interface == _rootIface) {
      if (methodCall.name == 'Raise') {
        onRaise();
        return DBusMethodSuccessResponse();
      }
      if (methodCall.name == 'Quit') {
        onQuit();
        return DBusMethodSuccessResponse();
      }
    }
    if (methodCall.interface == _playerIface) {
      switch (methodCall.name) {
        case 'Next':
          unawaited(engine.next());
          return DBusMethodSuccessResponse();
        case 'Previous':
          unawaited(engine.previous());
          return DBusMethodSuccessResponse();
        case 'Pause':
        case 'Stop':
          unawaited(engine.pause());
          return DBusMethodSuccessResponse();
        case 'Play':
          unawaited(engine.resume());
          return DBusMethodSuccessResponse();
        case 'PlayPause':
          unawaited(engine.togglePlayPause());
          return DBusMethodSuccessResponse();
        case 'Seek':
          final offsetUs = (methodCall.values.first as DBusInt64).value;
          final cur = engine.progress.value.position;
          unawaited(engine.seek(cur + Duration(microseconds: offsetUs)));
          return DBusMethodSuccessResponse();
        case 'SetPosition':
          final posUs = (methodCall.values[1] as DBusInt64).value;
          unawaited(engine.seek(Duration(microseconds: posUs)));
          return DBusMethodSuccessResponse();
      }
    }
    return DBusMethodErrorResponse.unknownMethod();
  }

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    if (interface == _rootIface) {
      switch (name) {
        case 'CanQuit':
        case 'CanRaise':
          return DBusGetPropertyResponse(const DBusBoolean(true));
        case 'HasTrackList':
          return DBusGetPropertyResponse(const DBusBoolean(false));
        case 'Identity':
          return DBusGetPropertyResponse(const DBusString('Sona'));
        case 'DesktopEntry':
          return DBusGetPropertyResponse(const DBusString('sona'));
        case 'SupportedUriSchemes':
          return DBusGetPropertyResponse(DBusArray.string(['file', 'http', 'https']));
        case 'SupportedMimeTypes':
          return DBusGetPropertyResponse(DBusArray.string([
            'audio/flac',
            'audio/mpeg',
            'audio/opus',
            'audio/ogg',
            'audio/mp4',
            'audio/wav',
          ]));
      }
    }
    if (interface == _playerIface) {
      switch (name) {
        case 'PlaybackStatus':
          return DBusGetPropertyResponse(DBusString(_playbackStatus()));
        case 'LoopStatus':
          return DBusGetPropertyResponse(DBusString(_loopStatus()));
        case 'Rate':
          return DBusGetPropertyResponse(const DBusDouble(1.0));
        case 'Shuffle':
          return DBusGetPropertyResponse(DBusBoolean(engine.shuffle.value));
        case 'Metadata':
          return DBusGetPropertyResponse(_buildMetadata());
        case 'Volume':
          return DBusGetPropertyResponse(DBusDouble(engine.volume.value));
        case 'Position':
          return DBusGetPropertyResponse(DBusInt64(engine.progress.value.position.inMicroseconds));
        case 'CanGoNext':
          return DBusGetPropertyResponse(DBusBoolean(engine.canGoNext));
        case 'CanGoPrevious':
          return DBusGetPropertyResponse(DBusBoolean(engine.canGoPrevious));
        case 'CanPlay':
        case 'CanPause':
        case 'CanSeek':
        case 'CanControl':
          return DBusGetPropertyResponse(const DBusBoolean(true));
      }
    }
    return DBusMethodErrorResponse.unknownProperty();
  }

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async {
    final map = <String, DBusValue>{};
    final props = interface == _rootIface
        ? ['CanQuit', 'CanRaise', 'HasTrackList', 'Identity', 'DesktopEntry', 'SupportedUriSchemes', 'SupportedMimeTypes']
        : interface == _playerIface
            ? ['PlaybackStatus', 'LoopStatus', 'Rate', 'Shuffle', 'Metadata', 'Volume', 'Position', 'CanGoNext', 'CanGoPrevious', 'CanPlay', 'CanPause', 'CanSeek', 'CanControl']
            : <String>[];
    for (final prop in props) {
      final res = await getProperty(interface, prop);
      if (res is DBusGetPropertyResponse) {
        map[prop] = (res.returnValues.first as DBusVariant).value;
      }
    }
    return DBusGetAllPropertiesResponse(map);
  }

  @override
  Future<DBusMethodResponse> setProperty(String interface, String name, DBusValue value) async {
    if (interface == _playerIface) {
      if (name == 'Volume' && value is DBusDouble) {
        unawaited(engine.setVolume(value.value));
        return DBusMethodSuccessResponse();
      }
      if (name == 'Shuffle' && value is DBusBoolean) {
        engine.setShuffle(value.value);
        return DBusMethodSuccessResponse();
      }
      if (name == 'LoopStatus' && value is DBusString) {
        final mode = switch (value.value) {
          'None' => SonaRepeatMode.off,
          'Track' => SonaRepeatMode.one,
          _ => SonaRepeatMode.all,
        };
        engine.setRepeatMode(mode);
        return DBusMethodSuccessResponse();
      }
    }
    return DBusMethodErrorResponse.propertyReadOnly();
  }
}
