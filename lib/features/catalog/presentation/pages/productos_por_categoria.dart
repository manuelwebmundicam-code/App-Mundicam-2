// ARCHIVO: lib/features/catalog/presentation/pages/productos_por_categoria.dart
// Sustituye el archivo completo por este contenido.

import 'package:mundicam/core/cache/category_first_page_preloader.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:mundicam/core/cache/image_cache_service.dart';
import 'package:mundicam/core/cache/product_cache_service.dart';
import 'package:mundicam/core/firebase/firebase_service.dart';
import 'package:mundicam/core/network/api_service.dart';
import 'package:mundicam/features/cart/presentation/providers/cart_provider.dart';
import 'package:mundicam/features/catalog/data/models/category_model.dart';
import 'package:mundicam/features/catalog/data/models/producto.dart';
import 'package:mundicam/features/quotes/data/models/local_quote_model.dart';
import 'package:mundicam/features/quotes/presentation/providers/local_quote_provider.dart';
import 'package:mundicam/features/quotes/presentation/widgets/quote_selection_dialog.dart';
import 'package:mundicam/features/catalog/presentation/pages/producto_detalles_page.dart';
import 'package:mundicam/features/catalog/presentation/pages/busqueda_resultados_page.dart';
import 'package:mundicam/features/catalog/presentation/providers/category_provider.dart';
import 'package:mundicam/features/catalog/presentation/providers/filter_provider.dart';
import 'package:mundicam/features/catalog/presentation/providers/products_paginated_provider.dart';
import 'package:mundicam/features/catalog/presentation/widgets/filtro_selector.dart';
import 'package:mundicam/shared/theme/app_theme.dart';

final _canViewStockDetailsProvider = FutureProvider<bool>((ref) async {
  try {
    // La sesión de negocio válida es WordPress/MundiCam App API.
    // No dependemos de Firebase para decidir permisos de stock.
    final canViewFromAppSession = await ApiService()
        .currentSessionCanViewStockDetails();
    if (canViewFromAppSession) return true;

    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return false;

    final wordpressId = await _resolveWordPressIdForCurrentUser(user);
    if (wordpressId == null || wordpressId <= 0) {
      return false;
    }

    return await ApiService().canCustomerViewStockDetails(wordpressId);
  } catch (e) {
    if (kDebugMode) {
      debugPrint('Error resolviendo permiso de stock interno: $e');
    }
    return false;
  }
});

Future<int?> _resolveWordPressIdForCurrentUser(User user) async {
  final firestore = FirebaseFirestore.instance;

  try {
    final doc = await firestore.collection('users').doc(user.uid).get();
    final fromDoc = _wordPressIdFromUserData(doc.data());
    if (fromDoc != null && fromDoc > 0) {
      return fromDoc;
    }
  } catch (e) {
    if (kDebugMode) {
      debugPrint('No se pudo leer users/${user.uid}: $e');
    }
  }

  final email = user.email?.trim().toLowerCase();
  if (email != null && email.isNotEmpty) {
    try {
      final query = await firestore
          .collection('users')
          .where('email', isEqualTo: email)
          .limit(1)
          .get();

      if (query.docs.isNotEmpty) {
        final fromEmailDoc = _wordPressIdFromUserData(query.docs.first.data());
        if (fromEmailDoc != null && fromEmailDoc > 0) {
          return fromEmailDoc;
        }
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('No se pudo buscar usuario por email para stock: $e');
      }
    }
  }

  return _wordPressIdFromDynamic(user.uid);
}

int? _wordPressIdFromUserData(Map<String, dynamic>? data) {
  if (data == null || data.isEmpty) return null;

  const keys = <String>[
    'wordpress_id',
    'wordpressId',
    'woocommerce_id',
    'woocommerceId',
    'customer_id',
    'customerId',
    'wp_user_id',
    'wpUserId',
    'woo_customer_id',
    'wooCustomerId',
    'uid',
  ];

  for (final key in keys) {
    final id = _wordPressIdFromDynamic(data[key]);
    if (id != null && id > 0) return id;
  }

  return null;
}

int? _wordPressIdFromDynamic(dynamic value) {
  if (value == null) return null;

  if (value is int && value > 0) return value;
  if (value is num && value > 0) return value.toInt();

  final raw = value.toString().trim();
  if (raw.isEmpty) return null;

  final direct = int.tryParse(raw);
  if (direct != null && direct > 0) return direct;

  final match = RegExp(r'wp[_-]?(\d+)', caseSensitive: false).firstMatch(raw);
  if (match != null) {
    final parsed = int.tryParse(match.group(1) ?? '');
    if (parsed != null && parsed > 0) return parsed;
  }

  return null;
}

class ProductosPorCategoriaScreen extends ConsumerStatefulWidget {
  final int categoryId;
  final String categoryName;
  final String? initialSearch;
  final int? initialBrandId;
  final String? initialBrandName;
  final String? initialBrandTaxonomy;
  final VoidCallback? onGoCart;
  final VoidCallback? onGoQuotes;

  const ProductosPorCategoriaScreen({
    super.key,
    required this.categoryId,
    required this.categoryName,
    this.initialSearch,
    this.initialBrandId,
    this.initialBrandName,
    this.initialBrandTaxonomy,
    this.onGoCart,
    this.onGoQuotes,
  });

  @override
  ConsumerState<ProductosPorCategoriaScreen> createState() =>
      _ProductosPorCategoriaScreenState();
}

