import 'models.dart';

typedef ParsedItem = ({String name, String? qty, String? notes, String? storeId, String? newStore});

String _key(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

/// "HEB" finds "H-E-B" and "cvs" finds "CVS Pharmacy".
Store? matchStore(String spoken, Iterable<Store> stores) {
  final k = _key(spoken);
  if (k.length < 2) return null;
  return stores.where((s) => _key(s.name) == k).firstOrNull ?? stores.where((s) => _key(s.name).startsWith(k)).firstOrNull;
}

final _bullet = RegExp(r'^\s*(?:[-*•·]|\d+[.)]|\[.?\])\s*');
final _lead = RegExp(r"^(?:please\s+)?(?:can you\s+)?(?:add|buy|purchase|order|get|grab|pick up|we need|i need|we're out of|need)\s+", caseSensitive: false);
final _tail = RegExp(r'\s+(?:to|on|in)\s+(?:cartcrew|(?:my|the|our)\s+(?:shopping\s+)?list)[.!]?$', caseSensitive: false);
final _qty = RegExp(r'^(\d+(?:[.,]\d+)?\s*(?:x|kg|g|lbs?|oz|l|ml|litres?|liters?|gallons?|packs?|boxe?s?|bottles?|cans?|bags?|dozen|rolls?)?)\s+(?:of\s+)?(.{2,})$', caseSensitive: false);

/// Places that are not a shop to remember.
const _nowhere = {'home', 'store', 'shop', 'market', 'work', 'any store', 'online', 'once', 'all', 'least'};

/// Turns speech or pasted text into items. Runs on the phone, so it works offline. People confirm the result.
List<ParsedItem> parseItems(String text, Iterable<Store> stores) {
  final out = <ParsedItem>[];
  for (final part in text.split(RegExp(r'[\n;,]+|\s+and\s+', caseSensitive: false))) {
    var s = tidy(part.replaceFirst(_bullet, '').replaceAll('**', '')).replaceFirst(_lead, '').replaceFirst(_tail, '').replaceFirst(RegExp(r'[.!]$'), '');
    String? storeId, newStore, notes, qty;
    final at = RegExp(r'^(.{2,}?)\s+(at|from|for)\s+(.+)$', caseSensitive: false).firstMatch(s);
    if (at != null) {
      final place = at[3]!.replaceFirst(RegExp(r'^the\s+', caseSensitive: false), '');
      storeId = matchStore(place, stores)?.id;
      if (storeId == null) {
        // "at Costco" names a shop even when the home hasn't used it yet. "for the party" doesn't.
        final shop = at[2]!.toLowerCase() != 'for' && RegExp(r"^[a-z][\w&'’.\- ]{1,39}$", caseSensitive: false).hasMatch(place) && place.split(' ').length <= 4 && !_nowhere.contains(place.toLowerCase());
        shop ? newStore = place[0].toUpperCase() + place.substring(1) : notes = '${at[2]!.toLowerCase()} ${at[3]}';
      }
      s = at[1]!;
    }
    if (_qty.firstMatch(s) case final m?) {
      qty = m[1]!.trim();
      s = m[2]!;
    }
    final size = RegExp(r'^(.{2,}?),?\s+(size\s+\S+)$', caseSensitive: false).firstMatch(s);
    if (size != null) {
      s = size[1]!;
      notes = [size[2]!, ?notes].join(', ');
    }
    if (s.length < 2 || s.length > 120) continue;
    out.add((name: s[0].toUpperCase() + s.substring(1), qty: qty, notes: notes, storeId: storeId, newStore: newStore));
    if (out.length == 25) break;
  }
  return out;
}
