import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Persistent metadata-only cache for the ten main MundiCam categories.
/// No prices, stock, user data, tokens, orders or authentication are stored.
/// Entries are scoped to an already-authenticated account, roles and API origin.
class CatalogFilterSnapshotCache {
  CatalogFilterSnapshotCache._();

  static const String keyPrefix = 'mundicam_facets_local_v1_';
  static const Duration checkEvery = Duration(hours: 1);
  static const Duration maximumStale = Duration(hours: 24);

  // IDs checked against the real category slugs on the VPS, 17 Nov 2026.
  static const Set<int> mainCategoryIds = {
    44, // VIDEO CCTV HD
    144, // VIDEO IP HD
    85, // COMPLEMENTOS
    265, // INTRUSION
    419, // ACCESOS
    415, // INCENDIO
    186, // NETWORKING
    369, // ENERGIA
    444, // ANTIHURTO
    1770, // OUTLET
  };

  static bool canStore({required String scope, required int categoryId}) =>
      mainCategoryIds.contains(categoryId) &&
      scope.contains('|user:') &&
      !scope.contains('|user:anon|') &&
      scope.length < 400;

  static String _key(String scope, int categoryId) =>
      keyPrefix + base64Url.encode(utf8.encode(scope + '|category:' + categoryId.toString()));

  static Future<CatalogFilterSnapshot?> read({
    required String scope,
    required int categoryId,
    DateTime? now,
  }) async {
    if (!canStore(scope: scope, categoryId: categoryId)) return null;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key(scope, categoryId));
    if (raw == null || raw.isEmpty) return null;
    try {
      final value = jsonDecode(raw);
      if (value is! Map ||
          value['schema'] != 1 ||
          value['scope'] != scope ||
          value['category_id'] != categoryId) {
        return null;
      }
      final savedMs = value['saved_at_ms'];
      final checkedMs = value['checked_at_ms'];
      final groupsRaw = value['groups'];
      if (savedMs is! int || checkedMs is! int || groupsRaw is! List) {
        return null;
      }
      final instant = now ?? DateTime.now();
      final age = instant.difference(DateTime.fromMillisecondsSinceEpoch(savedMs));
      final checkedAge =
          instant.difference(DateTime.fromMillisecondsSinceEpoch(checkedMs));
      if (age.isNegative ||
          checkedAge > maximumStale ||
          checkedAge.isNegative ||
          checkedMs < savedMs) {
        return null;
      }
      if (groupsRaw.length > 200) return null;
      final groups = <Map<String, dynamic>>[];
      for (final rawGroup in groupsRaw) {
        if (rawGroup is! Map) return null;
        final group = Map<String, dynamic>.from(rawGroup);
        if (group['taxonomy'] is! String ||
            (group['taxonomy'] as String).trim().isEmpty ||
            group['title'] is! String ||
            (group['attribute_id'] != null && group['attribute_id'] is! int) ||
            group['options'] is! List ||
            (group['options'] as List).length > 1000) {
          return null;
        }
        final options = <Map<String, dynamic>>[];
        for (final rawOption in group['options'] as List) {
          if (rawOption is! Map) return null;
          final option = Map<String, dynamic>.from(rawOption);
          if (option['id'] is! int ||
              (option['id'] as int) <= 0 ||
              option['name'] is! String ||
              (option['name'] as String).isEmpty ||
              option['count'] is! int ||
              (option['count'] as int) < 0) {
            return null;
          }
          options.add(option);
        }
        groups.add({...group, 'options': options});
      }
      return CatalogFilterSnapshot(
        groups: groups,
        savedAt: DateTime.fromMillisecondsSinceEpoch(savedMs),
        checkedAt: DateTime.fromMillisecondsSinceEpoch(checkedMs),
        needsCheck: checkedAge >= checkEvery,
      );
    } catch (_) {
      // Corrupted snapshots must never override the authenticated API.
      return null;
    }
  }

  static Future<void> write({
    required String scope,
    required int categoryId,
    required List<Map<String, dynamic>> groups,
    DateTime? now,
    DateTime? originalSavedAt,
  }) async {
    if (!canStore(scope: scope, categoryId: categoryId)) return;
    final prefs = await SharedPreferences.getInstance();
    final instant = now ?? DateTime.now();
    final savedAt = originalSavedAt ?? instant;
    final payload = jsonEncode({
      'schema': 1,
      'scope': scope,
      'category_id': categoryId,
      'saved_at_ms': savedAt.millisecondsSinceEpoch,
      'checked_at_ms': instant.millisecondsSinceEpoch,
      'groups': groups,
    });
    await prefs.setString(_key(scope, categoryId), payload);
  }

  static Future<void> clearAll() async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys().where((key) => key.startsWith(keyPrefix))) {
      await prefs.remove(key);
    }
  }
}

class CatalogFilterSnapshot {
  final List<Map<String, dynamic>> groups;
  final DateTime savedAt;
  final DateTime checkedAt;
  final bool needsCheck;

  const CatalogFilterSnapshot({
    required this.groups,
    required this.savedAt,
    required this.checkedAt,
    required this.needsCheck,
  });
}