class _ProductosPorCategoriaScreenState
    extends ConsumerState<ProductosPorCategoriaScreen> {
  static const Duration _suggestionsCacheTtl = Duration(minutes: 3);

  // Se evita competir con la carga comercial de categorías por defecto.
  // Las sugerencias al escribir siguen intactas; reversible con dart-define.
  static const bool _categorySearchPrewarmEnabled = bool.fromEnvironment(
    'MUNDICAM_CATEGORY_SEARCH_PREWARM_ENABLED',
    defaultValue: false,
  );
  // Release candidate: concurrent catalog filters instead of waiting for products
  // sequence. The B2B price engine stays in PHP; no change to commercial prices.
  static const bool _qaParallelFilters = bool.fromEnvironment(
    'MUNDICAM_EAGER_CATEGORY_FILTERS',
    defaultValue: true,
  );
  static int? _lastOpenedCategoryId;
  static bool _preserveFiltersForNextCategoryOpen = false;

  final FirebaseService _firebase = FirebaseService();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  Timer? _scrollTimer;
  Timer? _searchDebounce;
  Timer? _suggestionsDebounce;
  bool _isLoadingMore = false;
  bool _isLoadingSuggestions = false;
  bool _showScrollTopButton = false;
  int _suggestionsToken = 0;
  List<_CatalogSearchSuggestion> _searchSuggestions = [];
  String _lastSuccessfulSuggestionsQuery = '';
  late Future<List<CategoryModel>> _subcategoriesFuture;
  bool _subcategoriesRequested = false;
  bool _subcategoriesExpanded = false;
  // Durante la primera entrada cargamos productos antes de pedir filtros a PHP.
  bool _categoryFiltersEnabled = false;
  late int _activeCatalogCategoryId;
  late String _activeCatalogCategoryName;

  bool get _isBrandContext =>
      (widget.initialBrandId ?? 0) > 0 ||
      (widget.initialBrandName ?? '').trim().isNotEmpty;

  int? get _brandContextId =>
      (widget.initialBrandId ?? 0) > 0 ? widget.initialBrandId : null;

  String get _brandContextName => (widget.initialBrandName ?? '').trim();

  String get _brandContextTaxonomy =>
      (widget.initialBrandTaxonomy ?? '').trim();

  void _restoreBrandContext() {
    if (!_isBrandContext) return;
    ref
        .read(productFilterProvider.notifier)
        .setBrand(name: _brandContextName, id: _brandContextId ?? 0);
  }

  // v1.9.93: al salir de una hoja de productos abierta desde MARCAS no dejamos
  // búsquedas, ordenaciones ni atributos arrastrados para la siguiente rama.
  // Se ejecuta por acción de volver (no en dispose/build), por lo que es seguro
  // con Riverpod.
  void _clearBrandFiltersBeforeBack() {
    if (!_isBrandContext) return;

    _hideSearchSuggestions();
    _searchDebounce?.cancel();
    _suggestionsDebounce?.cancel();
    FocusScope.of(context).unfocus();
    _searchController.clear();
    _preserveFiltersForNextCategoryOpen = false;
    ref.read(productFilterProvider.notifier).reset();
  }

  void _handleBack() {
    _clearBrandFiltersBeforeBack();
    Navigator.of(context).pop();
  }

  @override
  void initState() {
    super.initState();
    CategoryFirstPagePreloader.beginForegroundCatalogView();
    _activeCatalogCategoryId = widget.categoryId;
    _activeCatalogCategoryName = widget.categoryName;
    // No competir con la primera página de productos y filtros B2B:
    // el panel de Subcategorías está cerrado en el primer frame.
    _subcategoriesFuture = Future<List<CategoryModel>>.value(
      const <CategoryModel>[],
    );

    final previousCategoryId = _lastOpenedCategoryId;
    final preserveFilters = _preserveFiltersForNextCategoryOpen;
    _lastOpenedCategoryId = widget.categoryId;
    _preserveFiltersForNextCategoryOpen = false;

    final currentFilters = ref.read(productFilterProvider);
    final initialSearch = widget.initialSearch?.trim() ?? '';
    final hasInitialSearch = initialSearch.isNotEmpty;

    if (_isBrandContext) {
      _searchController.text = initialSearch;

      final brandAlreadyPrepared =
          currentFilters.brandId == _brandContextId &&
          currentFilters.brand.trim().toLowerCase() ==
              _brandContextName.toLowerCase();

      // v1.9.92: no modificamos un provider durante initState. La pantalla
      // Marcas -> Categorías ya fija la marca antes del Navigator.push().
      // Este post-frame queda como fallback para rutas antiguas/deep links.
      if (!brandAlreadyPrepared ||
          currentFilters.search.trim() != initialSearch ||
          currentFilters.orderBy.isNotEmpty ||
          currentFilters.attributeTermIds.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;

          ref.read(productFilterProvider.notifier).reset();
          _restoreBrandContext();
          if (!mundicamQaNoDefaultSort) {
            ref.read(productFilterProvider.notifier).setOrderBy('price_asc');
          }
          if (hasInitialSearch) {
            ref
                .read(productFilterProvider.notifier)
                .update(search: initialSearch);
          }
          _reloadCurrentCategory(scrollTop: true);
          _prewarmCategorySearchCache();
        });
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;

          // Aunque el filtro de marca ya venga preparado desde Marcas ->
          // Categorías, el provider está cacheado por categoryId y puede contener
          // la última marca que abrió esa misma categoría. Vaciamos el estado y
          // recargamos SIEMPRE con la marca actual para impedir cruces Dahua /
          // Hikvision / HiWatch / cualquier otra marca.
          if (!mundicamQaNoDefaultSort) {
            ref.read(productFilterProvider.notifier).setOrderBy('price_asc');
          }
          _reloadCurrentCategory(scrollTop: false);
          _prewarmCategorySearchCache();
        });
      }
    } else {
      final shouldClearFiltersFromOtherCategory =
          !preserveFilters &&
          currentFilters.hasActiveFilters &&
          !hasInitialSearch &&
          (previousCategoryId == null ||
              previousCategoryId != widget.categoryId);

      _searchController.text = hasInitialSearch
          ? initialSearch
          : currentFilters.search;

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;

        if (hasInitialSearch) {
          ref
              .read(productFilterProvider.notifier)
              .update(
                search: initialSearch,
                orderBy: mundicamQaNoDefaultSort ? '' : 'price_asc',
                brand: '',
                brandId: null,
                attributeTermIds: const <String, int>{},
                attributeLabels: const <String, String>{},
                attributeGroupLabels: const <String, String>{},
              );
          _reloadCurrentCategory(scrollTop: true);
        } else if (shouldClearFiltersFromOtherCategory) {
          _searchController.clear();
          // Si ya está en el orden por defecto, ref.listen no detecta cambio:
          // recargamos explícitamente para evitar datos de otra marca previa.
          final alreadyDefault =
              currentFilters == MundiFilters(orderBy: mundicamQaNoDefaultSort ? '' : 'price_asc');
          ref.read(productFilterProvider.notifier).resetForCatalogCategory();
          if (alreadyDefault) _reloadCurrentCategory(scrollTop: true);
        } else if (!mundicamQaNoDefaultSort && currentFilters.orderBy.trim().isEmpty) {
          // El cambio de orden activa ref.listen; no recargar dos veces.
          if (!mundicamQaNoDefaultSort) {
            ref.read(productFilterProvider.notifier).setOrderBy('price_asc');
          }
        }

        _prewarmCategorySearchCache();
      });
    }

    // The initial category may have reset its brand/order in the earlier
    // post-frame callback. Start filters only AFTER that context is stable.
    if (_qaParallelFilters) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _categoryFiltersEnabled) return;
        setState(() => _categoryFiltersEnabled = true);
        debugPrint('MUNDICAM_PARALLEL_FILTERS_STARTED '
            'category=$_activeCatalogCategoryId');
      });
    }

    _scrollController.addListener(_onScrollThrottled);
  }

  @override
  void dispose() {
    CategoryFirstPagePreloader.endForegroundCatalogView();
    _scrollTimer?.cancel();
    _searchDebounce?.cancel();
    _suggestionsDebounce?.cancel();
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onScrollThrottled() {
    if (_scrollTimer?.isActive ?? false) return;
    _scrollTimer = Timer(const Duration(milliseconds: 100), () {
      if (!_scrollController.hasClients) return;

      final currentOffset = _scrollController.position.pixels;
      final shouldShowScrollTopButton = currentOffset > 650;

      if (shouldShowScrollTopButton != _showScrollTopButton && mounted) {
        setState(() {
          _showScrollTopButton = shouldShowScrollTopButton;
        });
      }

      if (currentOffset >= _scrollController.position.maxScrollExtent - 300) {
        final notifier = ref.read(
          productsPaginatedProvider(_activeCatalogCategoryId).notifier,
        );
        if (!notifier.isLoading && notifier.hasMore && !_isLoadingMore) {
          _isLoadingMore = true;
          notifier.loadNextPage().then((_) {
            _isLoadingMore = false;
          });
        }
      }
    });
  }

  Future<void> _scrollToTop() async {
    await Future<void>.delayed(const Duration(milliseconds: 60));
    if (!_scrollController.hasClients) return;

    if (_showScrollTopButton && mounted) {
      setState(() {
        _showScrollTopButton = false;
      });
    }

    await _scrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
    );
  }

  List<String> _prewarmTermsForCategory(String categoryName) {
    final compact = _compactForSearch(categoryName);

    if (compact.contains('complement') ||
        compact.contains('accesorio') ||
        compact.contains('energia')) {
      return const ['rj45', 'cat6', 'pila', 'fuente'];
    }

    if (compact.contains('video') ||
        compact.contains('cctv') ||
        compact.contains('camara') ||
        compact.contains('iphd')) {
      return const ['domo', 'bullet', 'nvr', 'dahua'];
    }

    if (compact.contains('incendio')) {
      return const ['detector', 'sirena', 'central'];
    }

    if (compact.contains('intrusion') || compact.contains('alarma')) {
      return const ['ajax', 'sensor', 'mando'];
    }

    if (compact.contains('network') ||
        compact.contains('red') ||
        compact.contains('wifi')) {
      return const ['switch', 'poe', 'router'];
    }

    return const [];
  }

  void _prewarmCategorySearchCache() {
    if (!_categorySearchPrewarmEnabled) return;
    final terms = _prewarmTermsForCategory(widget.categoryName);
    if (terms.isEmpty) return;

    final cache = ProductCacheService();
    final prewarmKey =
        'prewarm|cat:${widget.categoryId}|${widget.categoryName.toLowerCase().trim()}';
    if (!cache.shouldPrewarm(prewarmKey)) return;
    cache.markPrewarmRun(prewarmKey);

    Future<void>.delayed(const Duration(milliseconds: 850), () async {
      if (!mounted) return;

      for (final term in terms.take(3)) {
        try {
          await ApiService()
              .getProductosCatalogoFiltrado(
                categoryId: widget.categoryId,
                search: term,
                page: 1,
                perPage: 12,
                orderBy: 'date',
              )
              .timeout(const Duration(milliseconds: 1500));
        } catch (_) {
          // Precarga silenciosa: nunca debe afectar al usuario.
        }
      }
    });
  }

  void _reloadCurrentCategory({bool scrollTop = true}) {
    _isLoadingMore = false;

    final notifier = ref.read(
      productsPaginatedProvider(_activeCatalogCategoryId).notifier,
    );

    // Un cambio de filtros no equivale a pulsar «Actualizar». La clave de
    // caché ya distingue cuenta B2B, categoría, marca, búsqueda, orden y
    // atributos. Reutilizar la página reciente evita repetir WooCommerce
    // al volver de VIDEO IP HD a CCTV/COMPLEMENTOS y entre subcategorías.
    // restartPending evita que el request anterior bloquee el contexto nuevo.
    notifier.showReloadingState();
    unawaited(notifier.loadFirstPage(restartPending: true));

    if (scrollTop) {
      unawaited(_scrollToTop());
    }
  }

  void _onFiltersChanged(MundiFilters next) {
    _searchDebounce?.cancel();

    final nextSearch = next.search.trim();
    if (_searchController.text.trim() != nextSearch) {
      _searchController.text = next.search;
      _searchController.selection = TextSelection.fromPosition(
        TextPosition(offset: _searchController.text.length),
      );
    }

    _reloadCurrentCategory();
  }

  void _onSearchChanged(String value) {
    // El texto escrito solo alimenta el autocompletado.
    // No aplicamos búsqueda al listado hasta que el usuario confirme
    // con Enter/lupa o pulse una sugerencia. Así la categoría actual
    // no desaparece mientras se escribe una búsqueda fuera de contexto.
    _searchDebounce?.cancel();
    setState(() {});
    _scheduleSearchSuggestions(value);
  }

  void _scheduleSearchSuggestions(String value) {
    _suggestionsDebounce?.cancel();

    final clean = value.trim().replaceAll(RegExp(r'\s+'), ' ');

    // En categorías hacemos el mismo comportamiento que en Home:
    // solo desplegamos predictivo cuando el usuario escribe un SKU.
    // Búsquedas genéricas como domo/turret se ejecutan al confirmar o con filtros,
    // pero no abren una tarjeta abstracta de sugerencias.
    if (clean.length < 2 || !_looksLikeSku(clean)) {
      _suggestionsToken++;
      if (_searchSuggestions.isNotEmpty || _isLoadingSuggestions) {
        setState(() {
          _searchSuggestions = [];
          _isLoadingSuggestions = false;
        });
      }
      return;
    }

    setState(() {
      // No vaciamos el resultado anterior mientras se consulta una extensión de
      // la misma referencia. Así no hay parpadeo ni desaparecen productos válidos
      // si el backend deja de resolver los últimos caracteres escritos.
      if (!_isExtensionOfSuccessfulSuggestionsQuery(clean)) {
        _searchSuggestions = [];
      }
      _isLoadingSuggestions = true;
    });

    _suggestionsDebounce = Timer(const Duration(milliseconds: 180), () async {
      final token = ++_suggestionsToken;
      if (!mounted) return;

      try {
        final suggestions = await _buildSkuProductSuggestions(
          clean,
        ).timeout(const Duration(seconds: 8));

        if (!mounted || token != _suggestionsToken) return;
        setState(() {
          final keepPrevious =
              suggestions.isEmpty &&
              _searchSuggestions.isNotEmpty &&
              _isExtensionOfSuccessfulSuggestionsQuery(clean);
          if (!keepPrevious) {
            _searchSuggestions = suggestions;
            if (suggestions.isNotEmpty) {
              _lastSuccessfulSuggestionsQuery = clean;
            }
          }
          _isLoadingSuggestions = false;
        });
      } catch (_) {
        if (!mounted || token != _suggestionsToken) return;
        setState(() {
          if (!_isExtensionOfSuccessfulSuggestionsQuery(clean)) {
            _searchSuggestions = [];
          }
          _isLoadingSuggestions = false;
        });
      }
    });
  }

  bool _isExtensionOfSuccessfulSuggestionsQuery(String query) {
    final previous = _compactForSearch(_lastSuccessfulSuggestionsQuery);
    final current = _compactForSearch(query);
    if (previous.isEmpty || current.isEmpty) return false;
    return current.length >= previous.length && current.startsWith(previous);
  }

  void _hideSearchSuggestions() {
    _suggestionsDebounce?.cancel();
    _suggestionsToken++;
    if (_searchSuggestions.isEmpty && !_isLoadingSuggestions) return;
    setState(() {
      _searchSuggestions = [];
      _lastSuccessfulSuggestionsQuery = '';
      _isLoadingSuggestions = false;
    });
  }

  String _suggestionsCacheKey(String query) {
    final filters = ref.read(productFilterProvider);
    final effectiveBrandId = _isBrandContext
        ? (_brandContextId ?? 0)
        : (filters.brandId ?? 0);
    final effectiveBrandName = _isBrandContext
        ? _brandContextName
        : filters.brand.trim();

    return 'search_suggestions|cat:${_activeCatalogCategoryId}|name:${_activeCatalogCategoryName.toLowerCase().trim()}|brandId:$effectiveBrandId|brand:${effectiveBrandName.toLowerCase().trim()}|q:${query.toLowerCase().trim()}';
  }

  List<_CatalogSearchSuggestion>? _readSuggestionsCache(String key) {
    return ProductCacheService().getMemory<List<_CatalogSearchSuggestion>>(key);
  }

  void _writeSuggestionsCache(
    String key,
    List<_CatalogSearchSuggestion> suggestions,
  ) {
    ProductCacheService().cacheMemory<List<_CatalogSearchSuggestion>>(
      key,
      suggestions,
      ttl: _suggestionsCacheTtl,
    );
  }

  Future<List<_CatalogSearchSuggestion>> _buildSkuProductSuggestions(
    String rawQuery,
  ) async {
    final cleanQuery = rawQuery.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (!_looksLikeSku(cleanQuery)) return [];

    final byId = <int, Product>{};
    final api = ApiService();

    void addAll(Iterable<Product> products) {
      for (final product in products) {
        if (product.id <= 0) continue;
        byId[product.id] = product;
      }
    }

    try {
      addAll(
        await api
            .buscarProductosPredictivo(cleanQuery, limit: 12)
            .timeout(const Duration(seconds: 6)),
      );
    } catch (_) {
      // Continuamos con la búsqueda estándar de catálogo.
    }

    if (byId.isEmpty) {
      try {
        addAll(
          await api
              .buscarProductos(cleanQuery)
              .timeout(const Duration(seconds: 6)),
        );
      } catch (_) {
        // Si falla, no mostramos sugerencias genéricas para no confundir.
      }
    }

    final tokens = _meaningfulTokens(cleanQuery);
    final scoredProducts =
        byId.values
            .map(
              (product) => _ScoredProduct(
                product: product,
                score: _scoreSuggestionProduct(
                  product,
                  cleanQuery,
                  tokens,
                  const <String>{},
                  true,
                ),
              ),
            )
            .where((item) => item.score > 0)
            .toList()
          ..sort((a, b) {
            final byScore = b.score.compareTo(a.score);
            if (byScore != 0) return byScore;
            return a.product.name.compareTo(b.product.name);
          });

    return scoredProducts
        .take(5)
        .map(
          (item) => _CatalogSearchSuggestion.product(
            item.product,
            skuLike: true,
            global: item.product.id > 0,
          ),
        )
        .toList();
  }

  Future<List<_CatalogSearchSuggestion>> _buildSmartSuggestions(
    String rawQuery,
  ) async {
    final cleanQuery = rawQuery.trim();
    if (cleanQuery.length < 2) return [];

    final cacheKey = _suggestionsCacheKey(cleanQuery);
    final cachedSuggestions = _readSuggestionsCache(cacheKey);
    if (cachedSuggestions != null) {
      return cachedSuggestions;
    }

    final categoryContext = _activeCatalogCategoryName;
    final queryIntents = _detectSearchIntents(cleanQuery);
    final categoryIntents = _detectSearchIntents(categoryContext);
    final tokens = _meaningfulTokens(cleanQuery);
    final skuLike = _looksLikeSku(cleanQuery);
    final searchTerms = _buildProductSearchTerms(
      cleanQuery: cleanQuery,
      tokens: tokens,
      skuLike: skuLike,
    );

    final localProductsById = <int, Product>{};
    final globalProductsById = <int, Product>{};

    Future<void> addProducts({
      required int? categoryId,
      required Map<int, Product> target,
      required int perPage,
    }) async {
      final timeout = queryIntents.contains('accessory')
          ? const Duration(milliseconds: 900)
          : const Duration(milliseconds: 1400);

      final activeFilters = ref.read(productFilterProvider);
      final lockedBrandId = _isBrandContext
          ? _brandContextId
          : activeFilters.brandId;
      final lockedBrandName = _isBrandContext
          ? _brandContextName
          : activeFilters.brand.trim();
      final hasLockedBrand =
          (lockedBrandId ?? 0) > 0 || lockedBrandName.isNotEmpty;

      for (final term in searchTerms.take(3)) {
        try {
          // Si hay una marca activa (por navegación desde MARCAS o por filtro
          // manual), no usamos buscarProductos(): es global y podría sugerir
          // productos de otra marca. Sin marca activa conservamos el fallback.
          if (categoryId == null && !hasLockedBrand) {
            final products = await ApiService()
                .buscarProductos(term)
                .timeout(const Duration(seconds: 5));
            for (final product in products) {
              target[product.id] = product;
            }
            if (target.length >= perPage) continue;
          }

          final result = await ApiService()
              .getProductosCatalogoFiltrado(
                categoryId: categoryId,
                brandId: lockedBrandId,
                brandName: lockedBrandName.isEmpty ? null : lockedBrandName,
                search: term,
                page: 1,
                perPage: perPage,
                orderBy: 'date',
              )
              .timeout(timeout);
          for (final product in result.products) {
            target[product.id] = product;
          }
        } catch (_) {
          // Las sugerencias no deben bloquear la búsqueda principal.
        }
      }
    }

    await addProducts(
      categoryId: _activeCatalogCategoryId,
      target: localProductsById,
      perPage: 10,
    );

    final localScoredProducts =
        localProductsById.values
            .map(
              (product) => _ScoredProduct(
                product: product,
                score: _scoreSuggestionProduct(
                  product,
                  cleanQuery,
                  tokens,
                  queryIntents,
                  skuLike,
                ),
              ),
            )
            .where((item) => item.score > 0)
            .toList()
          ..sort((a, b) => b.score.compareTo(a.score));

    final shouldSearchGlobal =
        localScoredProducts.length < 3 ||
        _hasClearExternalIntent(
          queryIntents: queryIntents,
          categoryIntents: categoryIntents,
          categoryName: categoryContext,
        );

    if (shouldSearchGlobal) {
      await addProducts(
        categoryId: null,
        target: globalProductsById,
        perPage: 10,
      );

      // Evitamos duplicar productos que ya están dentro de la categoría actual.
      for (final id in localProductsById.keys) {
        globalProductsById.remove(id);
      }
    }

    final globalScoredProducts =
        globalProductsById.values
            .map(
              (product) => _ScoredProduct(
                product: product,
                score:
                    _scoreSuggestionProduct(
                      product,
                      cleanQuery,
                      tokens,
                      queryIntents,
                      skuLike,
                    ) +
                    8,
              ),
            )
            .where((item) => item.score > 0)
            .toList()
          ..sort((a, b) => b.score.compareTo(a.score));

    final redirectTarget = shouldSearchGlobal
        ? await _resolveRedirectCategoryForQuery(cleanQuery, queryIntents)
        : null;

    final suggestionTarget =
        redirectTarget != null && redirectTarget.id != _activeCatalogCategoryId
        ? redirectTarget
        : null;

    final suggestions = <_CatalogSearchSuggestion>[];
    final usedKeys = <String>{};

    void addSuggestion(_CatalogSearchSuggestion suggestion) {
      final key = suggestion.uniqueKey;
      if (usedKeys.contains(key)) return;
      usedKeys.add(key);
      suggestions.add(suggestion);
    }

    final externalAccessorySearch =
        queryIntents.contains('accessory') &&
        suggestionTarget != null &&
        suggestionTarget.id != _activeCatalogCategoryId;

    // Si el usuario está en una familia equivocada y busca un componente
    // (cable, RJ45, pila, fuente...), priorizamos el salto al apartado correcto
    // y las sugerencias de búsqueda. No mostramos productos destacados de la
    // familia actual/global porque suelen ser cámaras, grabadores o monitores
    // cuya ficha menciona RJ45/cable/alimentación, pero no son el componente.
    if (suggestionTarget != null) {
      addSuggestion(
        _CatalogSearchSuggestion.redirect(
          title: 'Buscar “$cleanQuery” en ${suggestionTarget.name}',
          subtitle: 'Parece más relacionado con ${suggestionTarget.name}',
          value: cleanQuery,
          targetCategoryId: suggestionTarget.id,
          targetCategoryName: suggestionTarget.name,
        ),
      );
    }

    if (!externalAccessorySearch) {
      for (final scored in localScoredProducts.take(3)) {
        addSuggestion(
          _CatalogSearchSuggestion.product(scored.product, skuLike: skuLike),
        );
      }

      if (globalScoredProducts.isNotEmpty) {
        for (final scored in globalScoredProducts.take(
          localScoredProducts.isEmpty ? 4 : 2,
        )) {
          addSuggestion(
            _CatalogSearchSuggestion.product(
              scored.product,
              skuLike: skuLike,
              global: true,
            ),
          );
        }
      }
    }

    final brandSuggestions = await _buildBrandSuggestions(cleanQuery);
    for (final brandSuggestion in brandSuggestions.take(3)) {
      addSuggestion(brandSuggestion);
    }

    final suggestionsCategoryName =
        suggestionTarget?.name ?? widget.categoryName;

    for (final text in _technicalCompletionsFor(
      cleanQuery,
      suggestionsCategoryName,
    )) {
      final hasRedirectTarget = suggestionTarget != null;
      final accessoryIntent = queryIntents.contains('accessory');

      // En accesorios/componentes la sugerencia debe acompañar lo que escribe
      // el usuario. Si escribe “cable rj45”, debe poder buscar exactamente eso,
      // no convertirlo en una sugerencia genérica que abra cámaras por accidente.
      final suggestionValue = accessoryIntent
          ? text
          : hasRedirectTarget
          ? cleanQuery
          : text;

      addSuggestion(
        _CatalogSearchSuggestion.query(
          title: text,
          subtitle: 'Buscar en todo el catálogo',
          value: suggestionValue,
          targetCategoryId: suggestionTarget?.id,
          targetCategoryName: suggestionTarget?.name,
        ),
      );
      if (suggestions.length >= 8) break;
    }

    if (suggestions.isEmpty) {
      for (final fallback in _fallbackQuickSuggestions(cleanQuery)) {
        addSuggestion(fallback);
        if (suggestions.length >= 8) break;
      }
    }

    final finalSuggestions = suggestions.take(8).toList();
    _writeSuggestionsCache(cacheKey, finalSuggestions);
    return finalSuggestions;
  }

  List<_CatalogSearchSuggestion> _fallbackQuickSuggestions(String rawQuery) {
    final cleanQuery = rawQuery.trim();
    if (cleanQuery.length < 2) return [];

    final suggestions = <_CatalogSearchSuggestion>[];
    final used = <String>{};

    void addQuery(String title) {
      final cleanTitle = title.trim();
      if (cleanTitle.isEmpty) return;
      final key = cleanTitle.toLowerCase();
      if (used.contains(key)) return;
      used.add(key);
      suggestions.add(
        _CatalogSearchSuggestion.query(
          title: cleanTitle,
          subtitle: 'Buscar en todo el catálogo',
          value: cleanTitle,
        ),
      );
    }

    for (final text in _technicalCompletionsFor(
      cleanQuery,
      widget.categoryName,
    )) {
      addQuery(text);
      if (suggestions.length >= 6) break;
    }

    if (suggestions.isEmpty) {
      addQuery(cleanQuery);
    }

    return suggestions.take(6).toList();
  }

  Future<List<_CatalogSearchSuggestion>> _buildBrandSuggestions(
    String rawQuery,
  ) async {
    final cleanQuery = rawQuery.trim();
    if (cleanQuery.length < 3) return [];

    final normalizedQuery = _compactForSearch(cleanQuery);
    if (normalizedQuery.length < 3) return [];

    try {
      final marcas = await ApiService()
          .getMarcas(hideEmpty: true)
          .timeout(const Duration(seconds: 2));

      final scored = <_ScoredBrand>[];
      final used = <String>{};

      for (final marca in marcas) {
        final idRaw = marca['id'];
        final id = _intFromDynamic(idRaw);
        final name = marca['name']?.toString().trim() ?? '';
        if (id == null || id <= 0 || name.isEmpty) continue;

        final normalizedName = _compactForSearch(name);
        if (normalizedName.length < 3) continue;
        if (used.contains(normalizedName)) continue;

        int score = 0;
        if (normalizedName == normalizedQuery) {
          score = 100;
        } else if (normalizedName.startsWith(normalizedQuery)) {
          score = 80;
        } else if (normalizedName.contains(normalizedQuery)) {
          score = 55;
        }

        if (score <= 0) continue;
        used.add(normalizedName);
        scored.add(_ScoredBrand(id: id, name: name, score: score));
      }

      scored.sort((a, b) => b.score.compareTo(a.score));

      return scored
          .take(4)
          .map(
            (brand) => _CatalogSearchSuggestion.brand(
              brandName: brand.name,
              brandId: brand.id,
              categoryName: widget.categoryName,
            ),
          )
          .toList();
    } catch (_) {
      return [];
    }
  }

  int? _intFromDynamic(dynamic value) {
    if (value is int && value > 0) return value;
    return int.tryParse(value?.toString() ?? '');
  }

  bool _hasClearExternalIntent({
    required Set<String> queryIntents,
    required Set<String> categoryIntents,
    required String categoryName,
  }) {
    if (queryIntents.isEmpty) return false;

    final normalizedCategory = _compactForSearch(categoryName);

    // Si el usuario busca un componente/accesorio desde una familia de producto
    // (por ejemplo VIDEO IP HD), no debe quedarse ahí mostrando cámaras solo
    // porque la ficha mencione RJ45, batería o fuente en la descripción.
    if (queryIntents.contains('accessory')) {
      final isAlreadyAccessoryContext =
          categoryIntents.contains('accessory') ||
          normalizedCategory.contains('complement') ||
          normalizedCategory.contains('accesorio') ||
          normalizedCategory.contains('energia') ||
          normalizedCategory.contains('alimentacion') ||
          normalizedCategory.contains('networking') ||
          normalizedCategory.contains('redes');
      return !isAlreadyAccessoryContext;
    }

    if (categoryIntents.isEmpty) return false;

    // Si el usuario está en Incendio y escribe "bullet 4mp", la intención es vídeo.
    // En ese caso buscamos globalmente y ofrecemos salto a la familia correcta.
    final overlap = queryIntents.intersection(categoryIntents);
    if (overlap.isNotEmpty) return false;

    if (normalizedCategory.contains('video') ||
        normalizedCategory.contains('iphd')) {
      return false;
    }

    return true;
  }

  Future<_SearchRedirectTarget?> _resolveRedirectCategoryForQuery(
    String query,
    Set<String> intents,
  ) async {
    if (intents.isEmpty) return null;

    try {
      final categories = await ref
          .read(categoriesProvider.future)
          .timeout(const Duration(seconds: 4));
      if (categories.isEmpty) return null;

      final ordered = [...categories];
      final queryCompact = _compactForSearch(query);
      final powerAccessory = _isPowerAccessoryQuery(query);
      final connectivityAccessory = _isConnectivityAccessoryQuery(query);

      int scoreCategory(dynamic category) {
        final name = category.name.toString();
        final compact = _compactForSearch(name);
        int score = 0;

        if (intents.contains('accessory')) {
          if (compact.contains('complement') || compact.contains('accesorio'))
            score += 120;
          if (compact.contains('energia') || compact.contains('alimentacion')) {
            score += powerAccessory ? 115 : 55;
          }
          if (compact.contains('networking') ||
              compact.contains('redes') ||
              compact.contains('net')) {
            score += connectivityAccessory ? 110 : 55;
          }
          if (compact.contains('cable') || compact.contains('conector'))
            score += 90;
          if (compact.contains('intrusion') &&
              (queryCompact.contains('pila') ||
                  queryCompact.contains('bateria')))
            score += 45;
          if (compact.contains('video') ||
              compact.contains('iphd') ||
              compact.contains('cctv'))
            score -= 80;
        }

        if (intents.contains('video')) {
          if (compact.contains('videoip') || compact.contains('iphd'))
            score += 100;
          if (compact.contains('cctv') || compact.contains('video'))
            score += 70;
        }
        if (intents.contains('software')) {
          if (compact.contains('videoip') || compact.contains('iphd'))
            score += 90;
          if (compact.contains('software')) score += 80;
        }
        if (intents.contains('incendio')) {
          if (compact.contains('incendio')) score += 100;
        }
        if (intents.contains('intrusion')) {
          if (compact.contains('intrusion') || compact.contains('alarma'))
            score += 100;
        }
        if (intents.contains('networking')) {
          if (compact.contains('networking') ||
              compact.contains('redes') ||
              compact.contains('net'))
            score += 100;
        }

        return score;
      }

      ordered.sort((a, b) => scoreCategory(b).compareTo(scoreCategory(a)));
      if (scoreCategory(ordered.first) <= 0) return null;

      final id = ordered.first.id;
      final name = ordered.first.name.toString();
      if (id <= 0 || name.trim().isEmpty) return null;

      return _SearchRedirectTarget(id: id, name: name);
    } catch (_) {
      return null;
    }
  }

  List<String> _buildProductSearchTerms({
    required String cleanQuery,
    required List<String> tokens,
    required bool skuLike,
  }) {
    final terms = <String>{cleanQuery};

    if (skuLike) {
      terms.add(cleanQuery.replaceAll(' ', ''));
    }

    final focused = tokens.where((token) {
      final normalized = _normalizeForSearch(token);
      return normalized.length >= 2 &&
          !{
            'camara',
            'camaras',
            'camera',
            'cctv',
            'video',
            'ip',
            'hd',
            'para',
            'con',
          }.contains(normalized);
    }).toList();

    if (focused.isNotEmpty) {
      terms.add(focused.join(' '));
    }

    return terms.toList();
  }

  void _handleSuggestionTap(_CatalogSearchSuggestion suggestion) {
    final product = suggestion.product;
    if (product != null) {
      // Igual que en Home: no vaciamos la sugerencia de SKU al abrir la ficha.
      // Al volver atrás, el usuario conserva la tarjeta con imagen, nombre y SKU.
      FocusScope.of(context).unfocus();
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (context) => ProductDetailScreen(
            product: product,
            onGoCart: widget.onGoCart,
            onGoQuotes: widget.onGoQuotes,
            contextCategoryName: suggestion.global
                ? 'Catálogo MundiCam'
                : _activeCatalogCategoryName,
          ),
        ),
      );
      return;
    }

    _hideSearchSuggestions();
    FocusScope.of(context).unfocus();

    final cleanValue =
        suggestion.type == _CatalogSearchSuggestionType.brand &&
            suggestion.brandName != null &&
            suggestion.brandName!.trim().isNotEmpty
        ? suggestion.brandName!.trim()
        : suggestion.value.trim();

    _searchController.text = cleanValue;
    _searchController.selection = TextSelection.fromPosition(
      TextPosition(offset: _searchController.text.length),
    );

    final targetCategoryId = suggestion.targetCategoryId;
    final targetCategoryName = suggestion.targetCategoryName?.trim() ?? '';
    if (targetCategoryId != null &&
        targetCategoryId > 0 &&
        targetCategoryName.isNotEmpty) {
      _preserveFiltersForNextCategoryOpen = true;
      ref
          .read(productFilterProvider.notifier)
          .update(
            search: cleanValue,
            orderBy: mundicamQaNoDefaultSort ? '' : 'price_asc',
            brand: '',
            brandId: null,
            attributeTermIds: const <String, int>{},
            attributeLabels: const <String, String>{},
            attributeGroupLabels: const <String, String>{},
          );
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (context) => ProductosPorCategoriaScreen(
            categoryId: targetCategoryId,
            categoryName: targetCategoryName,
            initialSearch: cleanValue,
            onGoCart: widget.onGoCart,
            onGoQuotes: widget.onGoQuotes,
          ),
        ),
      );
      return;
    }

    _openGlobalSearchResults(cleanValue);
  }

  String _normalizeForSearch(String value) {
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
        .replaceAll('ñ', 'n');
  }

  String _compactForSearch(String value) {
    return _normalizeForSearch(value).replaceAll(RegExp(r'[^a-z0-9]+'), '');
  }

  List<String> _meaningfulTokens(String value) {
    final normalized = _normalizeForSearch(
      value,
    ).replaceAll(RegExp(r'[^a-z0-9]+'), ' ');
    final stopWords = <String>{
      'de',
      'del',
      'la',
      'el',
      'los',
      'las',
      'para',
      'con',
      'en',
      'un',
      'una',
    };

    return normalized
        .split(RegExp(r'\s+'))
        .map((token) => token.trim())
        .where((token) => token.length >= 2 && !stopWords.contains(token))
        .toList();
  }

  bool _looksLikeSku(String value) {
    if (_detectSearchIntents(value).contains('accessory')) return false;
    final compact = value.replaceAll(' ', '');
    final hasDigit = RegExp(r'\d').hasMatch(compact);
    final hasSkuSeparator = RegExp(r'[-_/()]').hasMatch(compact);
    final hasUpperPrefix = RegExp(r'^[A-Za-z]{2,}[-_]').hasMatch(compact);
    return compact.length >= 4 &&
        (hasDigit &&
            (hasSkuSeparator || hasUpperPrefix || compact.length >= 7));
  }

  Set<String> _detectSearchIntents(String value) {
    final normalized = _normalizeForSearch(value);
    final compact = _compactForSearch(value);
    final intents = <String>{};

    bool containsAny(List<String> values) {
      return values.any((term) => compact.contains(_compactForSearch(term)));
    }

    if (containsAny([
      'cable',
      'cables',
      'conector',
      'conectores',
      'rj45',
      'rj 45',
      'rj-45',
      'latiguillo',
      'latiguillos',
      'utp',
      'ftp',
      'cat5',
      'cat6',
      'cat7',
      'bnc',
      'coaxial',
      'patch',
      'pila',
      'pilas',
      'bateria',
      'baterias',
      'batería',
      'baterías',
      'fuente',
      'fuentes',
      'alimentador',
      'alimentadores',
      'alimentacion',
      'alimentación',
      'transformador',
      'adaptador',
      'cargador',
    ])) {
      intents.add('accessory');
    }

    if (containsAny([
      'camara',
      'camaras',
      'camera',
      'domo',
      'bullet',
      'turret',
      'ptz',
      'nvr',
      'xvr',
      'dvr',
      'cctv',
      'video',
      'anpr',
      'lpr',
      '8mp',
      '4mp',
      '5mp',
      'iphd',
    ])) {
      intents.add('video');
    }

    if (containsAny([
      'software',
      'licencia',
      'licencias',
      'hikcentral',
      'dss',
      'dmss',
      'ivss',
    ])) {
      intents.add('software');
    }

    if (containsAny([
      'incendio',
      'fuego',
      'detector',
      'sirena',
      'teletek',
      'central incendio',
    ])) {
      intents.add('incendio');
    }

    if (containsAny([
      'intrusion',
      'intrusión',
      'alarma',
      'ajax',
      'lares',
      'ksenia',
      'sensor',
      'contacto',
      'mando',
    ])) {
      intents.add('intrusion');
    }

    if (containsAny([
      'switch',
      'router',
      'networking',
      'red',
      'redes',
      'poe',
      'wifi',
      'tp link',
      'tplink',
      'ruijie',
      'ubiquiti',
    ])) {
      intents.add('networking');
    }

    if (normalized.contains('ip software')) {
      intents.add('software');
    }

    return intents;
  }

  List<String> _variantsForToken(String token) {
    final normalized = _normalizeForSearch(token);
    final compact = _compactForSearch(token);

    final variants = <String>{compact};

    switch (compact) {
      case 'cam':
      case 'camar':
      case 'camara':
      case 'camaras':
      case 'camera':
        variants.addAll(['camara', 'camaras', 'camera', 'cctv', 'video']);
        break;
      case 'domo':
      case 'dome':
        variants.addAll(['domo', 'dome', 'turret', 'minidomo']);
        break;
      case 'bullet':
      case 'tubular':
        variants.addAll(['bullet', 'tubular']);
        break;
      case 'grabador':
      case 'grabadores':
        variants.addAll(['grabador', 'nvr', 'xvr', 'dvr']);
        break;
      case 'matricula':
      case 'matriculas':
        variants.addAll(['matricula', 'anpr', 'lpr']);
        break;
      case 'wifi':
      case 'wi':
        variants.addAll(['wifi', 'wi-fi', 'wireless']);
        break;
      case 'rj45':
      case 'rj':
        variants.addAll([
          'rj45',
          'rj 45',
          'rj-45',
          'conectorrj45',
          'latiguillorj45',
        ]);
        break;
      case 'cable':
      case 'cables':
      case 'latiguillo':
      case 'latiguillos':
        variants.addAll([
          'cable',
          'cables',
          'latiguillo',
          'latiguillos',
          'utp',
          'ftp',
        ]);
        break;
      case 'conector':
      case 'conectores':
        variants.addAll(['conector', 'conectores', 'rj45', 'bnc']);
        break;
      case 'pila':
      case 'pilas':
      case 'bateria':
      case 'baterias':
        variants.addAll([
          'pila',
          'pilas',
          'bateria',
          'baterias',
          'batería',
          'baterías',
        ]);
        break;
      case 'fuente':
      case 'fuentes':
      case 'alimentador':
      case 'alimentacion':
        variants.addAll([
          'fuente',
          'fuentes',
          'alimentador',
          'alimentacion',
          'alimentación',
          'transformador',
        ]);
        break;
      case '8':
      case '8mp':
        variants.addAll(['8mp', '8mpx', '8megapixel', '4k']);
        break;
      case '4':
      case '4mp':
        variants.addAll(['4mp', '4mpx', '4megapixel']);
        break;
      case '5':
      case '5mp':
        variants.addAll(['5mp', '5mpx', '5megapixel']);
        break;
    }

    if (normalized.endsWith('s') && compact.length > 3) {
      variants.add(compact.substring(0, compact.length - 1));
    }

    return variants.toList();
  }

  bool _isConnectivityAccessoryQuery(String value) {
    final compact = _compactForSearch(value);
    return RegExp(
      r'(cable|cables|rj45|latiguillo|utp|ftp|cat5|cat6|cat7|bnc|coaxial|patch|conector)',
    ).hasMatch(compact);
  }

  bool _isPowerAccessoryQuery(String value) {
    final compact = _compactForSearch(value);
    return RegExp(
      r'(pila|pilas|bateria|baterias|fuente|fuentes|alimentador|alimentacion|transformador|adaptador|cargador)',
    ).hasMatch(compact);
  }

  bool _isAccessoryWord(String value) {
    final compact = _compactForSearch(value);
    return RegExp(
      r'(cable|latiguillo|conector|rj45|utp|ftp|cat5|cat6|cat7|bnc|coaxial|patch|pila|pilas|bateria|baterias|fuente|alimentador|alimentacion|transformador|adaptador|cargador)',
    ).hasMatch(compact);
  }

  bool _isMainDeviceAccessoryName(String productName) {
    final compactName = _compactForSearch(productName);

    final hasMainDeviceWord = RegExp(
      r'(camara|camera|nvr|xvr|dvr|grabador|monitor|pantalla|joystick|posicionador|central|detector|panel|teclado|sirena|router|switch|antena)',
    ).hasMatch(compactName);

    if (!hasMainDeviceWord) return false;

    // Un accesorio real puede llamarse “Cable para cámara” o “Fuente para NVR”.
    // Lo permitimos si el término de accesorio aparece claramente al principio.
    final accessoryMatch = RegExp(
      r'(cable|latiguillo|conector|bobina|pila|bateria|fuente|alimentador|transformador|adaptador|cargador)',
    ).firstMatch(compactName);

    if (accessoryMatch == null) return true;

    return accessoryMatch.start > 10;
  }

  bool _hasStrongAccessoryProductMatch(
    Product product,
    String rawQuery,
    List<String> tokens,
  ) {
    final compactQuery = _compactForSearch(rawQuery);

    // Para componentes/accesorios NO usamos descripción ni atributos técnicos
    // como coincidencia principal. Una cámara puede mencionar RJ45, cable o
    // alimentación en la ficha, pero eso no significa que sea un cable, pila o
    // fuente. La coincidencia fuerte debe estar en nombre/SKU/marca.
    final strongText = _compactForSearch(
      [product.name, product.sku, product.brandName ?? ''].join(' '),
    );

    if (_isMainDeviceAccessoryName(product.name)) {
      return false;
    }

    if (_isConnectivityAccessoryQuery(rawQuery)) {
      final hasAccessoryName = RegExp(
        r'(cable|latiguillo|conector|rj45|utp|ftp|cat5|cat6|cat7|bnc|coaxial|patch|bobina)',
      ).hasMatch(strongText);
      if (!hasAccessoryName) return false;
    }

    if (_isPowerAccessoryQuery(rawQuery)) {
      final hasPowerName = RegExp(
        r'(pila|pilas|bateria|baterias|fuente|alimentador|alimentacion|transformador|adaptador|cargador|batt)',
      ).hasMatch(strongText);
      if (!hasPowerName) return false;
    }

    final accessoryTokens = tokens.where(_isAccessoryWord).toList();
    if (accessoryTokens.isEmpty) return false;

    final specificTokens = accessoryTokens.where((token) {
      final compact = _compactForSearch(token);
      return RegExp(
        r'(rj45|cat5|cat6|cat7|bnc|coaxial|utp|ftp|pila|bateria|baterias|fuente|alimentador)',
      ).hasMatch(compact);
    }).toList();

    for (final token in specificTokens) {
      final compact = _compactForSearch(token);
      if (compact == 'rj' || compact == '45') continue;
      if (!_textContainsTokenVariant(strongText, token)) {
        // “cable rj45” puede coincidir con “latiguillo cable red” aunque no
        // escriba RJ45 literalmente, pero no con una cámara o monitor.
        if (_isConnectivityAccessoryQuery(rawQuery) &&
            RegExp(
              r'(cable|latiguillo|conector|bobina)',
            ).hasMatch(strongText)) {
          continue;
        }
        return false;
      }
    }

    return strongText.contains(compactQuery) ||
        accessoryTokens.any(
          (token) => _textContainsTokenVariant(strongText, token),
        );
  }

  bool _textContainsTokenVariant(String compactText, String token) {
    return _variantsForToken(token).any(compactText.contains);
  }

  int _scoreSuggestionProduct(
    Product product,
    String rawQuery,
    List<String> tokens,
    Set<String> intents,
    bool skuLike,
  ) {
    final compactQuery = _compactForSearch(rawQuery);
    final compactSku = _compactForSearch(product.sku);
    final compactName = _compactForSearch(product.name);
    final compactBrand = _compactForSearch(product.brandName ?? '');
    if (skuLike) {
      if (compactSku.isEmpty) return 0;
      if (compactSku == compactQuery) return 500;
      if (compactSku.startsWith(compactQuery)) return 420;
      if (compactSku.contains(compactQuery)) return 360;
      // En búsquedas con formato de SKU solo se aceptan coincidencias de SKU.
      // No se puntúa nombre, descripción ni atributos para evitar falsos positivos.
      return 0;
    }

    final compactStrongText = _compactForSearch(
      [
        product.name,
        product.sku,
        product.brandName ?? '',
        ...product.attributes.expand((attr) => [attr.name, ...attr.options]),
      ].join(' '),
    );
    final compactText = _compactForSearch(
      [
        product.name,
        product.sku,
        product.shortDescription,
        product.description,
        product.brandName ?? '',
        ...product.attributes.expand((attr) => [attr.name, ...attr.options]),
      ].join(' '),
    );

    if (intents.contains('accessory') && !skuLike) {
      if (!_hasStrongAccessoryProductMatch(product, rawQuery, tokens)) {
        return 0;
      }
    }

    int score = 0;

    if (compactSku.isNotEmpty) {
      if (compactSku == compactQuery) score += 120;
      if (compactSku.startsWith(compactQuery)) score += 90;
      if (compactSku.contains(compactQuery)) score += 65;
    }

    if (compactName.startsWith(compactQuery)) score += 60;
    if (compactName.contains(compactQuery)) score += 45;
    if (compactBrand.isNotEmpty && compactBrand.contains(compactQuery)) {
      score += 30;
    }

    int matchedTokens = 0;
    for (final token in tokens) {
      final targetText = intents.contains('accessory')
          ? compactStrongText
          : compactText;
      if (_textContainsTokenVariant(targetText, token)) {
        matchedTokens++;
        score += intents.contains('accessory') && _isAccessoryWord(token)
            ? 22
            : 14;
      }
    }

    if (tokens.length >= 2 && matchedTokens < tokens.length && !skuLike) {
      // En accesorios aceptamos coincidencia fuerte de familia aunque no estén
      // todas las palabras literales, por ejemplo "cable rj45" vs "latiguillo RJ45".
      if (!intents.contains('accessory') ||
          !_hasStrongAccessoryProductMatch(product, rawQuery, tokens)) {
        return 0;
      }
    }

    if (intents.contains('accessory') &&
        RegExp(
          r'(cable|latiguillo|conector|rj45|utp|ftp|cat5|cat6|cat7|bnc|coaxial|patch|pila|bateria|fuente|alimentador|transformador|adaptador)',
        ).hasMatch(compactStrongText)) {
      score += 35;
    }

    if (intents.contains('video') &&
        RegExp(
          r'(camara|camera|cctv|video|domo|dome|turret|bullet|nvr|xvr|dvr|ptz|anpr|lpr|mp)',
        ).hasMatch(compactText)) {
      score += 18;
    }

    if (intents.contains('software') &&
        RegExp(
          r'(software|licencia|hikcentral|dss|dmss|ivss)',
        ).hasMatch(compactText)) {
      score += 18;
    }

    if (product.isInstock) score += 3;

    return score;
  }

  List<String> _technicalCompletionsFor(String query, String categoryName) {
    final compact = _compactForSearch(query);
    final intents = _detectSearchIntents('$query $categoryName');
    final suggestions = <String>[];

    void addAll(List<String> values) {
      for (final value in values) {
        if (!suggestions.contains(value)) suggestions.add(value);
      }
    }

    if (intents.contains('accessory')) {
      final typed = query.trim();
      if (typed.length >= 3) {
        addAll([typed]);
      }

      if (_isConnectivityAccessoryQuery(query)) {
        final hasRj45 = compact.contains('rj45') || compact.contains('rj');
        final hasCat6 = compact.contains('cat6');
        final hasCable = compact.contains('cable');
        final hasLatiguillo = compact.contains('latiguillo');

        if (hasRj45 && hasCable) {
          addAll(['cable RJ45', 'latiguillo RJ45', 'conector RJ45']);
        } else if (hasRj45) {
          addAll(['conector RJ45', 'latiguillo RJ45', 'cable RJ45']);
        } else if (hasCat6) {
          addAll(['cable UTP Cat6', 'bobina Cat6', 'latiguillo Cat6']);
        } else if (hasLatiguillo) {
          addAll([
            'latiguillo RJ45',
            'latiguillo Cat6',
            'latiguillo cable red',
          ]);
        } else if (hasCable) {
          addAll(['cable de red', 'cable UTP Cat6', 'cable coaxial']);
        } else {
          addAll(['conector RJ45', 'latiguillo RJ45', 'cable UTP Cat6']);
        }
      } else if (_isPowerAccessoryQuery(query)) {
        if (compact.contains('pila') || compact.contains('bateria')) {
          addAll(['pila litio', 'batería', 'pila para detector']);
        } else if (compact.contains('fuente') || compact.contains('aliment')) {
          addAll([
            'fuente alimentación 12V',
            'alimentador CCTV',
            'transformador 12V',
          ]);
        } else {
          addAll(['pila litio', 'batería', 'fuente alimentación 12V']);
        }
      } else {
        addAll([
          'accesorios instalación',
          'complementos seguridad',
          'fuente alimentación',
          'conector RJ45',
          'cable de red',
        ]);
      }
    }

    if (intents.contains('software') || compact.contains('lic')) {
      if (compact.contains('dahua')) {
        addAll(['licencia Dahua', 'DSS Dahua', 'DMSS Dahua']);
      } else if (compact.contains('hik')) {
        addAll(['licencia Hikvision', 'HikCentral', 'HikCentral Professional']);
      } else {
        addAll([
          'licencia Dahua',
          'licencia Hikvision',
          'HikCentral',
          'DSS',
          'DMSS',
        ]);
      }
    }

    if (intents.contains('video') && !intents.contains('accessory')) {
      if (compact.contains('8') || compact.contains('8mp')) {
        addAll([
          'cámara IP 8MP',
          'cámara domo 8MP',
          'cámara bullet 8MP',
          'cámara Dahua 8MP',
          'cámara Hikvision 8MP',
        ]);
      } else if (compact.contains('dom')) {
        addAll([
          'cámara domo IP',
          'domo Dahua',
          'domo Hikvision',
          'domo WiFi',
          'domo 8MP',
        ]);
      } else if (compact.contains('bul') || compact.contains('tub')) {
        addAll([
          'cámara bullet IP',
          'cámara tubular Dahua',
          'cámara tubular Hikvision',
          'bullet 8MP',
        ]);
      } else if (compact.contains('nvr') || compact.contains('grab')) {
        addAll([
          'grabador NVR',
          'NVR Dahua',
          'NVR Hikvision',
          'grabador 16 canales',
        ]);
      } else if (compact.contains('anpr') || compact.contains('matri')) {
        addAll([
          'cámara ANPR',
          'cámara lectura matrículas',
          'ANPR Dahua',
          'ANPR Hikvision',
        ]);
      } else if (compact.contains('cam')) {
        addAll([
          'cámara IP',
          'cámara domo',
          'cámara bullet',
          'cámara WiFi',
          'cámara 8MP',
        ]);
      }
    }

    if (suggestions.isEmpty && query.trim().length >= 3) {
      suggestions.add(query.trim());
    }

    return suggestions.take(6).toList();
  }

  void _applySearchNow() {
    _hideSearchSuggestions();
    FocusScope.of(context).unfocus();
    _searchDebounce?.cancel();

    final cleanSearch = _searchController.text.trim();
    if (cleanSearch.isEmpty) {
      _clearSearch();
      return;
    }

    // La búsqueda confirmada desde una categoría debe comportarse igual que
    // el buscador de Home: búsqueda global, resultados precisos y filtros
    // reales sobre esos resultados. No la forzamos dentro de la categoría
    // actual porque genera falsos resultados y deja sin filtros útiles.
    _openGlobalSearchResults(cleanSearch);
  }

  void _openGlobalSearchResults(String query) {
    final cleanQuery = query.trim();
    if (cleanQuery.isEmpty) return;

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => BusquedaResultadosPage(
          query: cleanQuery,
          onGoCart: widget.onGoCart,
          onGoQuotes: widget.onGoQuotes,
        ),
      ),
    );
  }

  void _clearSearch() {
    _hideSearchSuggestions();
    _searchDebounce?.cancel();
    FocusScope.of(context).unfocus();

    final previousFilters = ref.read(productFilterProvider);

    _searchController.clear();
    ref.read(productFilterProvider.notifier).clearSearch();

    if (previousFilters.search.trim().isEmpty) {
      _reloadCurrentCategory();
    }

    setState(() {});
  }

  void _resetFilters() {
    _hideSearchSuggestions();
    _searchDebounce?.cancel();
    FocusScope.of(context).unfocus();

    final previousFilters = ref.read(productFilterProvider);

    _searchController.clear();
    ref
        .read(productFilterProvider.notifier)
        .update(
          brand: '',
          search: '',
          orderBy: previousFilters.orderBy,
          attributeTermIds: const <String, int>{},
          attributeLabels: const <String, String>{},
          attributeGroupLabels: const <String, String>{},
        );
    _restoreBrandContext();

    if (!(previousFilters.hasBrand ||
        previousFilters.hasSearch ||
        previousFilters.hasAttributes)) {
      _reloadCurrentCategory();
    }

    setState(() {});
  }

  Future<void> _refreshProducts() async {
    _isLoadingMore = false;

    final notifier = ref.read(
      productsPaginatedProvider(_activeCatalogCategoryId).notifier,
    );

    notifier.clearCacheForCurrentCategory();
    await notifier.loadFirstPage(forceRefresh: true);
  }

  Future<List<CategoryModel>> _loadSubcategoriesForCurrentCategory() async {
    final watch = Stopwatch()..start();
    try {
      final subcategories = _isBrandContext
          ? await ApiService().getCategoriasPorMarca(
              brandId: _brandContextId ?? 0,
              brandName: _brandContextName,
              brandTaxonomy: _brandContextTaxonomy,
              parent: widget.categoryId,
            )
          : await ApiService().getSubcategoriasDe(widget.categoryId);
      // v1.9.54: el PHP devuelve las categorías en `menu_order` de
      // WooCommerce. No volvemos a ordenarlas alfabéticamente en Flutter porque
      // rompería la prioridad comercial definida en la web.
      return subcategories.where((category) => category.id > 0).toList();
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
          '❌ Error cargando subcategorías de ${widget.categoryName}: $e',
        );
      }
      return const <CategoryModel>[];
    } finally {
      watch.stop();
      if (kDebugMode) {
        debugPrint(
          'MUNDICAM_SUBCATEGORIES_TIMING '
          'category=${widget.categoryId} elapsed_ms=${watch.elapsedMilliseconds}',
        );
      }
    }
  }

  void _toggleSubcategories() {
    setState(() {
      _subcategoriesExpanded = !_subcategoriesExpanded;
      if (_subcategoriesExpanded && !_subcategoriesRequested) {
        _subcategoriesRequested = true;
        _subcategoriesFuture = _loadSubcategoriesForCurrentCategory();
      }
    });
  }

  void _openSubcategory(CategoryModel category) {
    if (category.id <= 0) return;

    _hideSearchSuggestions();
    _searchDebounce?.cancel();
    FocusScope.of(context).unfocus();

    // v1.9.59: seleccionar una categoría hoja NO abre otra pantalla.
    // Cambia el contexto de productos/filtros y cierra el desplegable para que
    // el usuario vea inmediatamente el resultado. El botón Subcategorías sigue
    // disponible arriba y puede reabrirse sin volver atrás.
    _searchController.clear();

    setState(() {
      _activeCatalogCategoryId = category.id;
      _activeCatalogCategoryName = category.name;
      _subcategoriesExpanded = false;
      _categoryFiltersEnabled = false;
    });

    // Los filtros de una categoría anterior no deben contaminar la nueva rama.
    // El drawer se reconstruye usando el ID activo y recarga sus filtros reales.
    ref.read(productFilterProvider.notifier).reset();
    _restoreBrandContext();
    if (!mundicamQaNoDefaultSort) {
            ref.read(productFilterProvider.notifier).setOrderBy('price_asc');
          }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _reloadCurrentCategory(scrollTop: true);
      if (_qaParallelFilters && !_categoryFiltersEnabled) {
        setState(() => _categoryFiltersEnabled = true);
        debugPrint('MUNDICAM_PARALLEL_FILTERS_STARTED '
            'category=$_activeCatalogCategoryId');
      }
    });
  }

  Future<void> _openSort() async {
    _hideSearchSuggestions();
    _searchDebounce?.cancel();
    FocusScope.of(context).unfocus();

    final currentOrder = ref.read(productFilterProvider).orderBy;
    final selectedOrder = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => _CatalogSortSheet(selectedOrder: currentOrder),
    );

    if (!mounted || selectedOrder == null) return;

    final notifier = ref.read(productFilterProvider.notifier);
    notifier.setOrderBy(
      selectedOrder.trim().isEmpty ? (mundicamQaNoDefaultSort ? '' : 'price_asc') : selectedOrder,
    );
  }

  void _openFilters() {
    _hideSearchSuggestions();
    _searchDebounce?.cancel();
    FocusScope.of(context).unfocus();

    // Abrir filtros no debe convertir lo que se está escribiendo en una
    // búsqueda aplicada. Si el usuario quiere filtrar por el texto escrito,
    // debe confirmar la búsqueda o pulsar una sugerencia.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scaffoldKey.currentState?.openEndDrawer();
    });
  }

  @override
  Widget build(BuildContext context) {
    final activeId = _activeCatalogCategoryId;
    ref.listen<List<Product>>(productsPaginatedProvider(activeId), (
      previous,
      next,
    ) {
      if (!mounted || _categoryFiltersEnabled || next.isEmpty) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            _categoryFiltersEnabled ||
            _activeCatalogCategoryId != activeId)
          return;
        setState(() => _categoryFiltersEnabled = true);
      });
    });
    ref.listen(productFilterProvider, (previous, next) {
      if (previous != next) {
        _onFiltersChanged(next);
      }
    });

    final productosState = ref.watch(
      productsPaginatedProvider(_activeCatalogCategoryId),
    );
    final notifier = ref.watch(
      productsPaginatedProvider(_activeCatalogCategoryId).notifier,
    );
    final filters = ref.watch(productFilterProvider);
    final hasVisibleFilters =
        filters.hasBrand || filters.hasSearch || filters.hasAttributes;
    final totalItems = notifier.totalItems;
    final loadedItems = productosState.length;

    return WillPopScope(
      onWillPop: () async {
        _clearBrandFiltersBeforeBack();
        return true;
      },
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: const Color(0xFFF5F6F8),
        onEndDrawerChanged: (opened) {
          if (opened && mounted && !_categoryFiltersEnabled) {
            setState(() => _categoryFiltersEnabled = true);
          }
        },
        endDrawer: FiltroSelector(
          key: ValueKey('catalog_filters_$_activeCatalogCategoryId'),
          parentCategoryId: _activeCatalogCategoryId,
          categoryName: _activeCatalogCategoryName,
          productosEnPantalla: productosState,
          loadEnabled: _categoryFiltersEnabled,
          lockedBrandId: _brandContextId,
          lockedBrandName: _isBrandContext ? _brandContextName : null,
          onApplyFilters: () => _reloadCurrentCategory(scrollTop: true),
        ),
        appBar: _CatalogCategoryAppBar(
          title: widget.categoryName,
          onBack: _handleBack,
        ),
        floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
        floatingActionButton: AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, animation) {
            return ScaleTransition(
              scale: animation,
              child: FadeTransition(opacity: animation, child: child),
            );
          },
          child: _showScrollTopButton
              ? _ScrollToTopButton(
                  key: const ValueKey('scroll_top_button'),
                  onTap: _scrollToTop,
                )
              : const SizedBox.shrink(
                  key: ValueKey('scroll_top_button_hidden'),
                ),
        ),
        body: RefreshIndicator(
          color: AppColors.primary,
          onRefresh: _refreshProducts,
          child: CustomScrollView(
            controller: _scrollController,
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            slivers: [
              SliverToBoxAdapter(
                child: _CatalogControls(
                  controller: _searchController,
                  categoryName: widget.categoryName,
                  activeSubcategoryName:
                      _activeCatalogCategoryId != widget.categoryId
                      ? _activeCatalogCategoryName
                      : '',
                  filters: filters,
                  totalItems: totalItems,
                  loadedItems: loadedItems,
                  isLoading: notifier.isLoading || !notifier.hasLoadedFirstPage,
                  suggestions: _searchSuggestions,
                  isLoadingSuggestions: _isLoadingSuggestions,
                  onChanged: _onSearchChanged,
                  onSubmitted: _applySearchNow,
                  onClearSearch: _clearSearch,
                  onOpenSort: _openSort,
                  onOpenFilters: _openFilters,
                  subcategoriesFuture: _subcategoriesFuture,
                  subcategoriesExpanded: _subcategoriesExpanded,
                  onToggleSubcategories: _toggleSubcategories,
                  onSubcategoryTap: _openSubcategory,
                  onSuggestionTap: _handleSuggestionTap,
                  brandContextId: _brandContextId,
                  brandContextName: _brandContextName,
                  brandContextTaxonomy: _brandContextTaxonomy,
                ),
              ),
              if (hasVisibleFilters)
                SliverToBoxAdapter(
                  child: _ActiveFiltersBar(
                    categoryName: _activeCatalogCategoryName,
                    filters: filters,
                    onClearAll: _resetFilters,
                  ),
                ),
              if (productosState.isEmpty &&
                  (!notifier.hasLoadedFirstPage || notifier.isLoading))
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: _InitialProductsLoadingState(),
                )
              else if (productosState.isEmpty && notifier.lastError != null)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: _ProductsErrorState(onRetry: _refreshProducts),
                )
              else if (productosState.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: _EmptyProductsState(onReset: _resetFilters),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                  sliver: SliverList.separated(
                    itemCount: productosState.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 12),
                    itemBuilder: (context, index) {
                      return ProductTile(
                        key: ValueKey(productosState[index].id),
                        p: productosState[index],
                        firebase: _firebase,
                        categoryName: widget.categoryName,
                        onGoCart: widget.onGoCart,
                        onGoQuotes: widget.onGoQuotes,
                      );
                    },
                  ),
                ),
              if (productosState.isNotEmpty && notifier.hasMore)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(20, 6, 20, 24),
                    child: Center(
                      child: SizedBox(
                        height: 30,
                        width: 30,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.primary,
                        ),
                      ),
                    ),
                  ),
                )
              else if (productosState.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 26),
                    child: Text(
                      totalItems > 0
                          ? 'Mostrando $loadedItems de $totalItems productos'
                          : 'Mostrando $loadedItems productos',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFF8A8A8A),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ScrollToTopButton extends StatelessWidget {
  final VoidCallback onTap;

  const _ScrollToTopButton({super.key, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 2, bottom: 12),
      child: Material(
        color: AppColors.primary,
        shape: const CircleBorder(),
        elevation: 7,
        shadowColor: Colors.black.withOpacity(0.28),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: const SizedBox(
            width: 48,
            height: 48,
            child: Icon(
              Icons.keyboard_arrow_up_rounded,
              color: Colors.white,
              size: 31,
            ),
          ),
        ),
      ),
    );
  }
}

