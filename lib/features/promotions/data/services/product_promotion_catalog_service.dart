import 'package:dio/dio.dart';
import 'package:mundicam/core/network/api_service.dart';
import 'package:mundicam/features/catalog/data/models/producto.dart';

/// Listado nativo de una etiqueta PROMO de WooCommerce.
/// Solo se resuelve el ID de la etiqueta por REST público. Los PRODUCTOS,
/// sus precios y disponibilidad vienen del PHP comercial autenticado.
class ProductPromotionBatch {
  final List<Product> products;
  final int currentPage;
  final int totalPages;

  const ProductPromotionBatch({
    required this.products,
    required this.currentPage,
    required this.totalPages,
  });
}

class ProductPromotionCatalogService {
  static const int pageSize = 10;
  final ApiService _appApi = ApiService();
  final Dio _publicApi = Dio(
    BaseOptions(
      baseUrl: 'https://www.mundicam.com/wp-json',
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 18),
      headers: const <String, String>{'Accept': 'application/json'},
    ),
  );
  final Map<String, int> _tagIds = <String, int>{};

  void dispose() => _publicApi.close();

  Future<int> _tagIdFor(String slug) async {
    if (_tagIds.containsKey(slug)) return _tagIds[slug]!;
    final response = await _publicApi.get<List<dynamic>>(
      '/wp/v2/product_tag',
      queryParameters: <String, dynamic>{'slug': slug, '_fields': 'id,slug'},
    );
    var result = 0;
    for (final item in response.data ?? const <dynamic>[]) {
      if (item is! Map || item['slug']?.toString() != slug) continue;
      final id = item['id'];
      if (id is int && id > 0) {
        result = id;
        break;
      }
    }
    _tagIds[slug] = result;
    return result;
  }

  Future<ProductPromotionBatch> fetchPage({
    required String slug,
    required int page,
  }) async {
    if (!RegExp(r'^promo-[a-z0-9-]+$').hasMatch(slug) || page < 1) {
      throw ArgumentError('Etiqueta promocional no válida.');
    }
    if (!await _appApi.hasStoredAppSession()) {
      throw StateError('Inicia sesión para consultar los productos de la promoción.');
    }
    final identity = _appApi.catalogCacheIdentity;
    final tagId = await _tagIdFor(slug);
    if (tagId <= 0) {
      return ProductPromotionBatch(
        products: const <Product>[], currentPage: page, totalPages: 1,
      );
    }

    // /products del PHP 1.9.62 ya acepta attribute_terms para taxonomías
    // registradas, incluida product_tag. La consulta y paginación son B2B:
    // no se utilizan precios, stock ni fichas de la API pública de WooCommerce.
    final result = await _appApi.getProductosCatalogoFiltrado(
      page: page,
      perPage: pageSize,
      // Orden global por precio B2B efectivo en el PHP antes de paginar.
      // No ordenar la pagina en Flutter: rompería Cargar más productos.
      orderBy: 'price_asc',
      attributeTermIds: <String, int>{'product_tag': tagId},
    );
    if (identity != _appApi.catalogCacheIdentity) {
      throw StateError('La sesión ha cambiado. Vuelve a abrir la promoción.');
    }
    return ProductPromotionBatch(
      products: result.products,
      currentPage: result.currentPage,
      totalPages: result.totalPages,
    );
  }
}
