import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FavoriteHost {
  const FavoriteHost({
    required this.address,
    required this.port,
    this.name,
    this.hasPassword = false,
  });

  final String address;
  final int port;
  final String? name;
  final bool hasPassword;

  static String endpointKey(String address, int port) =>
      jsonEncode([address.toLowerCase(), port]);

  String get key => endpointKey(address, port);

  String get endpoint =>
      address.contains(':') ? '[$address]:$port' : '$address:$port';

  FavoriteHost withPassword(bool saved) => FavoriteHost(
        address: address,
        port: port,
        name: name,
        hasPassword: saved,
      );

  Map<String, Object?> toJson() => {
        'address': address,
        'port': port,
        'name': name,
        'hasPassword': hasPassword,
      };

  static FavoriteHost? fromJson(String entry) {
    try {
      final decoded = jsonDecode(entry);
      if (decoded case {'address': String address, 'port': int port}
          when address.isNotEmpty && port >= 1 && port <= 65535) {
        return FavoriteHost(
          address: address,
          port: port,
          name: decoded['name'] is String ? decoded['name'] as String : null,
          hasPassword: decoded['hasPassword'] == true,
        );
      }
    } on FormatException {
      // A damaged entry should not prevent loading the rest of the list.
    }
    return null;
  }
}

class FavoriteStore {
  static const _favoritesKey = 'favoriteHosts';
  final _preferences = SharedPreferencesAsync();
  final _secrets = const FlutterSecureStorage();

  Future<List<FavoriteHost>> load() async {
    final entries = await _preferences.getStringList(_favoritesKey) ?? [];
    return [
      for (final entry in entries)
        if (FavoriteHost.fromJson(entry) case final favorite?) favorite,
    ];
  }

  Future<void> save(List<FavoriteHost> favorites) => _preferences.setStringList(
        _favoritesKey,
        [for (final favorite in favorites) jsonEncode(favorite.toJson())],
      );

  String _passwordKey(FavoriteHost favorite) =>
      'viewer.host.password.${favorite.key}';

  Future<String?> readPassword(FavoriteHost favorite) =>
      _secrets.read(key: _passwordKey(favorite));

  Future<void> writePassword(FavoriteHost favorite, String password) =>
      _secrets.write(key: _passwordKey(favorite), value: password);

  Future<void> deletePassword(FavoriteHost favorite) =>
      _secrets.delete(key: _passwordKey(favorite));
}