class _CatalogCategoryAppBar extends StatelessWidget
    implements PreferredSizeWidget {
  final String title;
  final VoidCallback onBack;

  const _CatalogCategoryAppBar({required this.title, required this.onBack});

  @override
  Size get preferredSize => const Size.fromHeight(86);

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      elevation: 0,
      child: Container(
        width: double.infinity,
        decoration: const BoxDecoration(
          color: AppColors.primary,
          borderRadius: BorderRadius.only(
            bottomLeft: Radius.circular(30),
            bottomRight: Radius.circular(30),
          ),
          boxShadow: [
            BoxShadow(
              color: Color(0x22000000),
              blurRadius: 12,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: SafeArea(
          bottom: false,
          child: SizedBox(
            height: 86,
            child: Row(
              children: [
                const SizedBox(width: 4),
                SizedBox(
                  width: 48,
                  height: 48,
                  child: IconButton(
                    icon: const Icon(
                      Icons.arrow_back_ios_new_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    onPressed: onBack,
                    tooltip: 'Volver',
                    splashRadius: 22,
                  ),
                ),
                Expanded(
                  child: Text(
                    title.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 18,
                      letterSpacing: 1.05,
                      color: Colors.white,
                      fontFamily: 'Oswald',
                      height: 1.05,
                    ),
                  ),
                ),
                const SizedBox(width: 52),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CatalogControls extends StatelessWidget {
  final TextEditingController controller;
  final String categoryName;
  final String activeSubcategoryName;
  final MundiFilters filters;
  final int totalItems;
  final int loadedItems;
  final bool isLoading;
  final List<_CatalogSearchSuggestion> suggestions;
  final bool isLoadingSuggestions;
  final ValueChanged<String> onChanged;
  final VoidCallback onSubmitted;
  final VoidCallback onClearSearch;
  final VoidCallback onOpenSort;
  final VoidCallback onOpenFilters;
  final Future<List<CategoryModel>> subcategoriesFuture;
  final bool subcategoriesExpanded;
  final VoidCallback onToggleSubcategories;
  final ValueChanged<CategoryModel> onSubcategoryTap;
  final ValueChanged<_CatalogSearchSuggestion> onSuggestionTap;
  final int? brandContextId;
  final String brandContextName;
  final String brandContextTaxonomy;

  const _CatalogControls({
    required this.controller,
    required this.categoryName,
    required this.activeSubcategoryName,
    required this.filters,
    required this.totalItems,
    required this.loadedItems,
    required this.isLoading,
    required this.suggestions,
    required this.isLoadingSuggestions,
    required this.onChanged,
    required this.onSubmitted,
    required this.onClearSearch,
    required this.onOpenSort,
    required this.onOpenFilters,
    required this.subcategoriesFuture,
    required this.subcategoriesExpanded,
    required this.onToggleSubcategories,
    required this.onSubcategoryTap,
    required this.onSuggestionTap,
    this.brandContextId,
    this.brandContextName = '',
    this.brandContextTaxonomy = '',
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 14, 12, 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: const Color(0xFFE7E7E7)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.035),
            blurRadius: 12,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        children: [
          Container(
            height: 50,
            decoration: BoxDecoration(
              color: AppColors.primary,
              borderRadius: BorderRadius.circular(17),
              boxShadow: [
                BoxShadow(
                  color: AppColors.primary.withOpacity(0.16),
                  blurRadius: 10,
                  offset: const Offset(0, 5),
                ),
              ],
            ),
            child: TextField(
              controller: controller,
              textInputAction: TextInputAction.search,
              onChanged: onChanged,
              onSubmitted: (_) => onSubmitted(),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontFamily: 'Oswald',
                fontWeight: FontWeight.w600,
              ),
              decoration: InputDecoration(
                hintText: 'Buscar SKU, producto o característica',
                hintStyle: TextStyle(
                  color: Colors.white.withOpacity(0.78),
                  fontFamily: 'Oswald',
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
                prefixIcon: const Icon(
                  Icons.search_rounded,
                  color: Colors.white,
                  size: 22,
                ),
                suffixIcon: controller.text.trim().isNotEmpty
                    ? IconButton(
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Colors.white70,
                          size: 20,
                        ),
                        onPressed: onClearSearch,
                      )
                    : IconButton(
                        icon: const Icon(
                          Icons.arrow_forward_rounded,
                          color: Colors.white,
                          size: 22,
                        ),
                        onPressed: onSubmitted,
                      ),
                filled: true,
                fillColor: Colors.transparent,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(17),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(17),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(17),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  vertical: 14,
                  horizontal: 4,
                ),
              ),
            ),
          ),
          if (isLoadingSuggestions || suggestions.isNotEmpty) ...[
            const SizedBox(height: 10),
            _SearchSuggestionsPanel(
              suggestions: suggestions,
              isLoading: isLoadingSuggestions,
              onTap: onSuggestionTap,
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: onToggleSubcategories,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'Subcategorías',
                          style: TextStyle(
                            fontSize: 12.8,
                            color: AppColors.textPrimary,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        if (activeSubcategoryName.trim().isNotEmpty) ...[
                          const SizedBox(width: 7),
                          Flexible(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.primary.withOpacity(0.08),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                activeSubcategoryName.trim(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11.2,
                                  color: AppColors.primary,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(width: 5),
                        AnimatedRotation(
                          turns: subcategoriesExpanded ? 0.5 : 0,
                          duration: const Duration(milliseconds: 180),
                          child: const Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 21,
                            color: AppColors.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: onOpenSort,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: filters.hasOrder
                        ? AppColors.primary
                        : const Color(0xFFF0F2F5),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: filters.hasOrder
                          ? AppColors.primary
                          : const Color(0xFFD9DEE7),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.swap_vert_rounded,
                        size: 17,
                        color: filters.hasOrder
                            ? Colors.white
                            : AppColors.textPrimary,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Ordenar',
                        style: TextStyle(
                          fontSize: 12.2,
                          fontWeight: FontWeight.w900,
                          color: filters.hasOrder
                              ? Colors.white
                              : AppColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 7),
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: onOpenFilters,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color:
                        (filters.hasBrand ||
                            filters.hasSearch ||
                            filters.hasAttributes)
                        ? AppColors.primary
                        : const Color(0xFFF0F2F5),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color:
                          (filters.hasBrand ||
                              filters.hasSearch ||
                              filters.hasAttributes)
                          ? AppColors.primary
                          : const Color(0xFFD9DEE7),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.tune_rounded,
                        size: 17,
                        color:
                            (filters.hasBrand ||
                                filters.hasSearch ||
                                filters.hasAttributes)
                            ? Colors.white
                            : AppColors.textPrimary,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Filtros',
                        style: TextStyle(
                          fontSize: 12.2,
                          fontWeight: FontWeight.w900,
                          color:
                              (filters.hasBrand ||
                                  filters.hasSearch ||
                                  filters.hasAttributes)
                              ? Colors.white
                              : AppColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          AnimatedCrossFade(
            duration: const Duration(milliseconds: 180),
            crossFadeState: subcategoriesExpanded
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            firstChild: const SizedBox.shrink(),
            secondChild: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: FutureBuilder<List<CategoryModel>>(
                future: subcategoriesFuture,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const _SubcategoriesLoadingPanel();
                  }

                  final subcategories =
                      snapshot.data ?? const <CategoryModel>[];
                  if (subcategories.isEmpty) {
                    return const _NoSubcategoriesPanel();
                  }

                  return Column(
                    children: subcategories
                        .map(
                          (category) => _CatalogSubcategoryRow(
                            category: category,
                            onLeafTap: onSubcategoryTap,
                            brandId: brandContextId,
                            brandName: brandContextName,
                            brandTaxonomy: brandContextTaxonomy,
                          ),
                        )
                        .toList(),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SubcategoriesLoadingPanel extends StatelessWidget {
  const _SubcategoriesLoadingPanel();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE6EAF0)),
      ),
      child: const Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: AppColors.primary,
            ),
          ),
          SizedBox(width: 9),
          Text(
            'Cargando subcategorías...',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: Color(0xFF6B7280),
            ),
          ),
        ],
      ),
    );
  }
}

class _NoSubcategoriesPanel extends StatelessWidget {
  const _NoSubcategoriesPanel();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE6EAF0)),
      ),
      child: const Text(
        'No hay subcategorías en este apartado.',
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: Color(0xFF6B7280),
        ),
      ),
    );
  }
}

class _CatalogSubcategoryRow extends StatefulWidget {
  final CategoryModel category;
  final ValueChanged<CategoryModel> onLeafTap;
  final int? brandId;
  final String brandName;
  final String brandTaxonomy;
  final int depth;

  const _CatalogSubcategoryRow({
    required this.category,
    required this.onLeafTap,
    this.brandId,
    this.brandName = '',
    this.brandTaxonomy = '',
    this.depth = 0,
  });

  @override
  State<_CatalogSubcategoryRow> createState() => _CatalogSubcategoryRowState();
}

class _CatalogSubcategoryRowState extends State<_CatalogSubcategoryRow> {
  bool _expanded = false;
  bool _loadingChildren = false;
  bool _childrenResolved = false;
  List<CategoryModel> _children = const <CategoryModel>[];

  bool get _backendConfirmsChildren =>
      widget.category.hasChildren == true || widget.category.childrenCount > 0;

  bool get _backendConfirmsLeaf =>
      widget.category.hasChildren == false &&
      widget.category.childrenCount <= 0;

  bool get _canExpand =>
      _backendConfirmsChildren || (_childrenResolved && _children.isNotEmpty);

  Future<void> _handleTap() async {
    if (_loadingChildren) return;

    // v1.9.54 UX CATÁLOGO TIPO WEB:
    // - Una categoría intermedia (p.ej. Cámaras HD) NUNCA abre productos.
    //   Primero despliega debajo sus hijos reales de WooCommerce.
    // - Solo una categoría hoja abre el listado de productos.
    // - Si el backend antiguo no informa has_children, consultamos una vez antes
    //   de decidir para mantener compatibilidad.
    if (_childrenResolved) {
      if (_children.isNotEmpty) {
        setState(() {
          _expanded = !_expanded;
        });
        return;
      }

      if (_backendConfirmsChildren && (widget.brandId ?? 0) <= 0) {
        // Incoherencia puntual de datos/caché: no enviamos al usuario a productos
        // de una categoría que el servidor identifica como contenedora.
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'No se pudieron mostrar las subcategorías de este apartado.',
            ),
          ),
        );
        return;
      }

      // En contexto de marca, un backend anterior puede marcar hijos globales que
      // esa marca concreta no tiene. En ese caso la categoría sí actúa como hoja.
      widget.onLeafTap(widget.category);
      return;
    }

    if (_backendConfirmsLeaf) {
      widget.onLeafTap(widget.category);
      return;
    }

    setState(() {
      _loadingChildren = true;
    });

    try {
      final children = (widget.brandId ?? 0) > 0
          ? await ApiService().getCategoriasPorMarca(
              brandId: widget.brandId!,
              brandName: widget.brandName,
              brandTaxonomy: widget.brandTaxonomy,
              parent: widget.category.id,
            )
          : await ApiService().getSubcategoriasDe(widget.category.id);
      final cleanChildren = children
          .where((child) => child.id > 0 && child.id != widget.category.id)
          .toList();

      if (!mounted) return;

      if (cleanChildren.isEmpty) {
        setState(() {
          _childrenResolved = true;
          _loadingChildren = false;
          _children = const <CategoryModel>[];
        });

        if (_backendConfirmsChildren && (widget.brandId ?? 0) <= 0) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'No se pudieron mostrar las subcategorías de este apartado.',
              ),
            ),
          );
          return;
        }

        widget.onLeafTap(widget.category);
        return;
      }

      setState(() {
        _childrenResolved = true;
        _loadingChildren = false;
        _children = cleanChildren;
        _expanded = true;
      });
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _loadingChildren = false;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No se pudieron cargar las subcategorías.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final category = widget.category;
    final nested = widget.depth > 0;
    final leftIndent = (widget.depth * 10.0).clamp(0.0, 30.0).toDouble();

    return Padding(
      padding: EdgeInsets.only(bottom: 7, left: leftIndent),
      child: Column(
        children: [
          Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: _handleTap,
              child: Ink(
                padding: EdgeInsets.symmetric(
                  horizontal: nested ? 10 : 11,
                  vertical: nested ? 9 : 10,
                ),
                decoration: BoxDecoration(
                  color: nested
                      ? const Color(0xFFFFFFFF)
                      : const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: nested
                        ? const Color(0xFFE4E9F0)
                        : const Color(0xFFE6EAF0),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        category.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: nested ? 12.6 : 13.2,
                          fontWeight: FontWeight.w800,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 24,
                      height: 24,
                      child: _loadingChildren
                          ? const Padding(
                              padding: EdgeInsets.all(3),
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppColors.primary,
                              ),
                            )
                          : _canExpand
                          ? AnimatedRotation(
                              // Chevron a la derecha = cerrado; hacia abajo = abierto.
                              // Así el usuario entiende que hay otro nivel, igual
                              // que en el menú de categorías de la web.
                              turns: _expanded ? 0.25 : 0.0,
                              duration: const Duration(milliseconds: 180),
                              child: const Icon(
                                Icons.chevron_right_rounded,
                                size: 22,
                                color: AppColors.primary,
                              ),
                            )
                          : const Icon(
                              Icons.chevron_right_rounded,
                              size: 21,
                              color: Color(0xFF9CA3AF),
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          AnimatedCrossFade(
            duration: const Duration(milliseconds: 190),
            crossFadeState: _expanded && _children.isNotEmpty
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            firstChild: const SizedBox.shrink(),
            secondChild: Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 7, left: 9),
              padding: const EdgeInsets.fromLTRB(7, 8, 7, 1),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFFE6EAF0)),
              ),
              child: Column(
                children: _children
                    .map(
                      (child) => _CatalogSubcategoryRow(
                        category: child,
                        onLeafTap: widget.onLeafTap,
                        brandId: widget.brandId,
                        brandName: widget.brandName,
                        brandTaxonomy: widget.brandTaxonomy,
                        depth: widget.depth + 1,
                      ),
                    )
                    .toList(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// v1.9.74: subcategorías sin imagen/icono decorativo.
// WooCommerce sigue determinando jerarquía, orden y navegación.

enum _CatalogSearchSuggestionType { product, query, redirect, brand }

class _CatalogSearchSuggestion {
  final _CatalogSearchSuggestionType type;
  final String title;
  final String subtitle;
  final String value;
  final Product? product;
  final bool skuLike;
  final bool global;
  final int? targetCategoryId;
  final String? targetCategoryName;
  final String? brandName;
  final int? brandId;

  const _CatalogSearchSuggestion({
    required this.type,
    required this.title,
    required this.subtitle,
    required this.value,
    this.product,
    this.skuLike = false,
    this.global = false,
    this.targetCategoryId,
    this.targetCategoryName,
    this.brandName,
    this.brandId,
  });

  factory _CatalogSearchSuggestion.product(
    Product product, {
    bool skuLike = false,
    bool global = false,
  }) {
    final sku = product.sku.trim();
    final brand = product.brandName?.trim();
    final subtitleParts = <String>[
      if (global) 'Encontrado en todo el catálogo',
      if (skuLike && sku.isNotEmpty) sku,
      if (brand != null && brand.isNotEmpty) brand,
      if (product.shortDescription.trim().isNotEmpty &&
          product.shortDescription.trim() != 'Sin descripción')
        product.shortDescription.trim(),
    ];

    return _CatalogSearchSuggestion(
      type: _CatalogSearchSuggestionType.product,
      title: product.name,
      subtitle: subtitleParts.take(2).join(' · '),
      value: sku.isNotEmpty ? sku : product.name,
      product: product,
      skuLike: skuLike,
      global: global,
    );
  }

  factory _CatalogSearchSuggestion.query({
    required String title,
    required String subtitle,
    String? value,
    int? targetCategoryId,
    String? targetCategoryName,
  }) {
    return _CatalogSearchSuggestion(
      type: _CatalogSearchSuggestionType.query,
      title: title,
      subtitle: subtitle,
      value: value ?? title,
      targetCategoryId: targetCategoryId,
      targetCategoryName: targetCategoryName,
    );
  }

  factory _CatalogSearchSuggestion.redirect({
    required String title,
    required String subtitle,
    required String value,
    required int targetCategoryId,
    required String targetCategoryName,
  }) {
    return _CatalogSearchSuggestion(
      type: _CatalogSearchSuggestionType.redirect,
      title: title,
      subtitle: subtitle,
      value: value,
      targetCategoryId: targetCategoryId,
      targetCategoryName: targetCategoryName,
    );
  }

  factory _CatalogSearchSuggestion.brand({
    required String brandName,
    required int brandId,
    required String categoryName,
  }) {
    return _CatalogSearchSuggestion(
      type: _CatalogSearchSuggestionType.brand,
      title: brandName.toUpperCase(),
      subtitle: 'Marca · Buscar $brandName en todo el catálogo',
      value: brandName,
      brandName: brandName,
      brandId: brandId,
    );
  }

  String get uniqueKey {
    if (product != null) return 'product:${product!.id}';
    if (brandId != null) return 'brand:$brandId';
    if (targetCategoryId != null)
      return 'redirect:$targetCategoryId:${value.toLowerCase().trim()}';
    return 'query:${value.toLowerCase().trim()}';
  }
}

class _SearchRedirectTarget {
  final int id;
  final String name;

  const _SearchRedirectTarget({required this.id, required this.name});
}

class _ScoredProduct {
  final Product product;
  final int score;

  const _ScoredProduct({required this.product, required this.score});
}

class _ScoredBrand {
  final int id;
  final String name;
  final int score;

  const _ScoredBrand({
    required this.id,
    required this.name,
    required this.score,
  });
}

class _SearchSuggestionsPanel extends StatelessWidget {
  final List<_CatalogSearchSuggestion> suggestions;
  final bool isLoading;
  final ValueChanged<_CatalogSearchSuggestion> onTap;

  const _SearchSuggestionsPanel({
    required this.suggestions,
    required this.isLoading,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFE1E4EA)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 12,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 360),
        child: isLoading && suggestions.isEmpty
            ? const Padding(
                padding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Row(
                  children: [
                    SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppColors.primary,
                      ),
                    ),
                    SizedBox(width: 10),
                    Text(
                      'Buscando sugerencias...',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Color(0xFF6B7280),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              )
            : SingleChildScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (suggestions.any(
                      (item) =>
                          item.type == _CatalogSearchSuggestionType.redirect,
                    ))
                      const _SuggestionSectionLabel('APARTADO'),
                    ...suggestions
                        .where(
                          (item) =>
                              item.type ==
                              _CatalogSearchSuggestionType.redirect,
                        )
                        .map(
                          (item) =>
                              _SuggestionTile(suggestion: item, onTap: onTap),
                        ),
                    if (suggestions.any(
                      (item) =>
                          item.type == _CatalogSearchSuggestionType.product,
                    ))
                      const _SuggestionSectionLabel('PRODUCTOS'),
                    ...suggestions
                        .where(
                          (item) =>
                              item.type == _CatalogSearchSuggestionType.product,
                        )
                        .map(
                          (item) =>
                              _SuggestionTile(suggestion: item, onTap: onTap),
                        ),
                    if (suggestions.any(
                      (item) => item.type == _CatalogSearchSuggestionType.brand,
                    ))
                      const _SuggestionSectionLabel('MARCAS'),
                    ...suggestions
                        .where(
                          (item) =>
                              item.type == _CatalogSearchSuggestionType.brand,
                        )
                        .map(
                          (item) =>
                              _SuggestionTile(suggestion: item, onTap: onTap),
                        ),
                    if (suggestions.any(
                      (item) => item.type == _CatalogSearchSuggestionType.query,
                    ))
                      const _SuggestionSectionLabel('SUGERENCIAS'),
                    ...suggestions
                        .where(
                          (item) =>
                              item.type == _CatalogSearchSuggestionType.query,
                        )
                        .map(
                          (item) =>
                              _SuggestionTile(suggestion: item, onTap: onTap),
                        ),
                  ],
                ),
              ),
      ),
    );
  }
}

