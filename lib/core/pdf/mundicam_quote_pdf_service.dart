import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';

/// Datos congelados del presupuesto: esta clase nunca calcula precios B2B.
class MundicamQuotePdfLine {
  final String description;
  final String sku;
  final int quantity;
  final double unitPrice;
  final double lineTotal;

  const MundicamQuotePdfLine({
    required this.description,
    required this.quantity,
    required this.unitPrice,
    required this.lineTotal,
    this.sku = '',
  });
}

class MundicamQuotePdfService {
  const MundicamQuotePdfService._();

  /// Guardar abre selector de carpeta, compartir abre menú Android/iOS.
  /// Devuelve false solo si se cancela el guardado local.
  static Future<bool> export({
    required bool saveToPhone,
    required bool isLocal,
    required String identifier,
    required String title,
    required DateTime date,
    required List<MundicamQuotePdfLine> items,
    required double total,
    String status = '',
  }) async {
    if (items.isEmpty) {
      throw StateError('No se puede generar un PDF sin productos.');
    }
    final regularData = await rootBundle.load(
      'assets/fonts/Oswald-Regular.ttf',
    );
    final boldData = await rootBundle.load('assets/fonts/Oswald-Bold.ttf');
    final normalFont = pw.Font.ttf(regularData);
    final boldFont = pw.Font.ttf(boldData);
    final pdf = pw.Document(
      theme: pw.ThemeData.withFont(base: normalFont, bold: boldFont),
      title: 'Presupuesto MundiCam $identifier',
      author: 'MundiCam',
    );
    final red = PdfColor.fromInt(0xFFA60909);
    final gray = PdfColor.fromInt(0xFF526071);
    final cleanId = identifier.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final shortId = cleanId.length > 50 ? cleanId.substring(0, 50) : cleanId;
    final type = isLocal ? 'BORRADOR LOCAL' : 'PRESUPUESTO WEB';
    final note = isLocal
        ? 'BORRADOR LOCAL. Documento informativo creado en este dispositivo. '
              'No es una oferta aprobada ni un presupuesto emitido por MundiCam. '
              'Las tarifas y existencias deben verificarse antes de tramitarlo.'
        : 'COPIA INFORMATIVA de los datos del presupuesto guardado en la web. '
              'Los importes se reproducen sin recalcular tarifas ni descuentos. '
              'Ante diferencias, prevalece el presupuesto vigente en WooCommerce/YITH.';

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(34, 36, 34, 42),
        header: (context) => pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 18),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'MUNDICAM',
                style: pw.TextStyle(font: boldFont, fontSize: 22, color: red),
              ),
              pw.Text(
                type,
                style: pw.TextStyle(font: boldFont, fontSize: 12, color: gray),
              ),
            ],
          ),
        ),
        footer: (context) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text(
            'MundiCam · Página ${context.pageNumber} de ${context.pagesCount}',
            style: pw.TextStyle(fontSize: 8, color: gray),
          ),
        ),
        build: (context) => [
          pw.Text(title, style: pw.TextStyle(font: boldFont, fontSize: 17)),
          pw.SizedBox(height: 8),
          pw.Text(
            'Referencia: $identifier',
            style: const pw.TextStyle(fontSize: 11),
          ),
          pw.Text(
            'Fecha: ${_date(date)}',
            style: const pw.TextStyle(fontSize: 10),
          ),
          if (status.trim().isNotEmpty)
            pw.Text('Estado: $status', style: const pw.TextStyle(fontSize: 10)),
          pw.SizedBox(height: 18),
          pw.Table.fromTextArray(
            headers: const [
              'Producto / referencia',
              'Uds.',
              'P. unitario',
              'Importe',
            ],
            data: items
                .map(
                  (item) => [
                    item.sku.trim().isEmpty
                        ? item.description
                        : '${item.description}\nRef: ${item.sku}',
                    item.quantity.toString(),
                    _money(item.unitPrice),
                    _money(item.lineTotal),
                  ],
                )
                .toList(growable: false),
            headerStyle: pw.TextStyle(
              font: boldFont,
              color: PdfColors.white,
              fontSize: 10,
            ),
            headerDecoration: pw.BoxDecoration(color: red),
            cellStyle: pw.TextStyle(font: normalFont, fontSize: 9),
            headerPadding: const pw.EdgeInsets.all(7),
            cellPadding: const pw.EdgeInsets.symmetric(
              horizontal: 6,
              vertical: 8,
            ),
            columnWidths: const {
              0: pw.FlexColumnWidth(4),
              1: pw.FlexColumnWidth(0.65),
              2: pw.FlexColumnWidth(1.3),
              3: pw.FlexColumnWidth(1.3),
            },
            cellAlignments: const {
              1: pw.Alignment.centerRight,
              2: pw.Alignment.centerRight,
              3: pw.Alignment.centerRight,
            },
            border: pw.TableBorder(
              horizontalInside: pw.BorderSide(
                color: PdfColors.grey300,
                width: 0.4,
              ),
              bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.4),
            ),
          ),
          pw.SizedBox(height: 18),
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Text(
              isLocal
                  ? 'Importe del borrador: ${_money(total)}'
                  : 'Total según presupuesto WEB: ${_money(total)}',
              style: pw.TextStyle(font: boldFont, fontSize: 14, color: red),
            ),
          ),
          pw.SizedBox(height: 24),
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.all(12),
            decoration: pw.BoxDecoration(
              color: PdfColors.grey100,
              border: pw.Border.all(color: PdfColors.grey300),
            ),
            child: pw.Text(note, style: pw.TextStyle(fontSize: 9, color: gray)),
          ),
        ],
      ),
    );
    final Uint8List bytes = await pdf.save();
    final fileName =
        'MundiCam_${isLocal ? 'borrador' : 'presupuesto'}_${shortId.isEmpty ? 'sin_id' : shortId}.pdf';
    if (saveToPhone) {
      // SAF en Android y selector de Archivos en iOS: no envía datos
      // a Gmail, Drive ni terceros. El usuario elige la carpeta.
      final savedPath = await FlutterFileDialog.saveFile(
        params: SaveFileDialogParams(
          data: bytes,
          fileName: fileName,
          localOnly: true,
        ),
      );
      return savedPath != null;
    }
    await Printing.sharePdf(bytes: bytes, filename: fileName);
    return true;
  }

  static String _date(DateTime dt) =>
      '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year}';

  static String _money(double value) {
    final parts = value.abs().toStringAsFixed(2).split('.');
    final digits = parts[0];
    final result = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) result.write('.');
      result.write(digits[i]);
    }
    return '${value < 0 ? '-' : ''}$result,${parts[1]} €';
  }
}
