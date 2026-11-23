# MundiCam — Corrección RMA Flutter (solo QA, 23/11/2026)

Base archivada: MundiCam_LIB_CACHE_FILTROS_1H_QA_2026-11-17.zip. No se ha comprobado que coincida exactamente con el lib instalado hoy.

Cambios exclusivamente en lib/core/network/api_service.dart, lib/features/rma/presentation/pages/rma_from_page.dart y lib/features/rma/presentation/providers/rma_provider.dart. Los otros 144 archivos permanecen idénticos al ZIP archivado del 17/11.

Cambios: el historial RMA consulta por token sin depender del email Firebase y recorre las páginas; los errores reales de consulta SN se comunican al usuario (el 404 rest_no_route conserva compatibilidad); el formulario RMA deja de exigir el email Firebase porque el PHP principal identifica al cliente con el token.

Verificaciones: Dart analyze de esos tres archivos sin incidencias; flutter test --no-pub en copia QA: 94 tests superados. Integración comercial real pendiente; no publicado en tiendas.

NO se modifican precios B2B, tarifas, Flycart, catálogo, filtros, búsquedas, carrito, pedidos, presupuestos, YITH, Redsys, notificaciones ni PHP principal. El formulario Flutter revisado no envía fabricante ni adjunta fotos; los campos privados de WooCommerce Warranties no están mapeados. La corrección no los inventa.

Elegir ZIP completo solo si la base funcional del teléfono corresponde a la versión archivada del 17/11. En otros casos, aplicar el parche de 3 archivos sobre la copia exacta que ya funciona, revisar los diffs y ejecutar Flutter analyze/tests. No sustituir ciegamente el lib vigente.