import 'package:flutter/material.dart';

import '../services/localization_service.dart';
import '../services/voice_service.dart';
import '../widgets/common.dart';
import 'login_screen.dart';

/// Screen 1: pick one of 22 Indian languages + English. The choice is saved and every
/// screen, prompt and voice question afterwards uses it.
class LanguageScreen extends StatefulWidget {
  final bool popOnSelect;
  const LanguageScreen({super.key, this.popOnSelect = false});

  @override
  State<LanguageScreen> createState() => _LanguageScreenState();
}

class _LanguageScreenState extends State<LanguageScreen> {
  String _query = '';

  Future<void> _select(AppLanguage lang) async {
    await appState.setLanguage(lang);
    voiceService.speak(appState.t('lang_selected', {'lang': lang.nativeName}));
    if (widget.popOnSelect && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    AppScope.watch(context);
    final q = _query.trim().toLowerCase();
    final filtered = kSupportedLanguages
        .where((l) => q.isEmpty || l.englishName.toLowerCase().contains(q) || l.nativeName.toLowerCase().contains(q))
        .toList();

    return Scaffold(
      appBar: AppBar(title: Text(appState.t('choose_lang_title'))),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            color: const Color(0xFFFEF3C7),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                const Icon(Icons.translate, color: kBrown),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(appState.t('choose_lang_sub'), style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: appState.t('search_lang')),
            ),
          ),
          Expanded(
            child: GridView.builder(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 2.2,
              ),
              itemCount: filtered.length,
              itemBuilder: (context, idx) {
                final lang = filtered[idx];
                final selected = lang.code == appState.language.code;
                return InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => _select(lang),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: selected ? kBrown : Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: selected ? kBrown : kBorder, width: 2),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                lang.nativeName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                  color: selected ? Colors.white : const Color(0xFF1F2421),
                                ),
                              ),
                              Text(
                                lang.englishName,
                                maxLines: 1,
                                style: TextStyle(fontSize: 12, color: selected ? Colors.white70 : Colors.grey[700]),
                              ),
                            ],
                          ),
                        ),
                        if (selected) const Icon(Icons.check_circle, color: Colors.white),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          if (!widget.popOnSelect)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
              child: BigButton(
                icon: Icons.arrow_forward,
                label: '${appState.t('continue')} (${appState.language.nativeName})',
                onPressed: () async {
                  if (!appState.hasChosenLanguage) await appState.setLanguage(appState.language);
                  if (!context.mounted) return;
                  Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const LoginScreen()));
                },
              ),
            ),
        ],
      ),
    );
  }
}
