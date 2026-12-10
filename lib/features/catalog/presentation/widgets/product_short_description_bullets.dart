import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

// Solo se consultan los textos PUBLICOS de la descripción corta.
// La app sigue utilizando EXCLUSIVAMENTE el PHP autenticado para tarifas,
// promociones, stock, pedidos y presupuestos B2B.
class _ShortDescriptionSource {
  static final Map<int, Future<List<String>>> _cache =
      <int, Future<List<String>>>{};
  static final Map<int, Completer<List<String>>> _pending =
      <int, Completer<List<String>>>{};
  // Evita consultar una y otra vez los productos que la Store API pública
  // no expone. La API comercial sigue siendo la única fuente de precios B2B.
  static final Map<int, DateTime> _unavailableUntil = <int, DateTime>{};
  static Timer? _timer;

  static Future<List<String>> forProduct(int productId) {
    if (productId <= 0) return Future.value(const <String>[]);
    final existing = _cache[productId];
    if (existing != null) return existing;

    final missExpires = _unavailableUntil[productId];
    if (missExpires != null && DateTime.now().isBefore(missExpires)) {
      return Future<List<String>>.value(const <String>[]);
    }
    _unavailableUntil.remove(productId);
    if (_cache.length >= 180) _cache.clear();
    final completer = Completer<List<String>>();
    _cache[productId] = completer.future;
    _pending[productId] = completer;
    _timer ??= Timer(const Duration(milliseconds: 35), _flush);
    return completer.future;
  }

  static Future<void> _flush() async {
    _timer = null;
    if (_pending.isEmpty) return;

    final group = _pending.entries.take(24).toList(growable: false);
    for (final entry in group) {
      _pending.remove(entry.key);
    }
    if (_pending.isNotEmpty) {
      _timer = Timer(const Duration(milliseconds: 35), _flush);
    }

    final wanted = group.map((entry) => entry.key).toSet();
    final found = <int, List<String>>{};
    try {
      final uri = Uri.https('www.mundicam.com',
          '/wp-json/wc/store/v1/products', <String, String>{
        'include': wanted.join(','),
        'per_page': wanted.length.toString(),
        '_fields': 'id,short_description',
      });
      final response = await http.get(uri, headers: const <String, String>{
        'Accept': 'application/json',
      }).timeout(const Duration(seconds: 9));
      if (response.statusCode != 200) {
        throw StateError('Descripción pública no disponible');
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! List) {
        throw const FormatException('Respuesta inesperada');
      }
      for (final value in decoded) {
        if (value is! Map) continue;
        final id = int.tryParse(value['id']?.toString() ?? '');
        if (id == null || !wanted.contains(id)) continue;
        final html = value['short_description']?.toString() ?? '';
        if (html.length > 30000) continue;
        found[id] = _bulletLines(html);
      }
    } catch (_) {
      // El catálogo comercial no depende del servicio público de descripciones.
      // En un fallo de red se muestra el texto disponible en el PHP comercial.
    } finally {
      for (final entry in group) {
        final lines = found[entry.key] ?? const <String>[];
        if (lines.isEmpty) {
          _cache.remove(entry.key);
          _unavailableUntil[entry.key] =
              DateTime.now().add(const Duration(minutes: 10));
        } else {
          _unavailableUntil.remove(entry.key);
        }
        if (!entry.value.isCompleted) entry.value.complete(lines);
      }
    }
  }
}

