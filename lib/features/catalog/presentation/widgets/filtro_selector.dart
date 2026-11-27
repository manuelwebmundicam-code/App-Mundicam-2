import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mundicam/core/cache/catalog_filter_snapshot_cache.dart';
import 'package:mundicam/core/network/api_service.dart';
import 'package:mundicam/features/catalog/data/models/producto.dart';
import 'package:mundicam/features/catalog/presentation/providers/filter_provider.dart';
import 'package:mundicam/shared/theme/app_theme.dart';

class FiltroSelector extends ConsumerStatefulWidget {
  final int parentCategoryId;
  final String categoryName;
  final List<Product> productosEnPantalla;
  /// Evita competir con la primera carga de productos comerciales.
  final bool loadEnabled;
  final int? lockedBrandId;
  final String? lockedBrandName;
  final VoidCallback? onApplyFilters;

  const FiltroSelector({
    super.key,
    required this.parentCategoryId,
    required this.categoryName,
    required this.productosEnPantalla,
    this.loadEnabled = true,
    this.lockedBrandId,
    this.lockedBrandName,
    this.onApplyFilters,
  });

  @override
  ConsumerState<FiltroSelector> createState() => _FiltroSelectorState();
}

class _FiltroSelectorState extends ConsumerState<FiltroSelector> {
  final ApiService _apiService = ApiService();

  // QA: ampliar la reutilización de opciones de filtros al reabrir el panel.
  // Las claves siguen separadas por usuario, rol, categoría, marca y búsqueda.
  // Se puede volver a 3 min con --dart-define=MUNDICAM_FILTER_CACHE_MINUTES=3.
  static const int _configuredCacheTtlMinutes = int.fromEnvironment(
    'MUNDICAM_FILTER_CACHE_MINUTES',
    defaultValue: 15,
  );
  static const Duration _cacheTtl = Duration(
    minutes: _configuredCacheTtlMinutes >= 1 &&
            _configuredCacheTtlMinutes <= 30
        ? _configuredCacheTtlMinutes
        : 3,
  );
  static const int _maxCacheEntries = 60;
  static final Map<String, _FilterDataCacheEntry> _filterCache = {};

  bool _loading = true;
  String? _error;
  List<CatalogFilterGroup> _availableFilterGroups = [];
  int _loadToken = 0;
  Timer? _hourlyCheckTimer;
  DateTime? _nextFilterCheckAt;
  late MundiFilters _draftFilters;
  bool _applyingFiltersAndClosing = false;

  bool get _hasLockedBrand =>
      (widget.lockedBrandId ?? 0) > 0 &&
      (widget.lockedBrandName ?? '').trim().isNotEmpty;

  MundiFilters _withLockedBrand(MundiFilters filters) {
    if (!_hasLockedBrand) return filters;
    return filters.copyWith(
      brand: widget.lockedBrandName!.trim(),
      brandId: widget.lockedBrandId,
    );
  }

