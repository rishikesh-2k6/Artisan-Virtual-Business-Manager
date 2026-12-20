import 'package:flutter/material.dart';

import '../services/api_service.dart';
import '../services/localization_service.dart';
import '../widgets/common.dart';
import 'review_screen.dart';

/// "My products": the artisan's catalog sorted into craft categories.
class CatalogScreen extends StatefulWidget {
  const CatalogScreen({super.key});

  @override
  State<CatalogScreen> createState() => _CatalogScreenState();
}

class _CatalogScreenState extends State<CatalogScreen> {
  CraftCategory? _selected; // null = all
  List<Map<String, dynamic>> _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final data = await apiService.fetchListings(category: _selected?.backendName ?? 'all');
    if (mounted) {
      setState(() {
        _items = data;
        _loading = false;
      });
    }
  }

  Widget _chip(CraftCategory? c) {
    final active = _selected?.id == c?.id;
    return ChoiceChip(
      avatar: Icon(c?.icon ?? Icons.apps, size: 18, color: active ? Colors.white : kGreen),
      label: Text(appState.t(c?.labelKey ?? 'cat_all')),
      labelStyle: TextStyle(color: active ? Colors.white : null, fontWeight: FontWeight.w600),
      selectedColor: kGreen,
      showCheckmark: false,
      selected: active,
      onSelected: (_) {
        setState(() => _selected = c);
        _load();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    AppScope.watch(context);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: kGreen,
        title: Text(appState.t('catalog_title')),
        actions: [const LanguageAction(), IconButton(onPressed: _load, icon: const Icon(Icons.refresh))],
      ),
      body: Column(
        children: [
          SizedBox(
            height: 58,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              children: [
                _chip(null),
                for (final c in kCategories) ...[const SizedBox(width: 8), _chip(c)],
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _items.isEmpty
                    ? Center(child: Text(appState.t('no_products'), style: const TextStyle(fontSize: 16)))
                    : RefreshIndicator(
                        onRefresh: _load,
                        child: ListView.builder(
                          padding: const EdgeInsets.all(12),
                          itemCount: _items.length,
                          itemBuilder: (_, idx) => _productCard(_items[idx]),
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _productCard(Map<String, dynamic> item) {
    final style = listingStateStyle(listingState(item));
    final price = (item['finalPrice'] ?? item['suggestedPriceOptimal'] ?? 0) as num;
    final url = (item['studioImageUrl'] ?? '').toString();
    final fullUrl = url.isEmpty ? '' : (url.startsWith('http') ? url : '${appState.apiBaseUrl}$url');
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () async {
          await Navigator.push(context, MaterialPageRoute(builder: (_) => ReviewScreen(product: item)));
          _load();
        },
        child: Row(
          children: [
            Container(
              width: 96,
              height: 96,
              color: const Color(0xFFFEF3C7),
              child: fullUrl.isEmpty
                  ? const Icon(Icons.image, color: kAmber, size: 40)
                  : Image.network(fullUrl, fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => const Icon(Icons.image, color: kAmber, size: 40)),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(listingTitle(item), maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                    const SizedBox(height: 4),
                    Text(categoryLabel(item['category']?.toString()), style: TextStyle(color: Colors.grey[700], fontSize: 12)),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Text('₹${price.round()}', style: const TextStyle(fontWeight: FontWeight.bold, color: kGreen, fontSize: 16)),
                        const SizedBox(width: 8),
                        Icon(style.icon, size: 16, color: style.color),
                        const SizedBox(width: 2),
                        Flexible(
                          child: Text(style.label,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, color: style.color, fontWeight: FontWeight.w600)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const Icon(Icons.chevron_right),
            const SizedBox(width: 6),
          ],
        ),
      ),
    );
  }
}