String _decodeDescriptionEntities(String value) {
  return value
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#039;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&#8211;', '–')
      .replaceAll('&ndash;', '–')
      .replaceAll('&mdash;', '—')
      .replaceAll('&#8243;', '″')
      .replaceAllMapped(
        RegExp(r'&#(x[0-9a-fA-F]+|[0-9]+);'),
        (match) {
          final encoded = match.group(1) ?? '';
          final hexadecimal = encoded.startsWith('x');
          final point = int.tryParse(
            hexadecimal ? encoded.substring(1) : encoded,
            radix: hexadecimal ? 16 : 10,
          );
          return point != null && point > 0 && point <= 0x10FFFF
              ? String.fromCharCode(point)
              : match.group(0)!;
        },
      )
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

List<String> _bulletLines(String source) {
  if (source.trim().isEmpty) return const <String>[];
  // El HTML oficial WooCommerce conserva un <li> por característica.
  // No inferir saltos a partir de palabras: hay miles de productos diferentes.
  final matches = RegExp(r'<li\b[^>]*>([\s\S]*?)</li\s*>',
          caseSensitive: false)
      .allMatches(source)
      .toList();
  if (matches.isNotEmpty) {
    return matches
        .map((match) => _decodeDescriptionEntities((match.group(1) ?? '')
            .replaceAll(RegExp(r'<[^>]*>'), ' ')))
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
  }

  final separated = source
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'</(?:p|div|li)\s*>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]*>'), ' ')
      .replaceAll('\r', '\n');
  return separated
      .split('\n')
      .map((line) => _decodeDescriptionEntities(
          line.replaceFirst(RegExp(r'^\s*[•\-*–—·]+\s*'), '')))
      .where((line) => line.isNotEmpty)
      .toList(growable: false);
}

/// Una característica por viñeta; en tarjetas 4 puntos + Ver más/menos.
/// En la ficha se muestran todos. Si el PHP ha pegado los <li>, recupera
/// exclusivamente la descripción corta desde la Store API pública por ID.
class ProductShortDescriptionBullets extends StatefulWidget {
  const ProductShortDescriptionBullets({
    super.key,
    required this.text,
    this.productId = 0,
    this.showAll = false,
    this.textStyle,
    this.bulletColor = const Color(0xFF6B7280),
    this.itemSpacing = 4,
  });

  final String text;
  final int productId;
  final bool showAll;
  final TextStyle? textStyle;
  final Color bulletColor;
  final double itemSpacing;

  @override
  State<ProductShortDescriptionBullets> createState() =>
      _ProductShortDescriptionBulletsState();
}

class _ProductShortDescriptionBulletsState
    extends State<ProductShortDescriptionBullets> {
  bool _expanded = false;
  Future<List<String>>? _officialLines;

  @override
  void initState() {
    super.initState();
    _refreshSource();
  }

  @override
  void didUpdateWidget(covariant ProductShortDescriptionBullets oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.productId != widget.productId ||
        oldWidget.text != widget.text) {
      _expanded = false;
      _refreshSource();
    }
  }

  void _refreshSource() {
    // Si Flutter ya recibió líneas separadas, no se hace ninguna petición.
    // Un único bloque pegado debe recuperarse por ID para no adivinar puntos.
    _officialLines = widget.productId > 0 && _bulletLines(widget.text).length <= 1
        ? _ShortDescriptionSource.forProduct(widget.productId)
        : null;
  }

  @override
  Widget build(BuildContext context) {
    final localLines = _bulletLines(widget.text);
    final future = _officialLines;
    if (future == null) return _content(localLines);
    return FutureBuilder<List<String>>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          // Sin texto «Cargando…» ni bloque vacío: muestra de inmediato
          // los separadores que ya haya enviado el backend comercial.
          return _content(localLines);
        }
        final official = snapshot.data ?? const <String>[];
        return _content(official.isNotEmpty ? official : localLines);
      },
    );
  }

  Widget _content(List<String> lines) {
    if (lines.isEmpty) return const SizedBox.shrink();
    final expanded = widget.showAll || _expanded;
    final visible = expanded ? lines : lines.take(4).toList(growable: false);
    final style = widget.textStyle ??
        const TextStyle(
          fontSize: 11.4,
          color: Color(0xFF6B7280),
          height: 1.4,
          fontWeight: FontWeight.w500,
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var index = 0; index < visible.length; index++)
          Padding(
            padding: EdgeInsets.only(
              bottom: index == visible.length - 1 ? 0 : widget.itemSpacing,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('•', style: style.copyWith(color: widget.bulletColor)),
                const SizedBox(width: 6),
                Expanded(child: Text(visible[index], style: style)),
              ],
            ),
          ),
        if (!widget.showAll && lines.length > 4) ...[
          const SizedBox(height: 5),
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                _expanded ? 'Ver menos' : 'Ver más',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFFC62626),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
