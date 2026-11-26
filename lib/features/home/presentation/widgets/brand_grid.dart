import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:http/http.dart' as http;

import 'package:mundicam/core/network/api_service.dart';
import 'package:mundicam/features/catalog/presentation/pages/categorias_por_marca_page.dart';
import 'package:mundicam/shared/theme/app_theme.dart';

final homeBrandsProvider =
FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final brands =
  await ApiService().getMarcas(hideEmpty: true, forceRefresh: true);

  final deduped = <Map<String, dynamic>>[];
  final seen = <String>{};

  for (final rawBrand in brands) {
    final brand = Map<String, dynamic>.from(rawBrand);
    final name = brand['name']?.toString() ?? '';
    final slug = brand['slug']?.toString() ?? '';

    final canonical = _canonicalBrandKey(
      name.isNotEmpty ? name : slug,
    );

    if (canonical.isEmpty || !seen.add(canonical)) {
      continue;
    }

    deduped.add(brand);
  }

  final indexed = List.generate(
    deduped.length,
        (index) => MapEntry(index, deduped[index]),
  );

  indexed.sort((a, b) {
    final priorityA =
    _brandPriority(a.value['name']?.toString() ?? '');
    final priorityB =
    _brandPriority(b.value['name']?.toString() ?? '');

    if (priorityA != priorityB) {
      return priorityA.compareTo(priorityB);
    }

    // Para marcas no destacadas conservamos el orden que entrega la API/web.
    return a.key.compareTo(b.key);
  });

  return indexed.map((entry) => entry.value).toList();
});

final homeBrandAssetsProvider =
FutureProvider<Map<String, String>>((ref) async {
  final manifest =
  await AssetManifest.loadFromAssetBundle(rootBundle);

  final assets = <String, String>{};

  for (final path in manifest.listAssets()) {
    final lowerPath = path.toLowerCase();

    if (!lowerPath.startsWith('assets/brands/')) {
      continue;
    }

    if (!(lowerPath.endsWith('.png') ||
        lowerPath.endsWith('.jpg') ||
        lowerPath.endsWith('.jpeg') ||
        lowerPath.endsWith('.webp'))) {
      continue;
    }

    final fileName = path.split('/').last;
    final dot = fileName.lastIndexOf('.');
    final baseName =
    dot > 0 ? fileName.substring(0, dot) : fileName;

    final canonical = _canonicalBrandKey(baseName);

    if (canonical.isEmpty) {
      continue;
    }

    // UNV tiene varias imágenes históricas que canonicalizan a la misma clave.
    // Priorizamos siempre el fichero exacto UNV.png para que el orden del
    // AssetManifest no seleccione una variante antigua.
    if (canonical == 'unv') {
      final rawKey = _brandKey(baseName);

      if (rawKey == 'unv' || !assets.containsKey('unv')) {
        assets['unv'] = path;
      }

      continue;
    }

    if (canonical == 'vaelsys') {
      // Conservamos siempre la ruta real que Flutter ha empaquetado.
      assets['vaelsys'] = path;
      continue;
    }

    assets.putIfAbsent(
      canonical,
      () => path,
    );
  }

  return assets;
});


// Solo estas marcas pueden consultar logotipos web: las aprobadas.
// DMTECH y TESA ASSA ABLOY se fijan exclusivamente a assets Flutter locales.
const _webLogoBrandKeys = <String>{
  'teletek',
  'anviz',
  'imou',
  'tenda',
  'visonic',
};

// URLs oficiales verificadas. Evitan esperar la consulta REST de marcas
// antes de mostrar estos tres logos; la respuesta web posterior sigue
// teniendo prioridad si la tienda publica una imagen diferente.
const _immediateWebBrandLogoUrls = <String, String>{
  'anviz': 'https://www.mundicam.com/wp-content/uploads/2018/04/logo-ANVIZ-client.png',
  'imou': 'https://www.mundicam.com/wp-content/uploads/2026/11/imou-pro-2027.png',
  'visonic': 'https://www.mundicam.com/wp-content/uploads/2026/11/visonic-IQ-V1-scaled.png',
};

// El sitio identifica Visonic como VISONIC-IQ; la marca de la app puede
// aparecer con la denominacion historica Visonic/Visionic.
// Esta equivalencia es exclusiva de la imagen, NO del filtro de marcas.
String _webLogoBrandKey(String brandName) {
  final key = _canonicalBrandKey(brandName);
  return key == 'visoniciq' ? 'visonic' : key;
}

