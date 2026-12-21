import 'package:flutter/material.dart';

class CategoryCountBadge extends StatelessWidget {
  final int count;
  final EdgeInsetsGeometry padding;
  final double fontSize;

  const CategoryCountBadge({
    super.key,
    required this.count,
    this.padding = const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
    this.fontSize = 11.2,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 34),
      padding: padding,
      decoration: BoxDecoration(
        color: const Color(0xFFF0F2F5),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Text(
        '$count',
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: FontWeight.w900,
          color: const Color(0xFF6B7280),
          height: 1.0,
        ),
      ),
    );
  }
}