class _SuggestionSectionLabel extends StatelessWidget {
  final String text;

  const _SuggestionSectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.7,
          color: Color(0xFF6B7280),
        ),
      ),
    );
  }
}

class _SuggestionTile extends StatelessWidget {
  final _CatalogSearchSuggestion suggestion;
  final ValueChanged<_CatalogSearchSuggestion> onTap;

  const _SuggestionTile({required this.suggestion, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final product = suggestion.product;

    return InkWell(
      onTap: () => onTap(suggestion),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 7, 14, 7),
        child: Row(
          children: [
            if (product != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: CachedNetworkImage(
                  imageUrl: product.imageUrl,
                  width: 38,
                  height: 38,
                  fit: BoxFit.contain,
                  cacheManager: ImageCacheService.cacheManager,
                  placeholder: (_, _) =>
                      Container(color: const Color(0xFFF0F2F5)),
                  errorWidget: (_, _, _) => const Icon(
                    Icons.broken_image_outlined,
                    color: Color(0xFF9CA3AF),
                    size: 22,
                  ),
                ),
              )
            else
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: AppColors.primary.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(
                  suggestion.type == _CatalogSearchSuggestionType.redirect
                      ? Icons.subdirectory_arrow_right_rounded
                      : suggestion.type == _CatalogSearchSuggestionType.brand
                      ? Icons.sell_outlined
                      : Icons.north_west_rounded,
                  size: 17,
                  color: AppColors.primary,
                ),
              ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    suggestion.title,
                    maxLines: product != null ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13.2,
                      fontWeight: FontWeight.w900,
                      color: AppColors.textPrimary,
                      height: 1.16,
                    ),
                  ),
                  if (suggestion.subtitle.trim().isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      suggestion.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Color(0xFF6B7280),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              product != null
                  ? Icons.open_in_new_rounded
                  : suggestion.type == _CatalogSearchSuggestionType.redirect
                  ? Icons.subdirectory_arrow_right_rounded
                  : suggestion.type == _CatalogSearchSuggestionType.brand
                  ? Icons.sell_outlined
                  : Icons.search_rounded,
              size: 18,
              color: const Color(0xFF9CA3AF),
            ),
          ],
        ),
      ),
    );
  }
}

