import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_native_contact_picker/flutter_native_contact_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:phone_numbers_parser/phone_numbers_parser.dart';

import '../data/models.dart';

const _iso = {Country.us: IsoCode.US, Country.gb: IsoCode.GB, Country.india: IsoCode.IN};

/// Returns the number in E.164, or null when it isn't a valid number. "+" numbers keep their own country.
String? toE164(Country country, String input) {
  try {
    final p = PhoneNumber.parse(input, destinationCountry: input.trim().startsWith('+') ? null : _iso[country]);
    return p.isValid() ? p.international : null;
  } on PhoneNumberException {
    return null;
  }
}

class PhoneField extends StatefulWidget {
  const PhoneField({super.key, required this.onChanged, this.country = Country.us, this.contacts = false, this.autofocus = false});
  final ValueChanged<String?> onChanged;
  final Country country;
  final bool contacts, autofocus;
  @override
  State<PhoneField> createState() => _PhoneFieldState();
}

class _PhoneFieldState extends State<PhoneField> {
  late Country _country = widget.country;
  final _text = TextEditingController();

  void _changed() => widget.onChanged(toE164(_country, _text.text));

  Future<void> _pick() async {
    try {
      // The system picker hands over one contact, so the app never asks to read the whole address book.
      final c = await FlutterNativeContactPicker().selectPhoneNumber();
      final number = c?.selectedPhoneNumber ?? c?.phoneNumbers?.firstOrNull;
      if (number == null || !mounted) return;
      _text.text = number;
      _changed();
    } on PlatformException {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Couldn't open contacts. Type the number instead.")));
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Row(crossAxisAlignment: CrossAxisAlignment.start, spacing: 8, children: [
    SizedBox(
      width: 112,
      child: DropdownButtonFormField<Country>(
        initialValue: _country, isExpanded: true,
        decoration: const InputDecoration(labelText: 'Country', contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 16)),
        items: [for (final c in Country.values) DropdownMenuItem(value: c, child: Text('${c.code} +${c.dialCode}'))],
        onChanged: (c) {
          setState(() => _country = c!);
          _changed();
        },
      ),
    ),
    Expanded(
      child: TextField(
        controller: _text, autofocus: widget.autofocus, keyboardType: TextInputType.phone, autofillHints: const [AutofillHints.telephoneNumber],
        decoration: InputDecoration(
          labelText: 'Phone number',
          suffixIcon: widget.contacts && !kIsWeb ? IconButton(tooltip: 'Pick from contacts', icon: const Icon(Icons.contacts_outlined), onPressed: _pick) : null,
        ),
        onChanged: (_) => _changed(),
      ),
    ),
  ]);
}
