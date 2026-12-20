import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/api_service.dart';
import '../services/localization_service.dart';
import '../widgets/common.dart';

class _Buyer {
  final String name;
  final String typeKey;
  final List<String> wantsCategoryIds;
  final int moq;
  final IconData icon;
  final Color color;
  const _Buyer(this.name, this.typeKey, this.wantsCategoryIds, this.moq, this.icon, this.color);
}

const _kBuyers = [
  _Buyer('ONDC Craft & Handloom Network', 'buyer_ondc', ['textiles', 'pottery', 'painting'], 10, Icons.hub, Color(0xFF1D4ED8)),
  _Buyer('GeM – Government e-Marketplace', 'buyer_gem', ['wood', 'textiles', 'bamboo'], 25, Icons.account_balance, Color(0xFF7C3AED)),
  _Buyer('Craft Wholesale Hub (Delhi / Mumbai)', 'buyer_wholesale', ['textiles', 'jewelry', 'pottery'], 15, Icons.store_mall_directory, Color(0xFF0F766E)),
];

/// Bulk buyers: shareable online shop link (WhatsApp) + ONDC / GeM / B2B buyer cards.
class B2bScreen extends StatefulWidget {
  const B2bScreen({super.key});

  @override
  State<B2bScreen> createState() => _B2bScreenState();
}

class _B2bScreenState extends State<B2bScreen> {
  int _approvedCount = 0;

  @override
  void initState() {
    super.initState();
    apiService.fetchListings().then((items) {
      if (mounted) setState(() => _approvedCount = items.where(_isOnSale).length);
    });
  }

  /// Counts what buyers can actually see: on AWS only admin-verified listings;
  /// the laptop server has no verification step, so approved is enough there.
  static bool _isOnSale(Map<String, dynamic> i) {
    if (i['status'] != 'APPROVED') return false;
    return !appState.usingAwsServer || i['verificationStatus'] == 'VERIFIED';
  }

  String get _shopUrl => appState.storefrontUrl;

  Future<void> _shareWhatsApp() async {
    final text = appState.t('whatsapp_msg', {'url': _shopUrl});
    final uri = Uri.parse('https://wa.me/?text=${Uri.encodeComponent(text)}');
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication) && mounted) {
      showMessage(context, _shopUrl, speak: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    AppScope.watch(context);
    return Scaffold(
      appBar: AppBar(backgroundColor: kBlue, title: Text(appState.t('b2b_title')), actions: const [LanguageAction()]),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [Color(0xFF1D4ED8), Color(0xFF0F766E)]),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.storefront, color: Colors.white, size: 32),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(appState.t('storefront_title'),
                          style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                    ),
                    SpeakButton(appState.t('storefront_title'), color: Colors.white),
                  ],
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(8)),
                  child: Text(_shopUrl, style: const TextStyle(color: Colors.white, fontSize: 12)),
                ),
                const SizedBox(height: 6),
                Text('✓ $_approvedCount  ${appState.t('status_approved')}',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF25D366),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    onPressed: _shareWhatsApp,
                    icon: const Icon(Icons.share, size: 24),
                    label: Text(appState.t('share_whatsapp'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Text(appState.t('active_buyers'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 10),
          ..._kBuyers.map(_buyerCard),
        ],
      ),
    );
  }

  Widget _buyerCard(_Buyer b) {
    final wants = b.wantsCategoryIds
        .map((id) => kCategories.firstWhere((c) => c.id == id))
        .toList();
    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: b.color.withValues(alpha: 0.3), width: 1.5),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(radius: 24, backgroundColor: b.color.withValues(alpha: 0.12), child: Icon(b.icon, color: b.color)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(b.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                      Text(appState.t(b.typeKey), style: TextStyle(color: b.color, fontWeight: FontWeight.w600, fontSize: 13)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text('${appState.t('looking_for')}:', style: TextStyle(color: Colors.grey[700], fontSize: 13)),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: wants
                  .map((c) => Chip(
                        avatar: Icon(c.icon, size: 16, color: b.color),
                        label: Text(appState.t(c.labelKey), style: const TextStyle(fontSize: 12)),
                        visualDensity: VisualDensity.compact,
                      ))
                  .toList(),
            ),
            const SizedBox(height: 6),
            Text(appState.t('min_order', {'n': b.moq}), style: TextStyle(color: Colors.grey[800])),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: () => showMessage(context, appState.t('quote_sent', {'name': b.name}), color: kGreen),
                icon: const Icon(Icons.send),
                label: Text(appState.t('send_quote')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