class _ActiveFiltersBar extends StatelessWidget {
  final String categoryName;
  final MundiFilters filters;
  final VoidCallback onClearAll;

  const _ActiveFiltersBar({
    required this.categoryName,
    required this.filters,
    required this.onClearAll,
  });

  @override
  Widget build(BuildContext context) {
    final chips = <String>[
      categoryName,
      if (filters.brand.trim().isNotEmpty) 'Marca: ${filters.brand.trim()}',
      if (filters.search.trim().isNotEmpty)
        'Búsqueda: ${filters.search.trim()}',
    ];

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFE1E5EC)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.025),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: AppColors.primary.withOpacity(0.08),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(
              Icons.filter_alt_outlined,
              size: 17,
              color: AppColors.primary,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Wrap(
              spacing: 7,
              runSpacing: 7,
              children: chips
                  .where((chip) => chip.trim().isNotEmpty)
                  .map(_activeChip)
                  .toList(),
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: onClearAll,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: const Color(0xFFD9DEE7)),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.close_rounded, size: 14, color: AppColors.primary),
                  SizedBox(width: 4),
                  Text(
                    'Limpiar',
                    style: TextStyle(
                      color: AppColors.primary,
                      fontWeight: FontWeight.w900,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _activeChip(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7F7),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0xFFF0D4D4)),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontSize: 11.5,
          color: AppColors.primary,
          fontWeight: FontWeight.w900,
        ),
      ),
    );
  }

  String _orderLabel(String value) {
    switch (value) {
      case 'price_asc':
        return 'Precio bajo';
      case 'price_desc':
        return 'Precio alto';
      case 'date':
        return 'Más recientes';
      default:
        return '';
    }
  }
}