// Endpoint publico de WooCommerce: solo se extraen imagenes de las cinco
// marcas permitidas; no se consultan tokens, descuentos ni datos de clientes.
// Si falta imagen (TELETEK actualmente), mantenemos el asset original.
final _selectedWebBrandLogosProvider =
    FutureProvider.autoDispose<Map<String, String>>((ref) async {
  try {
    final response = await http.get(
      Uri.https('www.mundicam.com', '/wp-json/wc/store/v1/products/brands'),
      headers: const <String, String>{
        'Accept': 'application/json',
        'Cache-Control': 'no-cache',
      },
    ).timeout(const Duration(seconds: 8));

    if (response.statusCode != 200) {
      return const <String, String>{};
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! List) {
      return const <String, String>{};
    }

    final logos = <String, String>{};
    for (final raw in decoded) {
      if (raw is! Map) continue;
      final name = raw['name']?.toString().trim() ?? '';
      final key = _webLogoBrandKey(name);
      if (!_webLogoBrandKeys.contains(key)) continue;

      final image = raw['image'];
      final url = image is Map
          ? (image['src']?.toString().trim() ?? '')
          : '';
      if (!_isOfficialBrandLogoUrl(url)) continue;
      logos.putIfAbsent(key, () => url);
    }
    return logos;
  } catch (_) {
    // La tienda y los logos de las demas marcas no dependen de esta consulta.
    return const <String, String>{};
  }
});

bool _isOfficialBrandLogoUrl(String url) {
  final uri = Uri.tryParse(url);
  return uri != null &&
      uri.scheme == 'https' &&
      (uri.host == 'www.mundicam.com' || uri.host == 'mundicam.com') &&
      uri.path.startsWith('/wp-content/uploads/');
}

class BrandGrid extends ConsumerWidget {
  final VoidCallback? onGoCart;
  final VoidCallback? onGoQuotes;

  const BrandGrid({
    super.key,
    this.onGoCart,
    this.onGoQuotes,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final brandsAsync = ref.watch(homeBrandsProvider);

    final selectedWebBrandLogos =
        ref.watch(_selectedWebBrandLogosProvider).maybeWhen(
          data: (logos) => logos,
          orElse: () => const <String, String>{},
        );

    final localBrandAssets =
    ref.watch(homeBrandAssetsProvider).maybeWhen(
      data: (assets) => assets,
      orElse: () => const <String, String>{},
    );

    return brandsAsync.when(
      loading: () => const SizedBox(
        height: 200,
        child: Center(
          child: CircularProgressIndicator(
            color: AppColors.primary,
          ),
        ),
      ),
      error: (error, stack) => SizedBox(
        height: 130,
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Text('Error al cargar marcas'),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () =>
                    ref.invalidate(homeBrandsProvider),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('REINTENTAR'),
              ),
            ],
          ),
        ),
      ),
      data: (brands) {
        final visibleBrands = brands.where((brand) {
          final id = _parseInt(brand['id']);
          final name =
              brand['name']?.toString().trim() ?? '';

          return id > 0 && name.isNotEmpty;
        }).toList();

        if (visibleBrands.isEmpty) {
          return const SizedBox(
            height: 120,
            child: Center(
              child: Text('No hay marcas disponibles'),
            ),
          );
        }

        return Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 10,
          ),
          child: GridView.builder(
            shrinkWrap: true,
            physics:
            const NeverScrollableScrollPhysics(),
            itemCount: visibleBrands.length,
            gridDelegate:
            const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 2.25,
            ),
            itemBuilder: (context, index) {
              final brand = visibleBrands[index];

              final brandId =
              _parseInt(brand['id']);

              final brandName =
                  brand['name']?.toString().trim() ?? '';

              final brandTaxonomy =
                  brand['taxonomy']
                      ?.toString()
                      .trim() ??
                      '';

              return _BrandCard(
                brand: brand,
                selectedWebBrandLogos: selectedWebBrandLogos,
                localBrandAssets: localBrandAssets,
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (context) =>
                          CategoriasPorMarcaPage(
                            brandId: brandId,
                            brandName: brandName,
                            brandTaxonomy:
                            brandTaxonomy,
                            onGoCart: onGoCart,
                            onGoQuotes: onGoQuotes,
                          ),
                    ),
                  );
                },
              );
            },
          ),
        );
      },
    );
  }
}

