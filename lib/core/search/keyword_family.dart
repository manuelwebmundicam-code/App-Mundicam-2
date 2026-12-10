// Relevance only. Never used to determine price, stock or permissions.
class KeywordFamily {
  static final _head = RegExp(r'^(cables?|cabbles?|conector(?:es)?)(?=\s|$)', caseSensitive: false);

  static String family(String query) {
    final match = _head.firstMatch(query.trim());
    if (match == null) return '';
    return match.group(0)!.toLowerCase().startsWith('conector') ? 'conector' : 'cable';
  }

  // Explicit whole-word aliases; never stem arbitrary references or brands.
  static const _plural = <String, String>{
    'cables':'cable', 'cabbles':'cable', 'cabble':'cable',
    'conectores':'conector', 'cámaras':'cámara', 'camaras':'camara',
    'grabadores':'grabador', 'baterías':'batería', 'baterias':'bateria',
    'discos':'disco', 'duros':'duro', 'detectores':'detector',
    'sirenas':'sirena', 'sensores':'sensor', 'fuentes':'fuente',
    'soportes':'soporte', 'lectores':'lector', 'teclados':'teclado',
    'latiguillos':'latiguillo', 'bobinas':'bobina',
  };
  static String canonical(String query) {
    final clean = query.trim().replaceAll(RegExp(r'\s+'), ' ');
    // Split only on spaces: leave punctuation-containing SKUs untouched.
    return clean.split(' ').map((word) => _plural[word.toLowerCase()] ?? word).join(' ');
  }

  static int tier(String name, String sku, String query) {
    final kind = family(query);
    if (kind.isEmpty) return 0;
    if (sku.isNotEmpty && sku.trim().toLowerCase() == query.trim().toLowerCase()) return 3;
    var title = name.trim().toLowerCase();
    if (sku.isNotEmpty && title.startsWith(sku.toLowerCase())) {
      title = title.substring(sku.length);
    }
    title = title.replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    if (kind == 'cable') {
      if (RegExp(r'^(conector(?:es)?|cabezal(?:es)?|adaptador(?:es)?|empalme(?:s)?|herramienta(?:s)?|crimpadora(?:s)?|tester|pelacables|pasacables)\b').hasMatch(title)) return 0;
      if (RegExp(r'^(cables?|bobinas?|rollos?|latiguillos?|conductor(?:es)?)\b|^\d+ conductor(?:es)?\b').hasMatch(title)) return 2;
      if (RegExp(r'\b(cables?|bobinas?|latiguillos?)\b').hasMatch(title)) return 1;
    } else {
      if (RegExp(r'^(conector(?:es)?|cabezal(?:es)?|empalme(?:s)?|jack)\b').hasMatch(title)) return 2;
      if (RegExp(r'^(cables?|bobinas?|rollos?|latiguillos?)\b').hasMatch(title)) return 0;
      if (RegExp(r'\bconector(?:es)?\b').hasMatch(title)) return 1;
    }
    return 0;
  }
}
