import 'package:flutter/material.dart';
import 'package:mundicam/shared/theme/app_theme.dart';

/// Acción visual común. La navegación sigue perteneciendo a cada pantalla.
class ViewAllProductsTile extends StatelessWidget {
  final VoidCallback onTap;
  final String title;

  const ViewAllProductsTile({
    super.key,
    required this.onTap,
    this.title = 'Ver todos los productos de esta categoría',
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(13);
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Material(
        color: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: const BorderSide(color: Color(0xFFE0B6B6)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          splashColor: const Color(0x14A60909),
          highlightColor: const Color(0x0DA60909),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: const Icon(
                    Icons.format_list_bulleted_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'Oswald',
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF202124),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                const Icon(
                  Icons.chevron_right_rounded,
                  color: AppColors.primary,
                  size: 22,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