class _BrandCard extends StatelessWidget {
  final Map<String, dynamic> brand;
  final Map<String, String> selectedWebBrandLogos;
  final Map<String, String> localBrandAssets;
  final VoidCallback onTap;

  const _BrandCard({
    required this.brand,
    required this.selectedWebBrandLogos,
    required this.localBrandAssets,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final name =
        brand['name']?.toString().trim() ?? '';

    final imageUrl =
        brand['image_full']?.toString().trim().isNotEmpty == true
            ? brand['image_full']!.toString().trim()
            : (brand['image']?.toString().trim().isNotEmpty == true
                ? brand['image']!.toString().trim()
                : (brand['image_thumbnail']?.toString().trim() ?? ''));

    final assetPath =
    _brandAssetPath(
      name,
      localBrandAssets,
    );

    final webLogoKey = _webLogoBrandKey(name);
    // SOLO DMTECH y TESA ASSA ABLOY quedan fijadas a los originales
    // aportados y aprobados para la app (assets locales, nunca desde web).
    final approvedLocalAsset = webLogoKey == 'dmtech'
        ? 'assets/brands/DMTECH.png'
        : webLogoKey == 'tesaassaabloy'
            ? 'assets/brands/Tesa-assa-abloy.webp'
            : null;

    // TELETEK y TENDA continúan con los archivos oficiales de la web.
    // Las demás marcas conservan exactamente su tratamiento anterior.
    final selectedWebUrl = webLogoKey == 'teletek'
        ? 'https://www.mundicam.com/wp-content/uploads/2026/02/TELETEK-LOGO-1.png'
        : webLogoKey == 'tenda'
            ? 'https://www.mundicam.com/wp-content/uploads/2025/01/logo-TENDA-client-copia.png'
            : (_webLogoBrandKeys.contains(webLogoKey)
                ? (selectedWebBrandLogos[webLogoKey] ??
                    _immediateWebBrandLogoUrls[webLogoKey] ?? '')
                : '');
    final hasSelectedWebLogo = _isOfficialBrandLogoUrl(selectedWebUrl);

    // Para DMTECH y TESA se prohíbe recurrir al logo de red.
    // Para todas las otras marcas se mantiene el comportamiento existente.
    final displayedAssetPath = approvedLocalAsset ??
        (hasSelectedWebLogo ? null : assetPath);
    final displayedNetworkUrl = approvedLocalAsset != null
        ? ''
        : (hasSelectedWebLogo ? selectedWebUrl : imageUrl);

    // La propia marca es el botón completo.
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius:
        BorderRadius.circular(18),
        child: Ink(
          decoration: BoxDecoration(
            color:
            const Color(0xFFF4F5F7),
            borderRadius:
            BorderRadius.circular(18),
          ),
          child: ClipRRect(
            borderRadius:
            BorderRadius.circular(18),
            child: SizedBox.expand(
              child: _BrandLogo(
                brandName: name,
                assetPath: displayedAssetPath,
                networkUrl: displayedNetworkUrl,
                backupAssetPath: hasSelectedWebLogo ? assetPath : null,
                cacheWebLogo: approvedLocalAsset == null && hasSelectedWebLogo,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BrandLogo extends StatelessWidget {
  final String brandName;
  final String? assetPath;
  final String networkUrl;
  final String? backupAssetPath;
  final bool cacheWebLogo;

  const _BrandLogo({
    required this.brandName,
    required this.assetPath,
    required this.networkUrl,
    required this.backupAssetPath,
    required this.cacheWebLogo,
  });

  @override
  Widget build(BuildContext context) {
    final ImageProvider? provider;

    if (assetPath != null &&
        assetPath!.isNotEmpty) {
      provider = AssetImage(
        assetPath!,
      );
    } else if (networkUrl.isNotEmpty &&
        (networkUrl.startsWith('http://') ||
            networkUrl.startsWith(
              'https://',
            ))) {
      // Solo estas cinco marcas usan caché persistente entre aperturas.
      // El resto de logotipos mantiene el proveedor anterior.
      provider = cacheWebLogo
          ? CachedNetworkImageProvider(networkUrl)
          : NetworkImage(networkUrl);
    } else {
      provider = null;
    }

    if (provider == null) {
      return _fallback();
    }

    // Las imágenes de assets/brands ya están preparadas para las tarjetas.
    // Aquí limitamos su ocupación visual para que ninguna quede pegada
    // a los bordes ni parezca excesivamente grande.
    //
    // Mantiene BoxFit.contain: no recorta ni deforma el logotipo.
    final logoSize = _brandVisualSize(brandName);

    return ClipRect(
      child: Center(
        child: FractionallySizedBox(
          widthFactor: logoSize.width,
          heightFactor: logoSize.height,
          child: Image(
            image: provider,
            fit: BoxFit.contain,
            alignment: Alignment.center,
            filterQuality: FilterQuality.high,
            gaplessPlayback: true,
            errorBuilder: (
              context,
              error,
              stackTrace,
            ) {
              // Solo en una de las marcas web: si falla el logo web,
              // mostrar exactamente el mismo archivo local de antes.
              if (backupAssetPath != null &&
                  backupAssetPath!.isNotEmpty) {
                return Image.asset(
                  backupAssetPath!,
                  fit: BoxFit.contain,
                  alignment: Alignment.center,
                  filterQuality: FilterQuality.high,
                  errorBuilder: (_, __, ___) => _fallback(),
                );
              }
              return _fallback();
            },
          ),
        ),
      ),
    );
  }

  Widget _fallback() {
    final words = brandName
        .trim()
        .split(RegExp(r'\s+'))
        .where(
          (word) =>
      word.isNotEmpty,
    )
        .toList();

    final initials =
    words.isEmpty
        ? 'M'
        : words
        .take(2)
        .map(
          (word) =>
          word[0]
              .toUpperCase(),
    )
        .join();

    return Center(
      child: Text(
        initials,
        style:
        const TextStyle(
          color:
          Color(0xFF98A2B3),
          fontSize: 24,
          fontWeight:
          FontWeight.w900,
          fontFamily: 'Oswald',
          letterSpacing: 1.2,
        ),
      ),
    );
  }
}


Size _brandVisualSize(String brandName) {
  final key = _canonicalBrandKey(brandName);

  // Logos compactos / casi cuadrados.
  // Se les permite un poco más de alto para que no queden demasiado pequeños.
  if (key == 'mcipro' ||
      key == 'aiscan' ||
      key == 'yale' ||
      key == 'wisim' ||
      key == 'security360' ||
      key == 'unv') {
    return const Size(0.86, 0.82);
  }

  // Logos muy horizontales.
  // Algo menos de altura evita que visualmente ocupen demasiado botón.
  if (key == 'teletek' ||
      key == 'dmtech' ||
      key == 'paradox' ||
      key == 'mobotix' ||
      key == 'visonic' ||
      key == 'zkteco' ||
      key == 'hiwatch') {
    return const Size(0.86, 0.70);
  }

  // Tamaño estándar para el resto.
  return const Size(0.84, 0.76);
}

int _parseInt(dynamic value) {
  if (value is int) {
    return value;
  }

  if (value is num) {
    return value.toInt();
  }

  return int.tryParse(
    value?.toString() ?? '',
  ) ??
      0;
}

String _brandKey(String value) {
  return value
      .toLowerCase()
      .trim()
      .replaceAll('á', 'a')
      .replaceAll('à', 'a')
      .replaceAll('ä', 'a')
      .replaceAll('â', 'a')
      .replaceAll('é', 'e')
      .replaceAll('è', 'e')
      .replaceAll('ë', 'e')
      .replaceAll('ê', 'e')
      .replaceAll('í', 'i')
      .replaceAll('ì', 'i')
      .replaceAll('ï', 'i')
      .replaceAll('î', 'i')
      .replaceAll('ó', 'o')
      .replaceAll('ò', 'o')
      .replaceAll('ö', 'o')
      .replaceAll('ô', 'o')
      .replaceAll('ú', 'u')
      .replaceAll('ù', 'u')
      .replaceAll('ü', 'u')
      .replaceAll('û', 'u')
      .replaceAll('ñ', 'n')
      .replaceAll(
    RegExp(r'[^a-z0-9]+'),
    '',
  );
}

String _canonicalBrandKey(
    String value,
    ) {
  final key =
  _brandKey(value);

  // Hikvision y HiWatch son familias distintas en MundiCam.
  // Si WooCommerce/API devuelve variantes como "HiWatch by Hikvision" o
  // "Hikvision HiWatch", deben usar siempre el asset HIWATCH.png y NO
  // canonicalizarse como Hikvision normal.
  if (key == 'hiwatch' ||
      key == 'hiwatchseries' ||
      key == 'hiwatchbyhikvision' ||
      key == 'hikvisionhiwatch' ||
      key == 'hikvisionhiwatchseries' ||
      key.contains('hiwatch')) {
    return 'hiwatch';
  }

  if (key == 'hickvision') {
    return 'hikvision';
  }

  if (key == 'ajaxsystem') {
    return 'ajax';
  }

  if (key == 'tplink' || key == 'tplinksystems') {
    return 'tplink';
  }

  if (key == 'dmtechsecurity' || key == 'dmtech') {
    return 'dmtech';
  }

  if (key == 'century' || key == 'centuryc') {
    return 'century';
  }

  if (key == 'visionic') {
    return 'visonic';
  }

  // UNV / Uniview: unificamos cualquier variante del nombre que pueda
  // devolver WooCommerce/API para que siempre use el asset local nuevo.
  if (key == 'unv' ||
      key.startsWith('unv') ||
      key.startsWith('uniview')) {
    return 'unv';
  }

  if (key == 'secury360') {
    return 'security360';
  }

  if (key == 'zkteko') {
    return 'zkteco';
  }

  if (key == 'mci') {
    return 'mci';
  }

  if (key == 'mcipro') {
    return 'mcipro';
  }

  if (key ==
      'evolveextended' ||
      key == 'evolve' ||
      key == 'evolvextender' ||
      key == 'evolvextendermobilesecuritybox') {
    return 'evolveextended';
  }

  if (key == 'assaabloy' ||
      key ==
          'tesaassaabloy') {
    return 'tesaassaabloy';
  }

  return key;
}

int _brandPriority(
    String name,
    ) {
  final key =
  _canonicalBrandKey(name);

  if (key.isEmpty) {
    return 1000;
  }

  // Orden comercial solicitado para Inicio.
  // Las demás marcas mantienen el orden de la API/web.
  const priorityGroups =
  <List<String>>[
    ['ajax'],
    ['dahua'],
    [
      'hikvision',
      'hickvision'
    ],
    [
      'security360',
      'secury360'
    ],
    ['tplink'],
    [
      'zkteco',
      'zkteko'
    ],
    ['anviz'],
    ['teletek'],
    ['paradox'],
    ['powersafe'],
    [
      'evolveextended',
      'evolve'
    ],
    ['mcipro'],
    ['mci'],
  ];

  for (var index = 0;
  index <
      priorityGroups.length;
  index++) {
    final aliases =
    priorityGroups[index];

    if (aliases.any(
          (alias) => key == alias,
    )) {
      return index;
    }
  }

  return 1000;
}

String? _brandAssetPath(
    String name,
    Map<String, String>
    discoveredAssets,
    ) {
  final rawKey = _brandKey(name);

  // UNV: usar primero el asset REAL descubierto en el AssetManifest.
  // El paquete consolidado actual usa UNV.png.
  if (rawKey == 'unv' ||
      rawKey.startsWith('unv') ||
      rawKey.startsWith('uniview')) {
    final discoveredUnv = discoveredAssets['unv'];
    if (discoveredUnv != null && discoveredUnv.isNotEmpty) {
      return discoveredUnv;
    }
    return 'assets/brands/UNV.png';
  }

  // HiWatch: es una marca/familia distinta de Hikvision normal.
  // Evitamos que una imagen de WordPress de Hikvision normal pise el asset
  // local correcto de HiWatch.
  if (rawKey.contains('hiwatch')) {
    final discoveredHiWatch = discoveredAssets['hiwatch'];
    if (discoveredHiWatch != null && discoveredHiWatch.isNotEmpty) {
      return discoveredHiWatch;
    }
    return 'assets/brands/HIWATCH.png';
  }

  // VAELSYS: misma protección. Usamos la ruta real descubierta para evitar
  // problemas de mayúsculas/minúsculas o sustituciones de la imagen.
  if (rawKey == 'vaelsys') {
    final discoveredVaelsys = discoveredAssets['vaelsys'];
    if (discoveredVaelsys != null && discoveredVaelsys.isNotEmpty) {
      return discoveredVaelsys;
    }
    return 'assets/brands/vaelsys.png';
  }

  final canonical =
  _canonicalBrandKey(name);

  final discovered =
  discoveredAssets[
  canonical];

  if (discovered != null &&
      discovered.isNotEmpty) {
    return discovered;
  }

  final key =
  _brandKey(name);

  const exact =
  <String, String>{
    'ajax': 'assets/brands/Ajax_system.png',
    'anviz': 'assets/brands/Anviz.png',
    'assaabloy': 'assets/brands/Tesa-assa-abloy.webp',
    'tesaassaabloy': 'assets/brands/Tesa-assa-abloy.webp',
    'century': 'assets/brands/CENTURY.png',
    'dahua': 'assets/brands/Dahua.png',
    'dji': 'assets/brands/DJI.png',
    'dmtech': 'assets/brands/DMTECH.png',
    'evolve': 'assets/brands/Evolve.png',
    'evolveextended': 'assets/brands/Evolve.png',
    'evolvextender': 'assets/brands/Evolve.png',
    'ezviz': 'assets/brands/Ezviz.png',
    'hikvision': 'assets/brands/HIKVISION.png',
    'hickvision': 'assets/brands/HIKVISION.png',
    'hiwatch': 'assets/brands/HIWATCH.png',
    'hiwatchseries': 'assets/brands/HIWATCH.png',
    'hiwatchbyhikvision': 'assets/brands/HIWATCH.png',
    'hikvisionhiwatch': 'assets/brands/HIWATCH.png',
    'hikvisionhiwatchseries': 'assets/brands/HIWATCH.png',
    'mci': 'assets/brands/MCI.png',
    'mcipro': 'assets/brands/MCI_pro.png',
    'mobotix': 'assets/brands/MOBOTIX.png',
    'optex': 'assets/brands/optex.png',
    'paradox': 'assets/brands/Paradox.png',
    'powersafe': 'assets/brands/POWER-SAFE.png',
    'satel': 'assets/brands/Satel.png',
    'secury360': 'assets/brands/SECURITY360.png',
    'security360': 'assets/brands/SECURITY360.png',
    'teletek': 'assets/brands/TELETEK.png',
    'tplink': 'assets/brands/TPLINK.png',
    'trikdis': 'assets/brands/trikdis.png',
    'yale': 'assets/brands/Yale.png',
    'zkteco': 'assets/brands/Zkteco.png',
    'zkteko': 'assets/brands/Zkteco.png',
    'aiscan': 'assets/brands/AISCAN.png',
    'amc': 'assets/brands/AMC.png',
    'bewave': 'assets/brands/BEWAVE.png',
    'byfog': 'assets/brands/BYFOG.png',
    'defendertech': 'assets/brands/defendertech.png',
    'hectronica': 'assets/brands/HECTRONICA.png',
    'hysoon': 'assets/brands/HYSOON.png',
    'imou': 'assets/brands/IMOU.png',
    'ipcom': 'assets/brands/IPCOM.png',
    'jadebird': 'assets/brands/Jade-bird.webp',
    'ksenia': 'assets/brands/Ksenia.png',
    'llenari': 'assets/brands/LLenari.png',
    'pyronix': 'assets/brands/pyronix.png',
    'rbtec': 'assets/brands/rbtec.png',
    'seagate': 'assets/brands/seagate.png',
    'tenda': 'assets/brands/Tenda.png',
    'toa': 'assets/brands/TOA.png',
    'tvt': 'assets/brands/TVT.png',
    'ubiquiti': 'assets/brands/Ubiquiti.png',
    'uniarch': 'assets/brands/Uniarch.png',
    'unv': 'assets/brands/UNV.png',
    'urfog': 'assets/brands/Ur-Fog.png',
    'vaelsys': 'assets/brands/vaelsys.png',
    'videofied': 'assets/brands/videofied.png',
    'visionaprotect': 'assets/brands/VISIONA_PROTECT.png',
    'visonic': 'assets/brands/Visionic.png',
    'westerndigital': 'assets/brands/western-digital.png',
    'wisim': 'assets/brands/WISIM.png',
    'zte': 'assets/brands/zte.png',
  };

  if (exact.containsKey(key)) {
    return exact[key];
  }

  for (final entry
  in exact.entries) {
    if (key.contains(
      entry.key,
    ) ||
        entry.key.contains(
          key,
        )) {
      return entry.value;
    }
  }

  return null;
}