class _CatalogSortSheet extends StatelessWidget {
  final String selectedOrder;

  const _CatalogSortSheet({required this.selectedOrder});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
        decoration: const BoxDecoration(
          color: Color(0xFFF4F7FB),
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                color: const Color(0xFFD5D9E0),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: AppColors.primary.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: const Icon(
                    Icons.swap_vert_rounded,
                    color: AppColors.primary,
                    size: 21,
                  ),
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Ordenar por',
                    style: TextStyle(
                      fontFamily: 'Oswald',
                      fontSize: 19,
                      fontWeight: FontWeight.w900,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _option(
              context,
              'Más recientes',
              'date',
              Icons.access_time_rounded,
            ),
            const SizedBox(height: 8),
            _option(
              context,
              'Precio bajo primero',
              'price_asc',
              Icons.trending_up_rounded,
            ),
            const SizedBox(height: 8),
            _option(
              context,
              'Precio alto primero',
              'price_desc',
              Icons.trending_down_rounded,
            ),
          ],
        ),
      ),
    );
  }

  Widget _option(
    BuildContext context,
    String label,
    String value,
    IconData icon,
  ) {
    final selected = selectedOrder == value;

    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => Navigator.of(context).pop(selected ? '' : value),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          color: selected ? AppColors.primary.withOpacity(0.08) : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected
                ? AppColors.primary.withOpacity(0.35)
                : const Color(0xFFE1E5EC),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: selected ? AppColors.primary : const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: selected ? AppColors.primary : const Color(0xFFE1E5EC),
                ),
              ),
              child: Icon(
                icon,
                size: 17,
                color: selected ? Colors.white : const Color(0xFF6B7280),
              ),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13.2,
                  fontWeight: selected ? FontWeight.w900 : FontWeight.w700,
                  color: selected ? AppColors.primary : AppColors.textPrimary,
                ),
              ),
            ),
            Icon(
              selected
                  ? Icons.check_circle_rounded
                  : Icons.chevron_right_rounded,
              size: 21,
              color: selected ? AppColors.primary : const Color(0xFF9CA3AF),
            ),
          ],
        ),
      ),
    );
  }
}

