import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/api_service.dart';
import '../services/localization_service.dart';
import '../widgets/common.dart';

const kIndiaPostTrackUrl = 'https://www.indiapost.gov.in/_layouts/15/dop.portal.tracking/trackconsignment.aspx';

/// Orders: for each order the artisan must take a parcel photo and capture live GPS,
/// then books India Post pickup and gets a Speed Post tracking number.
class OrdersScreen extends StatefulWidget {
  const OrdersScreen({super.key});

  @override
  State<OrdersScreen> createState() => _OrdersScreenState();
}

class _OrdersScreenState extends State<OrdersScreen> {
  final _picker = ImagePicker();
  List<Map<String, dynamic>> _orders = [];
  bool _loading = true;
  final Map<String, Uint8List> _photos = {};
  final Map<String, Position> _locations = {};
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    _loadOrders();
  }

  Future<void> _loadOrders() async {
    setState(() => _loading = true);
    final data = await apiService.fetchOrders();
    if (mounted) {
      setState(() {
        _orders = data;
        _loading = false;
      });
    }
  }

  Future<void> _captureGps(String orderId) async {
    setState(() => _busy.add(orderId));
    try {
      if (!await Geolocator.isLocationServiceEnabled()) throw Exception('GPS off');
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        throw Exception('Location permission denied');
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 15)),
      );
      if (mounted) setState(() => _locations[orderId] = pos);
    } catch (e) {
      // Last known position is acceptable on weak-signal village networks.
      final last = await Geolocator.getLastKnownPosition().catchError((_) => null);
      if (last != null) {
        if (mounted) setState(() => _locations[orderId] = last);
      } else if (mounted) {
        showMessage(context, '$e', speak: false, color: Colors.red[700]);
      }
    } finally {
      if (mounted) setState(() => _busy.remove(orderId));
    }
  }

  Future<void> _takePhoto(String orderId) async {
    try {
      final file = await _picker.pickImage(source: ImageSource.camera, imageQuality: 70, maxWidth: 1024);
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (mounted) {
        setState(() => _photos[orderId] = bytes);
        showMessage(context, appState.t('photo_ready'));
      }
    } catch (e) {
      if (mounted) showMessage(context, '$e', speak: false);
    }
  }

  Future<void> _dispatch(Map<String, dynamic> order) async {
    final id = order['orderId'].toString();
    final pos = _locations[id];
    final photo = _photos[id];
    if (pos == null || photo == null) {
      showMessage(context, appState.t('need_photo_gps'), color: Colors.red[700]);
      return;
    }
    setState(() => _busy.add(id));
    final res = await apiService.dispatchOrder(
      orderId: id,
      latitude: pos.latitude,
      longitude: pos.longitude,
      addressNote: appState.artisanName,
      dispatchPhotoBase64: base64Encode(photo),
    );
    if (!mounted) return;
    setState(() {
      _busy.remove(id);
      order['status'] = res['status'];
      order['trackingNumber'] = res['trackingNumber'];
      order['carrier'] = res['carrier'];
      order['liveLocation'] = res['liveLocation'];
    });
    showMessage(context, appState.t('booked_msg', {'id': res['trackingNumber']}), color: kGreen);
  }

  Future<void> _open(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

  @override
  Widget build(BuildContext context) {
    AppScope.watch(context);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: kRust,
        title: Text(appState.t('orders_title')),
        actions: [const LanguageAction(), IconButton(onPressed: _loadOrders, icon: const Icon(Icons.refresh))],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadOrders,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: _orders.isEmpty
                    ? [
                        const SizedBox(height: 120),
                        Center(child: Text(appState.t('no_orders'), style: const TextStyle(fontSize: 16))),
                      ]
                    : _orders.map(_orderCard).toList(),
              ),
            ),
    );
  }

  Widget _orderCard(Map<String, dynamic> order) {
    final id = order['orderId'].toString();
    final tracking = (order['trackingNumber'] ?? '').toString();
    final dispatched = tracking.isNotEmpty;
    final pos = _locations[id];
    final photo = _photos[id];
    final busy = _busy.contains(id);

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text(id, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16))),
                Chip(
                  avatar: Icon(dispatched ? Icons.local_shipping : Icons.inventory_2, size: 18, color: dispatched ? kGreen : kAmber),
                  label: Text(appState.t(dispatched ? 'status_dispatched' : 'status_ready')),
                  backgroundColor: dispatched ? const Color(0xFFDCFCE7) : const Color(0xFFFEF3C7),
                ),
              ],
            ),
            Text('${order['productTitle'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
            const SizedBox(height: 6),
            _row(Icons.person, appState.t('buyer'), '${order['buyerName'] ?? ''}'),
            _row(Icons.numbers, appState.t('quantity'), '${order['quantity'] ?? ''}'),
            _row(Icons.currency_rupee, appState.t('total'), '₹${order['totalAmountInr'] ?? ''}'),
            _row(Icons.place, appState.t('deliver_to'), '${order['destination'] ?? ''}'),
            const Divider(height: 24),
            if (dispatched) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: const Color(0xFFDCFCE7), borderRadius: BorderRadius.circular(12)),
                child: Row(
                  children: [
                    const Icon(Icons.local_post_office, color: kGreen, size: 30),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SelectableText(tracking,
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Color(0xFF14532D))),
                          Text('${order['carrier'] ?? 'India Post'}', style: const TextStyle(fontSize: 12)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: tracking));
                  await _open(kIndiaPostTrackUrl);
                },
                icon: const Icon(Icons.travel_explore),
                label: Text(appState.t('track_parcel')),
              ),
            ] else ...[
              Row(
                children: [
                  Expanded(
                    child: _stepButton(
                      done: photo != null,
                      icon: Icons.camera_alt,
                      label: appState.t(photo != null ? 'photo_ready' : 'take_dispatch_photo'),
                      onTap: () => _takePhoto(id),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _stepButton(
                      done: pos != null,
                      icon: Icons.my_location,
                      label: pos != null
                          ? appState.t('gps_ok', {'lat': pos.latitude.toStringAsFixed(4), 'lng': pos.longitude.toStringAsFixed(4)})
                          : appState.t('capture_gps'),
                      onTap: () => _captureGps(id),
                    ),
                  ),
                ],
              ),
              if (photo != null) ...[
                const SizedBox(height: 8),
                ClipRRect(borderRadius: BorderRadius.circular(12), child: Image.memory(photo, height: 120, fit: BoxFit.cover)),
              ],
              if (pos != null)
                TextButton.icon(
                  onPressed: () => _open('https://www.google.com/maps?q=${pos.latitude},${pos.longitude}'),
                  icon: const Icon(Icons.map),
                  label: Text(appState.t('view_map')),
                ),
              const SizedBox(height: 8),
              BigButton(
                icon: Icons.local_post_office,
                label: appState.t('book_india_post'),
                color: kRust,
                busy: busy,
                onPressed: (photo != null && pos != null) ? () => _dispatch(order) : null,
              ),
              if (photo == null || pos == null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(appState.t('need_photo_gps'), textAlign: TextAlign.center, style: TextStyle(color: Colors.grey[700])),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _row(IconData icon, String label, String value) => Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 16, color: Colors.grey[700]),
            const SizedBox(width: 6),
            Text('$label: ', style: TextStyle(color: Colors.grey[700])),
            Expanded(child: Text(value, style: const TextStyle(fontWeight: FontWeight.w600))),
          ],
        ),
      );

  Widget _stepButton({required bool done, required IconData icon, required String label, required VoidCallback onTap}) =>
      OutlinedButton(
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
          backgroundColor: done ? const Color(0xFFDCFCE7) : null,
          side: BorderSide(color: done ? kGreen : kBorder, width: 2),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        onPressed: onTap,
        child: Column(
          children: [
            Icon(done ? Icons.check_circle : icon, color: done ? kGreen : kRust, size: 28),
            const SizedBox(height: 4),
            Text(label, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12)),
          ],
        ),
      );
}
