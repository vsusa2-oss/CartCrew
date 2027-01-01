import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import 'theme.dart';

/// Logos in assets/logos, by the first words of the store's name, joined. The README there says where they come from.
const _logos = [
  'costco', 'heb', 'walmart', 'target', 'kroger', 'wholefoods', 'traderjoes', 'samsclub', 'cvs', 'walgreens', 'riteaid', 'homedepot', 'lowes', 'bestbuy',
  'tjmaxx', 'marshalls', 'macys', 'kohls', 'oldnavy', 'nordstrom', 'ikea', 'aldi', 'lidl', 'publix', 'safeway', 'albertsons', 'wegmans', 'meijer', 'foodlion',
  'dollargeneral', 'dollartree', '7eleven', 'acehardware', 'petco', 'petsmart', 'burlington', 'jcpenney', 'tesco', 'sainsburys', 'asda', 'morrisons', 'waitrose',
  'marksandspencer', 'superdrug', 'argos', 'primark', 'currys', 'wickes', 'poundland', 'uniqlo', 'reliancedigital', 'medplus', 'shoppersstop', 'maxfashion',
  'decathlon',
];

/// Names too short or too common to match by their start, and other names for the same store.
const _exact = {
  'ross': 'ross', 'rossdressforless': 'ross', 'rossstores': 'ross', 'gap': 'gap', 'gapfactory': 'gap', 'next': 'next', 'hm': 'hm', 'handm': 'hm',
  'zara': 'zara', 'bq': 'bq', 'bandq': 'bq', 'bata': 'bata', 'coop': 'coop', 'coopfood': 'coop', 'cooperativefood': 'coop', 'max': 'maxfashion',
  'ms': 'marksandspencer', 'msfoodhall': 'marksandspencer', 'mssimplyfood': 'marksandspencer', 'marksspencer': 'marksandspencer', 'ace': 'acehardware',
  'seveneleven': '7eleven',
};

/// The logo's file, or null for a store that gets a plain badge.
String? logoFor(String name) {
  final words = name.toLowerCase().replaceAll(RegExp("['’.]"), '').split(RegExp('[^a-z0-9]+')).where((w) => w.isNotEmpty).toList();
  if (words.length > 1 && words.first == 'the') words.removeAt(0);
  final starts = [for (var n = 1; n <= words.length; n++) words.take(n).join()]; // whole words, so "Hebron Market" isn't H-E-B
  final found = _exact[words.join()] ?? _logos.where(starts.contains).firstOrNull;
  return found == null ? null : 'assets/logos/$found.png';
}

final _kinds = {
  'pharm|chemist|drug|medic|apollo|boots': Icons.medication,
  'cloth|fashion|apparel|saree|textile|boutique': Icons.checkroom,
  'hardware|doityourself|home_improvement|building|tool': Icons.handyman,
  'electr|mobile|computer|croma': Icons.devices_other,
  'baker|cake|sweets': Icons.bakery_dining,
  'butcher|meat|halal': Icons.kebab_dining,
  'greengrocer|vegetable|fruit|farm|sabzi': Icons.eco,
  'pets?(?:[^a-z]|\$)': Icons.pets,
  'sport': Icons.sports_soccer,
  'baby|toy': Icons.toys,
  'department|variety|general|discount|mall|shoe': Icons.local_mall,
  'super|hyper|grocer|wholesale|warehouse|convenience|kirana|bazaar|bazar|mart|fresh|food|provision': Icons.local_grocery_store,
}.entries.map((e) => (RegExp('(?:^|[^a-z])(?:${e.key})'), e.value)).toList();

/// The store's logo where there is one. Any other store gets its own colour, its first letters, and a sign for what it sells.
class StoreBadge extends StatelessWidget {
  StoreBadge(Store store, {super.key, this.size = 44}) : name = store.name, category = store.category, any = store.id == anyStoreId;
  const StoreBadge.named(this.name, this.category, {super.key, this.size = 40}) : any = false;
  final String name, category;
  final bool any;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme, logo = any ? null : logoFor(name);
    final text = '$category $name'.toLowerCase(), kind = _kinds.where((k) => k.$1.hasMatch(text)).firstOrNull?.$2;
    final words = name.split(RegExp(r'[\s&-]+')).where((w) => w.isNotEmpty);
    final letters = words.take(2).map((w) => w.characters.first.toUpperCase()).join();
    return ExcludeSemantics(
      child: Container(
        width: size, height: size, alignment: Alignment.center, padding: logo == null ? null : EdgeInsets.all(size * .08),
        decoration: BoxDecoration(
          color: logo != null ? Colors.white : any ? scheme.onSurfaceVariant : colorFor(name), borderRadius: BorderRadius.circular(size * .28),
          border: logo == null ? null : Border.all(color: scheme.outlineVariant),
        ),
        child: logo != null
            ? Image.asset(logo, filterQuality: FilterQuality.medium)
            : any
            ? Icon(Icons.storefront, color: scheme.surface, size: size * .5)
            : Column(mainAxisSize: MainAxisSize.min, children: [
                if (kind != null) Icon(kind, color: Colors.white, size: size * .42),
                Text(
                  letters.isEmpty ? '?' : letters, textScaler: TextScaler.noScaling,
                  style: TextStyle(fontFamily: 'Bricolage', color: Colors.white, height: 1.05, fontSize: size * (kind == null ? .42 : .3), fontVariations: const [FontVariation('wght', 700)]),
                ),
              ]),
      ),
    );
  }
}