class _InitialProductsLoadingState extends StatelessWidget {
  const _InitialProductsLoadingState();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: SizedBox(
        width: 34,
        height: 34,
        child: CircularProgressIndicator(
          strokeWidth: 3,
          color: AppColors.primary,
        ),
      ),
    );
  }
}

class _ProductsErrorState extends StatelessWidget {
  final Future<void> Function() onRetry;

  const _ProductsErrorState({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 96,
              height: 96,
              decoration: const BoxDecoration(
                color: Color(0xFFFFF1F1),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.wifi_off_rounded,
                size: 44,
                color: AppColors.primary,
              ),
            ),
            const SizedBox(height: 20),
            const Text(
              'No se pudieron cargar los productos',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Oswald',
                fontSize: 19,
                fontWeight: FontWeight.w900,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'Revisa la conexión o vuelve a intentarlo.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.4,
                color: Color(0xFF6B7280),
              ),
            ),
            const SizedBox(height: 22),
            ElevatedButton.icon(
              onPressed: () => unawaited(onRetry()),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Reintentar'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyProductsState extends StatelessWidget {
  final VoidCallback onReset;

  const _EmptyProductsState({required this.onReset});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 112,
              height: 112,
              decoration: const BoxDecoration(
                color: Color(0xFFF8EAEA),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.search_off_rounded,
                size: 54,
                color: AppColors.primary,
              ),
            ),
            const SizedBox(height: 22),
            const Text(
              'No hay productos con estos filtros',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Oswald',
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'Prueba a limpiar la selección o cambiar la búsqueda aplicada.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.4,
                color: Color(0xFF6B7280),
              ),
            ),
            const SizedBox(height: 22),
            OutlinedButton.icon(
              onPressed: onReset,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Limpiar filtros'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.primary,
                side: const BorderSide(color: AppColors.primary),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ProductTile extends ConsumerStatefulWidget {
  final Product p;
  final FirebaseService firebase;
  final String? categoryName;
  final VoidCallback? onGoCart;
  final VoidCallback? onGoQuotes;

  const ProductTile({
    super.key,
    required this.p,
    required this.firebase,
    this.categoryName,
    this.onGoCart,
    this.onGoQuotes,
  });

  @override
  ConsumerState<ProductTile> createState() => _ProductTileState();
}

class _ProductTileState extends ConsumerState<ProductTile> {
  int cantidad = 1;
  bool _isAddingToQuote = false;
  bool _descripcionExpandida = false;

  double _precioDouble(Product p) {
    return double.tryParse(p.price.replaceAll(',', '.').trim()) ?? 0;
  }

  String _formatearPrecioCompleto(double precio) {
    if (precio <= 0) return 'Bajo consulta';
    final parts = precio.toStringAsFixed(2).split('.');
    final enteros = parts[0];
    final decimales = parts.length > 1 ? parts[1] : '00';
    final buffer = StringBuffer();
    for (int i = 0; i < enteros.length; i++) {
      if (i > 0 && (enteros.length - i) % 3 == 0) {
        buffer.write('.');
      }
      buffer.write(enteros[i]);
    }
    return '${buffer.toString()},$decimales €';
  }

  String _descripcionTarjeta(Product product) {
    final short = _limpiarDescripcionTarjeta(product.shortDescription);
    if (short.isNotEmpty) return short;

    final long = _limpiarDescripcionTarjeta(product.description);
    if (long.isNotEmpty) return long;

    return '';
  }

  String _limpiarDescripcionTarjeta(String value) {
    final raw = value.trim();
    if (raw.isEmpty) return '';

    final normalizedRaw = raw.toLowerCase().trim();
    if (normalizedRaw == 'sin descripción' ||
        normalizedRaw == 'sin descripcion' ||
        normalizedRaw == 'sin descripción detallada' ||
        normalizedRaw == 'sin descripcion detallada') {
      return '';
    }

    // Solo presentación: WooCommerce sigue guardando el texto original.
    // Cada elemento HTML (lista/párrafo/salto) se presenta separado por punto.
    // Algunos textos antiguos llegan ya pegados; se corrigen únicamente
    // uniones técnicas inequívocas, sin tocar números como 1/1.8 o 802.3at.
    final separated = raw
        .replaceAll(
          RegExp(r'<br\b[^>]*>', caseSensitive: false), '\n')
        .replaceAll(
          RegExp(r'</(?:li|p|div|tr|h[1-6])\s*>', caseSensitive: false),
          '\n',
        )
        .replaceAll(
          RegExp(r'<(?:li|p|div|tr|h[1-6])(?:\s[^>]*)?>',
              caseSensitive: false),
          '\n',
        )
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#039;', "'")
        .replaceAll('&#8211;', '-')
        .replaceAll('&#8243;', '"')
        .replaceAll('&ndash;', '-')
        .replaceAll('&mdash;', '-')
        .replaceAll(RegExp(r'&[^;]+;'), ' ')
        // Ejemplos reales: carrilesResolución, 1520Sensor,
        // mmIR integrado, mLTE/GPS y tráficoPoE.
        .replaceAllMapped(
          RegExp(
            r'([a-záéíóúñ0-9"”″])(?=(?:Resolución|Sensor|Lente|IR integrado|LTE/GPS|PoE)\b)',
          ),
          (match) => '${match.group(1)}\n',
        )
        // Otro caso real: «512 GB140 dB» son dos características.
        .replaceAllMapped(
          RegExp(r'(GB)(?=\d{2,3}\s*dB\b)', caseSensitive: false),
          (match) => '${match.group(1)}\n',
        );

    return separated
        .split('\n')
        .map((line) => line
            .replaceAll(RegExp(r'^\s*[•\-*–—·]+\s*'), '')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim())
        .where((line) => line.isNotEmpty)
        .map((line) => RegExp(r'[.!?;:]$').hasMatch(line) ? line : '$line.')
        // Una característica por línea: no volver a pegarlas en un párrafo.
        .join('\n')
        .trim();
  }

  bool get _bajoConsulta => widget.p.isUnderConsultation;
  bool get _tieneStock => widget.p.hasStock;
  int get _maxCantidadCompra => widget.p.maxPurchaseQty;
  int get _cantidadSegura {
    if (!widget.p.canAddToCart) return 0;
    if (_maxCantidadCompra <= 0) return cantidad;
    return cantidad.clamp(1, _maxCantidadCompra).toInt();
  }

  int get _cantidadPresupuestoSegura {
    final selectedQty = cantidad < 1 ? 1 : cantidad;
    final internalQty =
        widget.p.generalStockQuantity + widget.p.murciaStockQuantity;

    // El botón de presupuesto no debe fallar solo porque el stock interno
    // General/Murcia venga a 0 si el producto viene marcado como presupuestable.
    if (widget.p.maxPurchaseQty > 0) {
      return selectedQty.clamp(1, widget.p.maxPurchaseQty).toInt();
    }
    if (internalQty > 0) {
      return selectedQty.clamp(1, internalQty).toInt();
    }
    if (widget.p.stockQuantity > 0) {
      return selectedQty.clamp(1, widget.p.stockQuantity).toInt();
    }

    return selectedQty;
  }

  bool get _puedeComprar => widget.p.canAddToCart && _cantidadSegura > 0;
  bool get _puedeAnadirPresupuesto =>
      widget.p.canRequestQuote && !_isAddingToQuote;
  bool get _puedeCambiarCantidad =>
      widget.p.canAddToCart || widget.p.canRequestQuote;

  void _goToQuotesKeepingTabs() {
    if (widget.onGoQuotes != null) {
      widget.onGoQuotes!();
      return;
    }
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Producto añadido al presupuesto'),
        backgroundColor: AppColors.primary,
        duration: Duration(seconds: 1),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final precio = _precioDouble(widget.p);
    final precioAnteriorPromo = widget.p.verifiedPromotionRegularPrice;
    final etiquetaPromo = widget.p.verifiedPromotionPercentLabel;
    final canViewStockDetails = ref
        .watch(_canViewStockDetailsProvider)
        .maybeWhen(data: (value) => value, orElse: () => false);
    final descripcionTarjeta = _descripcionTarjeta(widget.p);

    return RepaintBoundary(
      child: Container(
        margin: const EdgeInsets.only(bottom: 0),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: const Color(0xFFE7E7E7)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.04),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (context) => ProductDetailScreen(
                        product: widget.p,
                        onGoCart: widget.onGoCart,
                        onGoQuotes: widget.onGoQuotes,
                        contextCategoryName: widget.categoryName,
                      ),
                    ),
                  );
                },
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Hero(
                      tag: 'prod_${widget.p.id}',
                      child: ProductImage(
                        p: widget.p,
                        firebase: widget.firebase,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.p.name,
                            style: const TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w900,
                              color: AppColors.textPrimary,
                              height: 1.17,
                            ),
                          ),
                          if (widget.p.sku.trim().isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              'REF: ${widget.p.sku.trim()}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 10.6,
                                color: Color(0xFF667085),
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.15,
                              ),
                            ),
                          ],
                          if (canViewStockDetails) ...[
                            const SizedBox(height: 6),
                            _StockDetailsText(
                              product: widget.p,
                              hasStock: _tieneStock,
                            ),
                          ],
                          if (descripcionTarjeta.isNotEmpty) ...[
                            const SizedBox(height: 7),
                            LayoutBuilder(
                              builder: (context, constraints) {
                                const descriptionStyle = TextStyle(
                                  fontSize: 11.4,
                                  color: Color(0xFF6B7280),
                                  height: 1.4,
                                  fontWeight: FontWeight.w500,
                                );

                                final textPainter = TextPainter(
                                  text: TextSpan(
                                    text: descripcionTarjeta,
                                    style: descriptionStyle,
                                  ),
                                  maxLines: 2,
                                  textDirection: Directionality.of(context),
                                )..layout(maxWidth: constraints.maxWidth);

                                final necesitaVerMas =
                                    textPainter.didExceedMaxLines;

                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      descripcionTarjeta,
                                      maxLines: _descripcionExpandida
                                          ? null
                                          : 2,
                                      overflow: _descripcionExpandida
                                          ? TextOverflow.visible
                                          : TextOverflow.ellipsis,
                                      style: descriptionStyle,
                                    ),
                                    if (necesitaVerMas ||
                                        _descripcionExpandida) ...[
                                      const SizedBox(height: 2),
                                      GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: () {
                                          setState(() {
                                            _descripcionExpandida =
                                                !_descripcionExpandida;
                                          });
                                        },
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 2,
                                          ),
                                          child: Text(
                                            _descripcionExpandida
                                                ? 'Ver menos'
                                                : 'Ver más',
                                            style: const TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w800,
                                              color: AppColors.primary,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                );
                              },
                            ),
                          ],
                          const SizedBox(height: 10),
                          LayoutBuilder(
                            builder: (context, priceConstraints) {
                              final compactPriceRow =
                                  priceConstraints.maxWidth < 300;

                              final priceWidget = Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (precioAnteriorPromo != null) ...[
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 3,
                                      crossAxisAlignment: WrapCrossAlignment.center,
                                      children: [
                                        Text(
                                          _formatearPrecioCompleto(precioAnteriorPromo),
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: Color(0xFF6B7280),
                                            decoration: TextDecoration.lineThrough,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        if (etiquetaPromo != null)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFFDEBEC),
                                              borderRadius: BorderRadius.circular(7),
                                            ),
                                            child: Text(
                                              etiquetaPromo,
                                              style: const TextStyle(
                                                color: AppColors.primary,
                                                fontWeight: FontWeight.w800,
                                                fontSize: 11,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 3),
                                  ],
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      _formatearPrecioCompleto(precio),
                                      maxLines: 1,
                                      softWrap: false,
                                      style: TextStyle(
                                        fontSize: precio > 0 ? 22 : 18,
                                        fontWeight: FontWeight.w900,
                                        color: AppColors.primary,
                                        fontFamily: 'Oswald',
                                        height: 1,
                                      ),
                                    ),
                                  ),
                                ],
                              );

                              final chips = <Widget>[
                                _stockChip(),
                                if (_tieneStock && !_bajoConsulta)
                                  _shippingChip(),
                              ];

                              if (compactPriceRow) {
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SizedBox(
                                      width: double.infinity,
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: priceWidget,
                                      ),
                                    ),
                                    const SizedBox(height: 7),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 5,
                                      children: chips,
                                    ),
                                  ],
                                );
                              }

                              return Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Expanded(
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: priceWidget,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 5,
                                    children: chips,
                                  ),
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  _quantitySelector(),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SizedBox(
                      height: 44,
                      child: ElevatedButton.icon(
                        onPressed: _puedeComprar
                            ? () {
                                final qty = _cantidadSegura;
                                ref
                                    .read(cartProvider.notifier)
                                    .addProduct(widget.p, qty);
                                ScaffoldMessenger.of(context).clearSnackBars();
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      '$qty x ${widget.p.name} añadido al carrito',
                                    ),
                                    backgroundColor: AppColors.primary,
                                    duration: const Duration(seconds: 1),
                                    behavior: SnackBarBehavior.floating,
                                  ),
                                );
                              }
                            : null,
                        icon: Icon(
                          _puedeComprar
                              ? Icons.shopping_cart_outlined
                              : Icons.block_rounded,
                          size: 17,
                          color: Colors.white,
                        ),
                        label: Text(
                          _bajoConsulta
                              ? 'BAJO CONSULTA'
                              : (_tieneStock
                                    ? 'AÑADIR CARRITO'
                                    : 'SIN EXISTENCIAS'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.2,
                            color: Colors.white,
                            fontFamily: 'Oswald',
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _puedeComprar
                              ? AppColors.primary
                              : Colors.grey.shade400,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                height: 42,
                child: OutlinedButton.icon(
                  onPressed: _puedeAnadirPresupuesto
                      ? () => _addToQuote(widget.p)
                      : null,
                  icon: _isAddingToQuote
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.primary,
                          ),
                        )
                      : Icon(
                          _puedeAnadirPresupuesto
                              ? Icons.description_outlined
                              : Icons.block_rounded,
                          size: 17,
                        ),
                  label: Text(
                    _isAddingToQuote
                        ? 'AÑADIENDO...'
                        : _puedeAnadirPresupuesto
                        ? 'AÑADIR AL PRESUPUESTO'
                        : 'NO PRESUPUESTAR',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11.8,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.2,
                      fontFamily: 'Oswald',
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: _puedeAnadirPresupuesto
                        ? Colors.white
                        : Colors.grey.shade100,
                    foregroundColor: AppColors.textPrimary,
                    disabledForegroundColor: Colors.grey.shade500,
                    side: BorderSide(
                      color: _puedeAnadirPresupuesto
                          ? const Color(0xFFD9DEE7)
                          : Colors.grey.shade300,
                      width: 1.2,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _quantitySelector() {
    return Opacity(
      opacity: _puedeCambiarCantidad ? 1.0 : 0.55,
      child: Container(
        height: 44,
        decoration: BoxDecoration(
          color: const Color(0xFFF8F9FB),
          border: Border.all(color: const Color(0xFFE1E4EA)),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _qtyBtn(Icons.remove, _puedeCambiarCantidad && cantidad > 1, () {
              if (cantidad > 1) {
                setState(() => cantidad--);
              }
            }),
            SizedBox(
              width: 34,
              child: Text(
                '$cantidad',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                  color: _puedeCambiarCantidad
                      ? AppColors.textPrimary
                      : Colors.grey,
                ),
              ),
            ),
            _qtyBtn(
              Icons.add,
              _puedeCambiarCantidad &&
                  (_maxCantidadCompra <= 0 || cantidad < _maxCantidadCompra),
              () {
                if (_maxCantidadCompra <= 0 || cantidad < _maxCantidadCompra) {
                  setState(() => cantidad++);
                }
              },
              isPrimary: _puedeCambiarCantidad,
            ),
          ],
        ),
      ),
    );
  }

  Widget _stockChip() {
    final Color bgColor = _bajoConsulta
        ? const Color(0xFFFFF7ED)
        : _tieneStock
        ? const Color(0xFFEAF7EE)
        : const Color(0xFFFDECEC);
    final Color textColor = _bajoConsulta
        ? const Color(0xFFC2410C)
        : _tieneStock
        ? const Color(0xFF218047)
        : const Color(0xFFC62828);
    final label = _bajoConsulta
        ? 'Bajo consulta'
        : _tieneStock
        ? 'Disponible'
        : 'Sin Existencias';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: textColor.withOpacity(0.18)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(color: textColor, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              color: textColor,
              fontWeight: FontWeight.w800,
              height: 1,
            ),
          ),
        ],
      ),
    );
  }

  Widget _shippingChip() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFFF8F9FB),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0xFFD9DEE7)),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.local_shipping_outlined,
            size: 12,
            color: AppColors.textPrimary,
          ),
          SizedBox(width: 4),
          Text(
            'Envío 24-48h',
            style: TextStyle(
              fontSize: 9.4,
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w800,
              height: 1,
            ),
          ),
        ],
      ),
    );
  }

  Widget _qtyBtn(
    IconData icon,
    bool enabled,
    VoidCallback onTap, {
    bool isPrimary = false,
  }) {
    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: SizedBox(
        width: 34,
        height: 42,
        child: Icon(
          icon,
          size: 17,
          color: enabled
              ? (isPrimary ? AppColors.primary : Colors.black87)
              : Colors.grey.shade400,
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // AÑADIR AL PRESUPUESTO
  // ═══════════════════════════════════════════════════════════════

  Future<void> _addToQuote(Product product) async {
    if (_isAddingToQuote) return;
    if (product.id == 0) return;

    if (!product.canRequestQuote) {
      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('No se puede añadir "${product.name}" al presupuesto.'),
          backgroundColor: Colors.orange.shade700,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }

    final calculatedQty = _cantidadPresupuestoSegura;
    final qty = calculatedQty > 0 ? calculatedQty : 1;

    final precio = _precioDouble(product);

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => QuoteSelectionDialog(
        productName: product.name,
        productId: product.id,
        price: precio,
        quantity: qty,
      ),
    );

    if (result == null || !mounted) return;

    setState(() => _isAddingToQuote = true);

    try {
      final action = result['action']?.toString() ?? '';
      final notifier = ref.read(localQuotesProvider.notifier);
      String mensaje = '';

      if (action == 'crear_y_anadir') {
        final nombre = result['nombre']?.toString().trim() ?? '';
        final orderId = DateTime.now().millisecondsSinceEpoch.toString();
        final nombreFinal = nombre.isNotEmpty
            ? nombre
            : 'Presupuesto #$orderId';

        await notifier.crearPresupuesto(orderId: orderId, nombre: nombreFinal);

        await notifier.anadirItem(
          orderId: orderId,
          item: LocalQuoteItem(
            productId: product.id,
            productName: product.name,
            quantity: qty,
            price: precio,
          ),
        );

        mensaje = '$qty x ${product.name} añadido a "$nombreFinal"';
      } else if (action == 'anadir_existente') {
        final orderId = result['orderId']?.toString() ?? '';
        final nombre = result['nombre']?.toString() ?? 'presupuesto';

        if (orderId.isEmpty) {
          throw Exception(
            'No se pudo identificar el presupuesto seleccionado.',
          );
        }

        await notifier.anadirItem(
          orderId: orderId,
          item: LocalQuoteItem(
            productId: product.id,
            productName: product.name,
            quantity: qty,
            price: precio,
          ),
        );

        mensaje = '$qty x ${product.name} añadido a "$nombre"';
      }

      if (!mounted) return;

      if (mensaje.isNotEmpty) {
        ScaffoldMessenger.of(context).clearSnackBars();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(mensaje),
            backgroundColor: Colors.green.shade700,
            duration: const Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
            action: SnackBarAction(
              label: 'VER',
              textColor: Colors.white,
              onPressed: _goToQuotesKeepingTabs,
            ),
          ),
        );
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Error en _addToQuote: $e');
      }

      if (mounted) {
        ScaffoldMessenger.of(context).clearSnackBars();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error: $e'),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isAddingToQuote = false);
      }
    }
  }
}