  @override
  void initState() {
    super.initState();
    _draftFilters = _withLockedBrand(ref.read(productFilterProvider));
    // Refresh only the currently-open category. No ten-category HTTP storm,
    // and no execution while this page is not active.
    _hourlyCheckTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) {
        final due = _nextFilterCheckAt;
        if (!mounted || !widget.loadEnabled || _loading || due == null ||
            DateTime.now().isBefore(due)) return;
        // Never create overlapping scheduled requests after connectivity loss.
        _nextFilterCheckAt = DateTime.now().add(const Duration(minutes: 5));
        _loadFilterData(forceRefresh: true);
      },
    );
    if (widget.loadEnabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadFilterData();
      });
    }
  }

  @override
  void dispose() {
    _hourlyCheckTimer?.cancel();
    _loadToken++;
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant FiltroSelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Al navegar entre subcategorías nunca enseñar opciones del contexto
    // anterior mientras la petición de la categoría nueva está pendiente.
    final scopeChanged =
        oldWidget.parentCategoryId != widget.parentCategoryId ||
        oldWidget.lockedBrandId != widget.lockedBrandId ||
        oldWidget.lockedBrandName != widget.lockedBrandName;
    if (scopeChanged) {
      _nextFilterCheckAt = null;
      _loadToken++; // invalida cualquier respuesta de la categoría anterior
      _availableFilterGroups = const <CatalogFilterGroup>[];
      _loading = true;
      _error = null;
      _draftFilters = _withLockedBrand(ref.read(productFilterProvider));
    }
    if (widget.loadEnabled && (scopeChanged || !oldWidget.loadEnabled)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadFilterData();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<MundiFilters>(productFilterProvider, (previous, next) {
      if (_applyingFiltersAndClosing) {
        return;
      }

      if (previous != next) {
        // La API de facetas solo depende de categoría, marca y búsqueda.
        // Orden y atributos seleccionados afectan al listado, no a
        // la consulta de opciones de filtros: evitar HTTP innecesario.
        final needsNewOptions = previous == null ||
            _buildCacheKey(_withLockedBrand(previous)) !=
                _buildCacheKey(_withLockedBrand(next));
        setState(() {
          _draftFilters = _withLockedBrand(next);
        });
        if (widget.loadEnabled && needsNewOptions) _loadFilterData();
      }
    });

    final filtroState = _draftFilters;
    final groupsToShow = _availableFilterGroups;
    final hasError = _error != null;
    final hasGroups = _availableFilterGroups.isNotEmpty;

    return Drawer(
      width: MediaQuery.of(context).size.width * 0.92,
      backgroundColor: const Color(0xFFF4F7FB),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(left: Radius.circular(28)),
      ),
      child: SafeArea(
        child: Column(
          children: [
            _header(filtroState),
            Expanded(
              child: RefreshIndicator(
                color: AppColors.primary,
                onRefresh: () => _loadFilterData(forceRefresh: true),
                // Renderizado perezoso de grupos: evita crear cientos de
                // filas de atributos al abrir o actualizar el panel.
                child: ListView.builder(
                  physics: const AlwaysScrollableScrollPhysics(
                    parent: BouncingScrollPhysics(),
                  ),
                  padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
                  itemCount: (hasError ? 1 : 0) +
                      (hasGroups && groupsToShow.isNotEmpty
                          ? groupsToShow.length
                          : 1),
                  itemBuilder: (context, index) {
                    if (hasError && index == 0) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _errorCard(_error!),
                      );
                    }
                    final groupIndex = index - (hasError ? 1 : 0);
                    if (!hasGroups) {
                      return _sectionCard(
                        title: 'Filtros',
                        icon: Icons.tune_rounded,
                        showHeader: !_loading,
                        child: _loading
                            ? _loadingBox('Cargando filtros de la web...')
                            : _emptyInfo(
                                'No hay filtros compatibles en este contexto.',
                                Icons.info_outline,
                              ),
                      );
                    }
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _buildFilterGroupCard(groupsToShow[groupIndex]),
                    );
                  },
                ),
              ),
            ),
            _bottomButtons(filtroState),
          ],
        ),
      ),
    );
  }

  bool _canPersistCategory(MundiFilters filters) {
    return filters.search.trim().isEmpty &&
        (filters.brandId ?? 0) <= 0 &&
        filters.brand.trim().isEmpty &&
        CatalogFilterSnapshotCache.canStore(
          scope: _apiService.catalogFilterSnapshotScope,
          categoryId: widget.parentCategoryId,
        );
  }

  static List<Map<String, dynamic>> _encodeFilterGroups(
    List<CatalogFilterGroup> groups,
  ) =>
      groups.map((group) => <String, dynamic>{
        'key': group.key,
        'title': group.title,
        'taxonomy': group.taxonomy,
        'attribute_id': group.attributeId,
        'options': group.options
            .map((option) => <String, dynamic>{
                  'id': option.id,
                  'name': option.name,
                  'slug': option.slug,
                  'count': option.count,
                })
            .toList(),
      }).toList();

  static List<CatalogFilterGroup> _decodeFilterGroups(
    List<Map<String, dynamic>> groups,
  ) {
    final result = <CatalogFilterGroup>[];
    for (final group in groups) {
      final rawOptions = group['options'] as List;
      final options = rawOptions.map((raw) {
        final option = Map<String, dynamic>.from(raw as Map);
        return CatalogFilterOption(
          id: option['id'] as int,
          name: option['name'] as String,
          slug: option['slug']?.toString() ?? '',
          count: option['count'] as int,
        );
      }).toList();
      result.add(CatalogFilterGroup(
        key: group['key']?.toString() ?? '',
        title: group['title'] as String,
        taxonomy: group['taxonomy'] as String,
        attributeId: (group['attribute_id'] as num?)?.toInt() ?? 0,
        options: options,
      ));
    }
    return result;
  }

  Future<void> _loadFilterData({
    bool forceRefresh = false,
  }) async {
    final requestToken = ++_loadToken;
    // El token puede estar todavía cargándose desde disco al arrancar.
    final hasSession = await _apiService.hasStoredAppSession();
    if (!mounted || requestToken != _loadToken) return;
    if (!hasSession) {
      setState(() {
        _loading = false;
        _error = 'Inicia sesión para ver tus filtros comerciales.';
        _availableFilterGroups = const <CatalogFilterGroup>[];
      });
      return;
    }
    final filters = _withLockedBrand(ref.read(productFilterProvider));
    final cacheKey = _buildCacheKey(filters);
    final watch = Stopwatch()..start();

    if (!forceRefresh) {
      // Solo diagnóstico: nunca registrar la clave completa ni datos B2B.
      final previousEntry = _filterCache[cacheKey];
      final expired = previousEntry != null && !previousEntry.isValid;
      final otherContext = _filterCache.keys.any(
        (key) => key.contains('|cat:${widget.parentCategoryId}|'),
      );
      final cached = _readCache(cacheKey);
      if (kDebugMode) {
        debugPrint(
          'MUNDICAM_FILTER_CACHE category=${widget.parentCategoryId} '
          'status=${cached != null ? 'hit' : expired ? 'expired' : otherContext ? 'context_changed' : 'cold'} '
          'entries=${_filterCache.length}',
        );
      }
      if (cached != null) {
        if (!mounted || requestToken != _loadToken) return;
        setState(() {
          _availableFilterGroups = _hasLockedBrand
              ? cached.availableFilterGroups.where((group) => !_isBrandGroup(group)).toList()
              : cached.availableFilterGroups;
          _loading = false;
          _error = null;
        });
        return;
      }
    }

    CatalogFilterSnapshot? localSnapshot;
    final localScope = _apiService.catalogFilterSnapshotScope;
    final canPersist = _canPersistCategory(filters);
    if (!canPersist) _nextFilterCheckAt = null;
    if (!forceRefresh && canPersist) {
      localSnapshot = await CatalogFilterSnapshotCache.read(
        scope: localScope,
        categoryId: widget.parentCategoryId,
      );
      if (!mounted || requestToken != _loadToken ||
          cacheKey != _buildCacheKey(
              _withLockedBrand(ref.read(productFilterProvider)))) {
        return;
      }
      if (localSnapshot != null) {
        _nextFilterCheckAt = localSnapshot.checkedAt.add(
          CatalogFilterSnapshotCache.checkEvery,
        );
        final visible = _decodeFilterGroups(localSnapshot.groups);
        _writeCache(cacheKey, _FilterDataCacheEntry(
          availableFilterGroups: visible,
          createdAt: DateTime.now(),
        ));
        setState(() {
          _availableFilterGroups = visible;
          _loading = false;
          _error = null;
        });
        if (kDebugMode) {
          debugPrint('MUNDICAM_FILTER_DISK_CACHE category=' +
              widget.parentCategoryId.toString() + ' status=hit refresh_due=' +
              localSnapshot.needsCheck.toString());
        }
        if (!localSnapshot.needsCheck) return;
        _nextFilterCheckAt = DateTime.now().add(const Duration(minutes: 5));
      }
    }

    if (mounted && requestToken == _loadToken) {
      setState(() {
        // Refresh expired metadata in the background without hiding options.
        _loading = _availableFilterGroups.isEmpty;
        _error = null;
      });
    }

    try {
      final search = filters.search.trim();
      final effectiveSearch = search.isEmpty ? null : search;

      // Primera carga: no usamos timeout corto aquí.
      // La primera vez WooCommerce tiene que cargar términos de varios atributos
      // y puede tardar más que en un refresh posterior. Si cortamos a los pocos
      // segundos, aparece el mensaje de error aunque la API termine respondiendo.
      final groups = await _apiService.getCatalogFiltersForCategory(
        categoryId: widget.parentCategoryId,
        brandId: filters.brandId,
        search: effectiveSearch,
        forceRefresh: forceRefresh || localSnapshot?.needsCheck == true,
        reportErrors: true,
      );


      final visibleGroups = _hasLockedBrand
          ? groups.where((group) => !_isBrandGroup(group)).toList()
          : groups;

      final cacheEntry = _FilterDataCacheEntry(
        availableFilterGroups: visibleGroups,
        createdAt: DateTime.now(),
      );

      // Una consulta antigua no debe volver a introducir filtros de otra
      // categoría, cuenta o marca después de una navegación rápida.
      if (!mounted || requestToken != _loadToken ||
          cacheKey != _buildCacheKey(_withLockedBrand(ref.read(productFilterProvider)))) return;
      _writeCache(cacheKey, cacheEntry);
      if (canPersist) {
        _nextFilterCheckAt = DateTime.now().add(
          CatalogFilterSnapshotCache.checkEvery,
        );
      }

      var groupsChanged = true;
      if (canPersist) {
        try {
          final newPayload = _encodeFilterGroups(visibleGroups);
          final previous = localSnapshot ??
              await CatalogFilterSnapshotCache.read(
                scope: localScope,
                categoryId: widget.parentCategoryId,
              );
          groupsChanged = previous == null ||
              jsonEncode(previous.groups) != jsonEncode(newPayload);
          if (mounted && requestToken == _loadToken &&
              cacheKey == _buildCacheKey(
                  _withLockedBrand(ref.read(productFilterProvider)))) {
            await CatalogFilterSnapshotCache.write(
              scope: localScope,
              categoryId: widget.parentCategoryId,
              groups: groupsChanged ? newPayload : previous!.groups,
              originalSavedAt: groupsChanged ? null : previous!.savedAt,
            );
          }
        } catch (error) {
          // Disk issues never prevent authenticated filter delivery.
          if (kDebugMode) {
            debugPrint('MUNDICAM_FILTER_DISK_CACHE category=' +
                widget.parentCategoryId.toString() + ' status=write_failed');
          }
        }
      }

      if (!mounted || requestToken != _loadToken ||
          cacheKey != _buildCacheKey(
              _withLockedBrand(ref.read(productFilterProvider)))) return;
      if (kDebugMode) {
        debugPrint('MUNDICAM_FILTER_CACHE_STORED category=' +
            widget.parentCategoryId.toString() + ' groups=' +
            visibleGroups.length.toString() + ' changed=' +
            groupsChanged.toString());
      }
      if (groupsChanged || _loading || _error != null) {
        setState(() {
          if (groupsChanged) _availableFilterGroups = visibleGroups;
          _loading = false;
          _error = null;
        });
      }

      if (kDebugMode) {
        debugPrint('MUNDICAM_FILTERS_TIMING '
            'category=${widget.parentCategoryId} elapsed_ms=${watch.elapsedMilliseconds} '
            'groups=${groups.length}');
      }
    } catch (e) {
      if (!mounted || requestToken != _loadToken) return;
      if (canPersist) {
        _nextFilterCheckAt = DateTime.now().add(const Duration(minutes: 5));
      }
      setState(() {
        _loading = false;
        // Keep previously authenticated options on transient server errors.
        if (localSnapshot == null && _availableFilterGroups.isEmpty) {
          _error = 'No se pudieron cargar los filtros.';
        }
      });
      if (kDebugMode) {
        debugPrint('❌ Error loading web filters: $e');
      }
    }
  }


  String _buildCacheKey(MundiFilters filters) {
    return [
      'user:${_apiService.catalogCacheIdentity}',
      'cat:${widget.parentCategoryId}',
      'brandId:${filters.brandId ?? 0}',
      'brand:${filters.brand.trim().toLowerCase()}',
      'search:${filters.search.trim().toLowerCase()}',
    ].join('|');
  }

  static _FilterDataCacheEntry? _readCache(String key) {
    final entry = _filterCache[key];
    if (entry == null) return null;
    if (!entry.isValid) {
      _filterCache.remove(key);
      return null;
    }
    return entry;
  }

  static void _writeCache(String key, _FilterDataCacheEntry entry) {
    _filterCache[key] = entry;
    if (_filterCache.length <= _maxCacheEntries) return;

    final entries = _filterCache.entries.toList()
      ..sort((a, b) => a.value.createdAt.compareTo(b.value.createdAt));
    final amountToRemove = _filterCache.length - _maxCacheEntries;

    for (final item in entries.take(amountToRemove)) {
      _filterCache.remove(item.key);
    }
  }

  void _toggleOption(CatalogFilterGroup group, CatalogFilterOption option) {
    if (option.id <= 0 || option.name.trim().isEmpty) return;

    // Cambio local dentro del drawer: no tocamos el provider global hasta
    // pulsar "Ver productos". Así se pueden marcar varios filtros sin
    // lanzar una recarga por cada clic.
    setState(() {
      if (_isBrandGroup(group)) {
        final isSelected = _draftFilters.brandId == option.id ||
            _draftFilters.brand.trim().toLowerCase() ==
                option.name.trim().toLowerCase();

        if (isSelected) {
          _draftFilters = _draftFilters.copyWith(
            brand: '',
            clearBrandId: true,
          );
        } else {
          _draftFilters = _draftFilters.copyWith(
            brand: option.name.trim(),
            brandId: option.id,
          );
        }
        return;
      }

      final cleanTaxonomy = group.taxonomy.trim();
      final cleanLabel = option.name.trim();
      if (cleanTaxonomy.isEmpty || cleanLabel.isEmpty) return;

      final currentTermId = _draftFilters.attributeTermIds[cleanTaxonomy];
      final nextTerms = Map<String, int>.from(_draftFilters.attributeTermIds);
      final nextLabels = Map<String, String>.from(_draftFilters.attributeLabels);
      final nextGroupLabels =
      Map<String, String>.from(_draftFilters.attributeGroupLabels);

      if (currentTermId == option.id) {
        nextTerms.remove(cleanTaxonomy);
        nextLabels.remove(cleanTaxonomy);
        nextGroupLabels.remove(cleanTaxonomy);
      } else {
        nextTerms[cleanTaxonomy] = option.id;
        nextLabels[cleanTaxonomy] = cleanLabel;
        nextGroupLabels[cleanTaxonomy] =
        group.title.trim().isEmpty ? cleanTaxonomy : group.title.trim();
      }

      _draftFilters = _draftFilters.copyWith(
        attributeTermIds: nextTerms,
        attributeLabels: nextLabels,
        attributeGroupLabels: nextGroupLabels,
      );
    });
  }

  void _clearGroup(CatalogFilterGroup group) {
    setState(() {
      if (_isBrandGroup(group)) {
        _draftFilters = _draftFilters.copyWith(
          brand: '',
          clearBrandId: true,
        );
        return;
      }

      final cleanTaxonomy = group.taxonomy.trim();
      if (cleanTaxonomy.isEmpty) return;

      final nextTerms = Map<String, int>.from(_draftFilters.attributeTermIds)
        ..remove(cleanTaxonomy);
      final nextLabels = Map<String, String>.from(_draftFilters.attributeLabels)
        ..remove(cleanTaxonomy);
      final nextGroupLabels =
      Map<String, String>.from(_draftFilters.attributeGroupLabels)
        ..remove(cleanTaxonomy);

      _draftFilters = _draftFilters.copyWith(
        attributeTermIds: nextTerms,
        attributeLabels: nextLabels,
        attributeGroupLabels: nextGroupLabels,
      );
    });
  }

  bool _isOptionSelected(
      MundiFilters filters,
      CatalogFilterGroup group,
      CatalogFilterOption option,
      ) {
    if (_isBrandGroup(group)) {
      return filters.brandId == option.id ||
          filters.brand.trim().toLowerCase() == option.name.trim().toLowerCase();
    }

    return filters.attributeTermIds[group.taxonomy] == option.id;
  }

  bool _isGroupSelected(MundiFilters filters, CatalogFilterGroup group) {
    if (_isBrandGroup(group)) {
      return filters.hasBrand;
    }

    return filters.attributeTermIds.containsKey(group.taxonomy);
  }


  void _limpiarFiltros() {
    setState(() {
      final currentOrder = _draftFilters.orderBy;
      _draftFilters = _hasLockedBrand
          ? MundiFilters(
              brand: widget.lockedBrandName!.trim(),
              brandId: widget.lockedBrandId,
              orderBy: currentOrder,
            )
          : MundiFilters(orderBy: currentOrder);
    });
  }

  void _aplicarYCerrar() {
    _applyingFiltersAndClosing = true;

    final effectiveDraft = _withLockedBrand(_draftFilters);

    ref.read(productFilterProvider.notifier).update(
      brand: effectiveDraft.brand,
      brandId: effectiveDraft.brandId,
      search: effectiveDraft.search,
      orderBy: effectiveDraft.orderBy,
      attributeTermIds: Map<String, int>.from(effectiveDraft.attributeTermIds),
      attributeLabels: Map<String, String>.from(effectiveDraft.attributeLabels),
      attributeGroupLabels:
      Map<String, String>.from(effectiveDraft.attributeGroupLabels),
    );

    // La pantalla del catálogo ya escucha productFilterProvider y recarga
    // al cambiar los filtros. No lanzar un segundo reload al cerrar:
    // puede repetir el orden B2B de toda la categoría innecesariamente.
    Navigator.pop(context);
  }

  void _cerrarDrawer() => Navigator.pop(context);

  String _normalize(String value) {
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

  bool _isBrandGroup(CatalogFilterGroup group) {
    final normalized = _normalize(
      '${group.taxonomy} ${group.title} ${group.key}',
    ).replaceAll(RegExp(r'[^a-z0-9]+'), '');

    return normalized.contains('pamarcas') ||
        normalized.contains('pamarca') ||
        normalized.contains('productbrand') ||
        normalized.contains('pafabricante') ||
        normalized.contains('fabricante') ||
        normalized.contains('marca') ||
        normalized.contains('brand');
  }

  IconData _iconForFilterGroup(CatalogFilterGroup group) {
    switch (group.taxonomy) {
      case 'pa_marcas':
        return Icons.sell_outlined;
      case 'pa_resolucion':
        return Icons.high_quality_rounded;
      case 'pa_lente':
        return Icons.camera_alt_outlined;
      case 'pa_proteccion':
        return Icons.shield_outlined;
      case 'pa_microfono-integrado':
        return Icons.mic_none_rounded;
      case 'pa_wifi':
        return Icons.wifi_rounded;
      case 'pa_ancho-de-banda':
        return Icons.speed_rounded;
      case 'pa_grabacion-main-stream':
        return Icons.videocam_outlined;
      case 'pa_protocolo':
        return Icons.hub_outlined;
      case 'pa_smd':
        return Icons.memory_rounded;
      default:
        return Icons.tune_rounded;
    }
  }


  Widget _header(MundiFilters filtroState) {
    final contextParts = <String>[
      widget.categoryName,
      if (filtroState.brand.trim().isNotEmpty) filtroState.brand.trim(),
      ...filtroState.attributeLabels.values.where((value) => value.trim().isNotEmpty),
      if (filtroState.search.trim().isNotEmpty) '“${filtroState.search.trim()}”',
    ];

    return Container(
      padding: const EdgeInsets.fromLTRB(18, 15, 8, 15),
      decoration: BoxDecoration(
        color: AppColors.primary,
        borderRadius: const BorderRadius.horizontal(left: Radius.circular(28)),
        boxShadow: [
          BoxShadow(
            color: AppColors.primary.withOpacity(0.24),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.16),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: Colors.white.withOpacity(0.12),
              ),
            ),
            child: const Icon(
              Icons.tune_rounded,
              color: Colors.white,
              size: 23,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Filtros',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    fontSize: 20,
                    fontFamily: 'Oswald',
                    letterSpacing: 0.2,
                    height: 1.05,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  contextParts.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white.withOpacity(0.76),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(
              Icons.close_rounded,
              color: Colors.white,
              size: 23,
            ),
            onPressed: _cerrarDrawer,
          ),
        ],
      ),
    );
  }

  Widget _errorCard(String message) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF1F1),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFF1C7C7)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.error_outline_rounded,
            color: AppColors.primary,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                fontSize: 12.5,
                color: AppColors.textPrimary,
                height: 1.35,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionCard({
    required String title,
    required IconData icon,
    required Widget child,
    String? subtitle,
    bool showHeader = true,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: const Color(0xFFE6EAF0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.035),
            blurRadius: 16,
            offset: const Offset(0, 7),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showHeader) ...[
            Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: AppColors.primary.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, size: 17, color: AppColors.primary),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    title.toUpperCase(),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      color: AppColors.textPrimary,
                      letterSpacing: 0.72,
                      fontFamily: 'Oswald',
                    ),
                  ),
                ),
              ],
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 7),
              Text(
                subtitle,
                style: const TextStyle(
                  fontSize: 11.2,
                  color: Color(0xFF6B7280),
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                ),
              ),
            ],
            const SizedBox(height: 13),
          ],
          child,
        ],
      ),
    );
  }

  Widget _buildFilterGroupCard(CatalogFilterGroup group) {
    final filters = _draftFilters;
    final groupSelected = _isGroupSelected(filters, group);

    return _sectionCard(
      title: group.title,
      icon: _iconForFilterGroup(group),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (groupSelected) ...[
            _clearGroupTile(group),
            const SizedBox(height: 8),
          ],
          ...group.options.map((option) => _buildFilterOptionRow(group, option)),
        ],
      ),
    );
  }

  Widget _clearGroupTile(CatalogFilterGroup group) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => _clearGroup(group),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF7F7),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFF0D4D4)),
        ),
        child: Row(
          children: [
            const Icon(Icons.clear_rounded, color: AppColors.primary, size: 17),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Todos los ${group.title.toLowerCase()}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w900,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterOptionRow(
      CatalogFilterGroup group,
      CatalogFilterOption option,
      ) {
    final selectedFilter = _draftFilters;
    final isSelected = _isOptionSelected(selectedFilter, group, option);

    return InkWell(
      onTap: () => _toggleOption(group, option),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              width: 15,
              height: 15,
              decoration: BoxDecoration(
                color: isSelected ? AppColors.primary : Colors.white,
                border: Border.all(
                  color: isSelected
                      ? AppColors.primary
                      : const Color(0xFFD1D5DB),
                  width: 1,
                ),
              ),
              child: isSelected
                  ? const Icon(
                Icons.check,
                size: 11,
                color: Colors.white,
              )
                  : null,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                option.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.2,
                  fontWeight: isSelected ? FontWeight.w800 : FontWeight.w500,
                  color: isSelected
                      ? AppColors.primary
                      : AppColors.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: const Color(0xFFF3F4F6),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '${option.count}',
                style: const TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF6B7280),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _loadingBox(String text) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE6EAF0)),
      ),
      child: Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: AppColors.primary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 13,
                color: Color(0xFF6B7280),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptyInfo(String text, IconData icon) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE6EAF0)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: Colors.grey[500]),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 13,
                color: Color(0xFF6B7280),
                height: 1.35,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSortTile(String label, String value, IconData icon) {
    final currentSort = _draftFilters.orderBy;
    final isSelected = currentSort == value;

    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () {
        setState(() {
          _draftFilters = _draftFilters.copyWith(
            orderBy: isSelected ? '' : value,
          );
        });
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.primary.withOpacity(0.08)
              : const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isSelected
                ? AppColors.primary.withOpacity(0.24)
                : const Color(0xFFE6EAF0),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 31,
              height: 31,
              decoration: BoxDecoration(
                color: isSelected ? AppColors.primary : Colors.white,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: isSelected ? AppColors.primary : const Color(0xFFE6EAF0),
                ),
              ),
              child: Icon(
                icon,
                size: 17,
                color: isSelected ? Colors.white : const Color(0xFF6B7280),
              ),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13.2,
                  fontWeight: isSelected ? FontWeight.w900 : FontWeight.w700,
                  color: isSelected ? AppColors.primary : AppColors.textPrimary,
                ),
              ),
            ),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 160),
              child: isSelected
                  ? const Icon(
                Icons.check_circle_rounded,
                key: ValueKey('selected'),
                size: 21,
                color: AppColors.primary,
              )
                  : const Icon(
                Icons.chevron_right_rounded,
                key: ValueKey('unselected'),
                size: 21,
                color: Color(0xFF9CA3AF),
              ),
            ),
          ],
        ),
      ),
    );
  }


  Widget _bottomButtons(MundiFilters filtroState) {
    final hasFilters = _hasLockedBrand
        ? filtroState.hasSearch || filtroState.hasAttributes
        : filtroState.hasBrand || filtroState.hasSearch || filtroState.hasAttributes;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 11, 14, 14),
      decoration: BoxDecoration(
        color: Colors.white,
        border: const Border(
          top: BorderSide(color: Color(0xFFE6EAF0)),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.06),
            blurRadius: 12,
            offset: const Offset(0, -3),
          ),
        ],
      ),
      child: Row(
        children: [
          SizedBox(
            width: 112,
            height: 50,
            child: OutlinedButton(
              onPressed: hasFilters ? _limpiarFiltros : null,
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.textPrimary,
                disabledForegroundColor: Colors.grey.shade400,
                backgroundColor: Colors.white,
                side: const BorderSide(color: Color(0xFFD9DEE7)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              child: const Text(
                'Restablecer',
                maxLines: 2,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 11.5,
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: SizedBox(
              height: 50,
              child: ElevatedButton(
                onPressed: _aplicarYCerrar,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shadowColor: Colors.transparent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                child: const Text(
                  'Ver productos',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 14.2,
                    fontFamily: 'Oswald',
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FilterDataCacheEntry {
  final List<CatalogFilterGroup> availableFilterGroups;
  final DateTime createdAt;

  const _FilterDataCacheEntry({
    required this.availableFilterGroups,
    required this.createdAt,
  });

  bool get isValid {
    return DateTime.now().difference(createdAt) <
        _FiltroSelectorState._cacheTtl;
  }
}
