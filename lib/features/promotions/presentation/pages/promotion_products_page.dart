import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:mundicam/core/firebase/firebase_service.dart';
import 'package:mundicam/features/catalog/data/models/producto.dart';
import 'package:mundicam/features/catalog/presentation/pages/productos_por_categoria.dart';
import 'package:mundicam/features/promotions/data/models/promotion_model.dart';
import 'package:mundicam/features/promotions/data/services/product_promotion_catalog_service.dart';
import 'package:mundicam/shared/theme/app_theme.dart';
import 'package:mundicam/shared/widgets/professional_page_app_bar.dart';

/// Promoción de productos en la APP: fichas, stock y tarifa B2B del usuario.
/// No navega a la web ni aplica descuentos en Flutter.
class PromotionProductsPage extends StatefulWidget {
  final PromotionModel promotion;
  final String tagSlug;

  const PromotionProductsPage({
    super.key,
    required this.promotion,
    required this.tagSlug,
  });

  @override
  State<PromotionProductsPage> createState() => _PromotionProductsPageState();
}

class _PromotionProductsPageState extends State<PromotionProductsPage> {
  final ProductPromotionCatalogService _catalog =
      ProductPromotionCatalogService();
  final FirebaseService _firebase = FirebaseService();
  final List<Product> _products = <Product>[];
  int _page = 0;
  int _totalPages = 1;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadNextPage();
  }

  @override
  void dispose() {
    _catalog.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_loading) return;
    setState(() {
      _products.clear();
      _page = 0;
      _totalPages = 1;
      _error = null;
    });
    await _loadNextPage();
  }

  Future<void> _loadNextPage() async {
    if (_loading || (_page > 0 && _page >= _totalPages)) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final batch = await _catalog.fetchPage(
        slug: widget.tagSlug,
        page: _page + 1,
      );
      if (!mounted) return;
      setState(() {
        final known = _products.map((p) => p.id).toSet();
        for (final product in batch.products) {
          if (known.add(product.id)) _products.add(product);
        }
        _page = batch.currentPage;
        _totalPages = batch.totalPages;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudieron cargar los productos de esta promoción. '
            'Comprueba tu conexión o vuelve a iniciar sesión.';
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF7F8FA),
      appBar: ProfessionalPageAppBar(
        title: 'PRODUCTOS EN PROMOCIÓN',
        onBack: () => Navigator.of(context).maybePop(),
        onRefresh: () { _refresh(); },
      ),
      body: RefreshIndicator(
        color: AppColors.primary,
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
          children: <Widget>[
            if (widget.promotion.imageUrl.isNotEmpty)
              Container(
                constraints: const BoxConstraints(maxHeight: 235),
                margin: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: CachedNetworkImage(
                    imageUrl: widget.promotion.imageUrl,
                    fit: BoxFit.contain,
                    placeholder: (_, __) => const SizedBox(
                      height: 140,
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    errorWidget: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
              ),
            Text(
              widget.promotion.title,
              style: const TextStyle(
                fontFamily: 'Oswald',
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: Color(0xFF111827),
              ),
            ),
            const SizedBox(height: 7),
            const Text(
              'Artículos de la promoción · Precios y disponibilidad de tu cuenta MundiCam.',
              style: TextStyle(fontSize: 12.5, color: Color(0xFF667085)),
            ),
            const SizedBox(height: 18),
            for (final product in _products) ...<Widget>[
              ProductTile(
                key: ValueKey<int>(product.id),
                p: product,
                firebase: _firebase,
                categoryName: 'Promoción MundiCam',
              ),
              const SizedBox(height: 13),
            ],
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(child: CircularProgressIndicator(
                  color: AppColors.primary,
                )),
              ),
            if (_error != null) ...<Widget>[
              const SizedBox(height: 16),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFB42318)),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _loadNextPage,
                icon: const Icon(Icons.refresh),
                label: const Text('Reintentar'),
              ),
            ],
            if (!_loading && _error == null && _products.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 35),
                child: Center(
                  child: Text('No hay productos disponibles en esta promoción.'),
                ),
              ),
            if (!_loading && _error == null && _page < _totalPages)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: FilledButton(
                  onPressed: _loadNextPage,
                  child: const Text('Cargar más productos'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
