# MundiCam · Ordenación obligatoria de barato a caro sin perder rendimiento

**Fecha:** 16 de noviembre de 2026  
**Decisión de negocio:** todos los listados de productos deberán mostrar, por defecto, el precio B2B efectivo más bajo primero.  
**Estado:** investigación y prototipo en laboratorio QA, NO autorizado para producción.

## Qué funciona ya

- Flutter conserva el selector de ordenación «Más recientes / Precio bajo / Precio alto». El único cambio funcional necesario para activar la ordenación ascendente por defecto es el ajuste existente `MUNDICAM_QA_NO_DEFAULT_SORT=false`; no se han alterado archivos Flutter en esta fase.
- Pruebas de Flutter con ese valor: **7/7 correctas** (navegación, caché y reset de categoría).
- R19 QA calcula los precios comerciales del usuario real; no está permitido clasificar por PVP, por `_price` genérico ni por los primeros diez elementos de Flutter.
- Las tres categorías ficticias (19/20/21, 36 productos cada una) y un total de 108 productos son un laboratorio, no una simulación fiel de miles de referencias con Flycart.

## Medición del impacto del orden automático

**PHP QA, sin red ni render de Flutter:** 32 consultas, dos roles B2B ficticios, ABBA:
- 36 candidatos: mediana **164 ms** sin ordenar frente a **260 ms** con `price_asc` (**1,59x** más lento).
- 108 candidatos: **122 ms** sin ordenar frente a **523 ms** con `price_asc` (**4,27x** más lento).

La ruta actual recorre todos los candidatos y resuelve el precio efectivo B2B antes de ordenar y devolver la primera página. Es costosa al crecer la categoría.

## Prototipo QA: índice temporal de identificadores por usuario/rol

Se probó una modificación quirúrgica del método `products_price_asc_response`, SOLO en el WordPress privado de QA y protegida por `MUNDICAM_QA_SORT_IDS_CACHE`, jamás activada en producción.

- Guardaba durante **25 segundos únicamente el orden de IDs** (no precios ni stock).
- La clave incluía identidad de usuario+rol comercial y los IDs candidatos, además de dirección de ordenación.
- Se recalculaba el precio real de cada producto de la página solicitada mediante el motor PHP habitual.
- **16/16 comparaciones de la respuesta comercial y su orden idénticas** a la versión original para dos tarifas ficticias y cuatro contextos.
- **12/12 pruebas directas** (4 escenarios × 3 ejecuciones) confirmaron acierto de caché y misma huella de precio/orden.
- Mediana PHP de primera carga **644 ms**, mediana de cargas posteriores **143 ms** (4,5 veces más rápido).
- **4/4 pares HTTP autenticados independientes** confirmaron primer fallo de caché y segundo acierto, sin alteración de precio/orden: medianas **923 ms en frío**, **416 ms con el índice** (2,2 veces más rápido).
- El índice **NO acelera la primera construcción**, que sigue siendo proporcional al número de productos.

### Bloqueo real de seguridad comercial — confirmado con prueba

Se cambió **solo en memoria** (sin modificar la BD) el precio de un producto durante una consulta QA. El producto pasó a ser barato, pero el índice de IDs guardado mantuvo su posición anterior:

`same_order=true`, `discounted_product_price_changed=true`, `prices_still_ascending=false`.

**Conclusión:** una caché simple por usuario y TTL (aunque sean 25 segundos) puede dar un orden incorrecto al cambiar una promoción o regla Flycart. No se puede trasladar a producción.

## Qué hacer para resolverlo de verdad

1. **Reproducir las reglas comerciales reales** (Flycart y sus descuentos encadenados), sin credenciales ni datos personales, dentro de un staging seguro. Validar clientes de dos grupos y al menos una oferta por producto, una promoción temporal, cambio de tarifa, agotamiento de stock y producto variable.
2. Diseñar **índices de clasificación B2B controlados**, calculados en servidor o VPS con el mismo motor de precio efectivo que usa la app. Solo compartir el índice por grupo si se demuestra con las reglas reales que todos sus clientes ven exactamente el mismo orden; de lo contrario, índice por usuario.
3. Recalcular/inutilizar el índice de forma **inmediata o de forma segura antes de servirlo** cuando cambien productos, precios, ofertas o reglas Flycart/ERP. Usar fallback al cálculo exacto si no se puede certificar frescura. Los precios y el stock mostrados se leen siempre de WooCommerce real.
4. **Precalentar** únicamente categorías prioritarias cuando tenga sentido y controlar CPU/RAM/concurrencia para no empeorar el VPS. La primera carga fría debe medirse con categorías grandes, no solo con 36/108 productos.
5. Una vez que todas las pruebas de paridad y rendimiento pasen, activar orden por defecto en Flutter (ya soportado por la bandera), conservar paginación y caché comercial por cuenta y comprobar de nuevo los contextos marca/búsqueda/filtro.
6. Probar app publicada, YITH y Redsys en un staging equivalente y preparar respaldo/rollback antes de cualquier promoción a producción. No usar `$order->calculate_totals()`.

**No utilizar** el orden por PVP aunque dos tarifas ficticias coincidan en la prueba. Con descuentos adicionales específicos por producto, un SKU puede adelantar a otro.

## Estado seguro al cerrar estas pruebas

- **WordPress QA restaurado** a su PHP anterior: SHA256 `38092b761feb80d23f70cc3d68df438029c5f51b527666733cf5c236148aee54`, variante `r19_qa_raw_meta_and_context`.
- `wp-config.php` restaurado, `MUNDICAM_QA_SORT_IDS_CACHE` desactivado y transitorios del prototipo eliminados.
- Prototipo, diferencias y evidencias guardados **solo** en `wordpress-r19-staging-20261109/secure/qa-sort-id-cache-experiment-20261116/` con permisos 0600; no se publican como plugin.
- Regresión completa `qa_run_smoke_all.sh`: **PASS**, incluyendo categorías, filtros, B2B, búsqueda, autorización.
- **`www.mundicam.com` sigue en R17 `1.9.62-r17-warranties-nativo-seguro`**. App publicada, YITH, Redsys, WooCommerce productivo y GitHub `main` no se han modificado.

## Decisión recomendada

**Aceptar el requisito de orden obligatorio por precio B2B ascendente**, pero no activar la ordenación para todos los usuarios hasta tener el motor de índice con actualización/invalidez comercial probado con Flycart real y datos comparables a producción. El prototipo demuestra ahorro de tiempo en repeticiones, pero también demuestra por qué no es seguro desplegarlo tal cual.