class _StockDetailsText extends StatelessWidget {
  final Product product;
  final bool hasStock;

  const _StockDetailsText({required this.product, required this.hasStock});

  @override
  Widget build(BuildContext context) {
    final cleanDetails = product.stockDetailsText?.trim();
    if (cleanDetails == null || cleanDetails.isEmpty) {
      return const SizedBox.shrink();
    }

    const textColor = Color(0xFF1565C0);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xFFF3F8FF),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFBFD7F2)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.inventory_2_outlined, size: 13, color: textColor),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              'Stock: $cleanDetails',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.8,
                color: textColor,
                fontWeight: FontWeight.w800,
                height: 1.2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProductBrandLogo extends StatelessWidget {
  final Product product;

  const _ProductBrandLogo({required this.product});

  @override
  Widget build(BuildContext context) {
    final brand = product.brandName?.trim() ?? '';
    final assetPath = _productBrandAssetPath(brand);

    if (brand.isEmpty || assetPath == null || assetPath.isEmpty) {
      return const SizedBox.shrink();
    }

    return SizedBox(
      width: 100,
      height: 30,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: 100,
            maxHeight: 30,
            minHeight: 28,
          ),
          child: Image.asset(
            assetPath,
            fit: BoxFit.contain,
            alignment: Alignment.center,
            filterQuality: FilterQuality.high,
            errorBuilder: (_, __, ___) => const SizedBox.shrink(),
          ),
        ),
      ),
    );
  }
}

String _productBrandKey(String value) {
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
      .replaceAll(RegExp(r'[^a-z0-9]+'), '');
}

String _productCanonicalBrandKey(String value) {
  final key = _productBrandKey(value);

  if (key.contains('hiwatch')) return 'hiwatch';
  if (key == 'hickvision') return 'hikvision';
  if (key == 'ajaxsystem') return 'ajax';
  if (key == 'tplinksystems') return 'tplink';
  if (key == 'dmtechsecurity') return 'dmtech';
  if (key == 'centuryc') return 'century';
  if (key == 'visionic') return 'visonic';
  if (key == 'secury360') return 'security360';
  if (key == 'zkteko') return 'zkteco';
  if (key == 'mci') return 'mci';
  if (key == 'mcipro') return 'mcipro';
  if (key == 'evolveextended' ||
      key == 'evolve' ||
      key == 'evolvextender' ||
      key == 'evolvextendermobilesecuritybox')
    return 'evolveextended';
  if (key == 'assaabloy' || key == 'tesaassaabloy') return 'tesaassaabloy';
  if (key == 'uniview') return 'unv';
  return key;
}

String? _productBrandAssetPath(String brandName) {
  final key = _productCanonicalBrandKey(brandName);

  const exact = <String, String>{
    'ajax': 'assets/brands/Ajax_system.png',
    'anviz': 'assets/brands/Anviz.png',
    'aiscan': 'assets/brands/AISCAN.png',
    'amc': 'assets/brands/AMC.png',
    'assaabloy': 'assets/brands/Tesa-assa-abloy.webp',
    'tesaassaabloy': 'assets/brands/Tesa-assa-abloy.webp',
    'bewave': 'assets/brands/BEWAVE.png',
    'byfog': 'assets/brands/BYFOG.png',
    'century': 'assets/brands/CENTURY.png',
    'dahua': 'assets/brands/Dahua.png',
    'defendertech': 'assets/brands/defendertech.png',
    'dji': 'assets/brands/DJI.png',
    'dmtech': 'assets/brands/DMTECH.png',
    'evolve': 'assets/brands/Evolve.png',
    'evolveextended': 'assets/brands/Evolve.png',
    'evolvextender': 'assets/brands/Evolve.png',
    'ezviz': 'assets/brands/Ezviz.png',
    'hectronica': 'assets/brands/HECTRONICA.png',
    'hikvision': 'assets/brands/HIKVISION.png',
    'hiwatch': 'assets/brands/HIWATCH.png',
    'hysoon': 'assets/brands/HYSOON.png',
    'imou': 'assets/brands/IMOU.png',
    'ipcom': 'assets/brands/IPCOM.png',
    'jadebird': 'assets/brands/Jade-bird.webp',
    'johnsoncontrols': 'assets/brands/Johnson-Controls.png',
    'ksenia': 'assets/brands/Ksenia.png',
    'llenari': 'assets/brands/LLenari.png',
    'mci': 'assets/brands/MCI.png',
    'mcipro': 'assets/brands/MCI_pro.png',
    'mobotix': 'assets/brands/MOBOTIX.png',
    'optex': 'assets/brands/optex.png',
    'paradox': 'assets/brands/Paradox.png',
    'powersafe': 'assets/brands/POWER-SAFE.png',
    'pyronix': 'assets/brands/pyronix.png',
    'qolsys': 'assets/brands/Qolsys.png',
    'rbtec': 'assets/brands/rbtec.png',
    'satel': 'assets/brands/Satel.png',
    'seagate': 'assets/brands/seagate.png',
    'security360': 'assets/brands/SECURITY360.png',
    'secury360': 'assets/brands/SECURITY360.png',
    'softguard': 'assets/brands/SoftGuard.png',
    'teletek': 'assets/brands/TELETEK.png',
    'tenda': 'assets/brands/Tenda.png',
    'toa': 'assets/brands/TOA.png',
    'tplink': 'assets/brands/TPLINK.png',
    'trikdis': 'assets/brands/trikdis.png',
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
    'yale': 'assets/brands/Yale.png',
    'zkteco': 'assets/brands/Zkteco.png',
    'zte': 'assets/brands/zte.png',
  };

  if (exact.containsKey(key)) return exact[key];

  for (final entry in exact.entries) {
    if (key.contains(entry.key) || entry.key.contains(key)) {
      return entry.value;
    }
  }
  return null;
}

class ProductImage extends StatelessWidget {
  final Product p;
  final FirebaseService firebase;

  const ProductImage({super.key, required this.p, required this.firebase});

  @override
  Widget build(BuildContext context) {
    final hasBrand = (p.brandName?.trim() ?? '').isNotEmpty;

    return SizedBox(
      width: 100,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 96,
            height: 96,
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: ColoredBox(
                color: Colors.white,
                child: CachedNetworkImage(
                  imageUrl: p.imageUrl,
                  fit: BoxFit.contain,
                  cacheManager: ImageCacheService.cacheManager,
                  memCacheWidth: 192,
                  memCacheHeight: 192,
                  cacheKey: p.imageUrl,
                  placeholder: (_, _) => const ColoredBox(color: Colors.white),
                  errorWidget: (_, _, _) => const Icon(
                    Icons.broken_image,
                    color: Colors.grey,
                    size: 30,
                  ),
                  fadeOutDuration: const Duration(milliseconds: 150),
                  fadeInDuration: const Duration(milliseconds: 150),
                ),
              ),
            ),
          ),
          if (hasBrand) ...[
            const SizedBox(height: 2),
            _ProductBrandLogo(product: p),
          ],
        ],
      ),
    );
  }
}
