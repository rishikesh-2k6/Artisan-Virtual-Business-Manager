import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/api_service.dart';
import '../services/auth_service.dart';
import '../services/localization_service.dart';
import '../widgets/common.dart';
import 'b2b_screen.dart';
import 'capture_screen.dart';
import 'catalog_screen.dart';
import 'login_screen.dart';
import 'orders_screen.dart';

/// Screen 3: the 4-partition village-friendly home page.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  bool _serverOnline = false;
  bool _checking = false;
  String? _updateUrl;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pingServer();
    apiService.newerAppInstallUrl().then((url) {
      if (mounted && url != null) setState(() => _updateUrl = url);
    });
  }

  Future<void> _deleteAccount() async {
    final first = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(appState.t('delete_account')),
        content: Text(appState.t('delete_account_confirm')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(appState.t('cancel'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(appState.t('delete_account')),
          ),
        ],
      ),
    );
    if (first != true || !mounted) return;
    showMessage(context, appState.t('please_wait'), speak: false);
    final ok = await apiService.deleteAccount();
    if (!mounted) return;
    if (!ok) {
      showMessage(context, appState.t('delete_failed'), color: Colors.red[700]);
      return;
    }
    await authService.signOut();
    if (!mounted) return;
    showMessage(context, appState.t('account_deleted'));
    Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => const LoginScreen()), (_) => false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Check again whenever the artisan comes back to the app (network may be back).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _pingServer();
  }

  Future<void> _pingServer() async {
    if (_checking) return;
    setState(() => _checking = true);
    final ok = await apiService.checkHealth();
    if (mounted) {
      setState(() {
        _serverOnline = ok;
        _checking = false;
      });
    }
  }

  void _openServerDialog() {
    final ctrl = TextEditingController(text: appState.apiBaseUrl);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(appState.t('server_url')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Emulator: http://10.0.2.2:8000\nUSB (adb reverse): http://127.0.0.1:8000\nAWS: https://<api-id>.execute-api.ap-south-1.amazonaws.com',
                style: TextStyle(fontSize: 12)),
            const SizedBox(height: 10),
            TextField(controller: ctrl, keyboardType: TextInputType.url),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(appState.t('cancel'))),
          FilledButton(
            onPressed: () async {
              await appState.setApiBaseUrl(ctrl.text);
              if (ctx.mounted) Navigator.pop(ctx);
              _pingServer();
            },
            child: Text(appState.t('save')),
          ),
        ],
      ),
    );
  }

  Future<void> _logout() async {
    await authService.signOut();
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => const LoginScreen()), (_) => false);
  }

  void _open(Widget screen) => Navigator.push(context, MaterialPageRoute(builder: (_) => screen));

  @override
  Widget build(BuildContext context) {
    AppScope.watch(context);
    return Scaffold(
      appBar: AppBar(
        // Developer setting: long-press the title to change the server address.
        title: GestureDetector(
          onLongPress: _openServerDialog,
          child: Text(appState.t('home_title')),
        ),
        actions: [
          const LanguageAction(),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert, color: Colors.white),
            onSelected: (v) {
              if (v == 'logout') _logout();
              if (v == 'privacy') openPrivacyPolicy(context);
              if (v == 'delete') _deleteAccount();
            },
            itemBuilder: (_) => [
              PopupMenuItem(value: 'logout', child: ListTile(leading: const Icon(Icons.logout), title: Text(appState.t('logout')))),
              PopupMenuItem(
                  value: 'privacy',
                  child: ListTile(leading: const Icon(Icons.privacy_tip_outlined), title: Text(appState.t('privacy_policy')))),
              if (appState.hasServerAccount)
                PopupMenuItem(
                  value: 'delete',
                  child: ListTile(
                    leading: Icon(Icons.delete_forever, color: Colors.red.shade700),
                    title: Text(appState.t('delete_account'), style: TextStyle(color: Colors.red.shade700)),
                  ),
                ),
            ],
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_updateUrl != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: MaterialBanner(
                  backgroundColor: const Color(0xFFDBEAFE),
                  leading: const Icon(Icons.system_update, color: kBlue),
                  content: Text(appState.t('update_available'), style: const TextStyle(fontWeight: FontWeight.w600)),
                  actions: [
                    FilledButton(
                      onPressed: () => launchUrl(Uri.parse(_updateUrl!), mode: LaunchMode.externalApplication),
                      child: Text(appState.t('update_btn')),
                    ),
                  ],
                ),
              ),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: kBorder),
              ),
              child: Row(
                children: [
                  const CircleAvatar(
                    radius: 24,
                    backgroundColor: Color(0xFFFEF3C7),
                    child: Icon(Icons.verified, color: kBrown, size: 28),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(appState.t('hello', {'name': appState.artisanName}),
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                        Text(
                          '${appState.t(appState.occupationKey)} • ${appState.aadhaarMasked}',
                          style: TextStyle(fontSize: 12, color: Colors.grey[700]),
                        ),
                        const SizedBox(height: 4),
                        InkWell(
                          onTap: _pingServer, // tap to check the connection again
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_checking)
                                const SizedBox(
                                    width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                              else
                                Icon(_serverOnline ? Icons.cloud_done : Icons.cloud_off,
                                  size: 16, color: _serverOnline ? kGreen : Colors.grey),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  appState.t(_serverOnline ? 'server_online' : 'offline_mode'),
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 12, color: _serverOnline ? kGreen : Colors.grey[700]),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Text(appState.t('home_subtitle'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                ),
                SpeakButton(appState.t('home_subtitle')),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: GridView.count(
                crossAxisCount: 2,
                mainAxisSpacing: 14,
                crossAxisSpacing: 14,
                childAspectRatio: 0.82,
                children: [
                  _PartitionCard(
                    icon: Icons.add_a_photo,
                    color: kAmber,
                    bgColor: const Color(0xFFFEF3C7),
                    title: appState.t('p1_title'),
                    subtitle: appState.t('p1_sub'),
                    onTap: () => _open(const CaptureScreen()),
                  ),
                  _PartitionCard(
                    icon: Icons.category,
                    color: kGreen,
                    bgColor: const Color(0xFFDCFCE7),
                    title: appState.t('p2_title'),
                    subtitle: appState.t('p2_sub'),
                    onTap: () => _open(const CatalogScreen()),
                  ),
                  _PartitionCard(
                    icon: Icons.storefront,
                    color: kBlue,
                    bgColor: const Color(0xFFDBEAFE),
                    title: appState.t('p3_title'),
                    subtitle: appState.t('p3_sub'),
                    onTap: () => _open(const B2bScreen()),
                  ),
                  _PartitionCard(
                    icon: Icons.local_shipping,
                    color: kRust,
                    bgColor: const Color(0xFFFFEDD5),
                    title: appState.t('p4_title'),
                    subtitle: appState.t('p4_sub'),
                    onTap: () => _open(const OrdersScreen()),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PartitionCard extends StatelessWidget {
  final IconData icon;
  final Color color;
  final Color bgColor;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _PartitionCard({
    required this.icon,
    required this.color,
    required this.bgColor,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: 0.4), width: 2),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10, offset: const Offset(0, 4))],
        ),
        // Speaker floats in the corner so long titles (Tamil, Malayalam…) keep room for both lines.
        child: Stack(
          children: [
            Positioned.fill(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const SizedBox(height: 14),
                  CircleAvatar(radius: 30, backgroundColor: bgColor, child: Icon(icon, size: 34, color: color)),
                  const SizedBox(height: 8),
                  Flexible(
                    child: Text(
                      title,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 16, height: 1.2, fontWeight: FontWeight.bold, color: color),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, height: 1.2, color: Colors.grey[700]),
                  ),
                ],
              ),
            ),
            PositionedDirectional(
              top: -6,
              end: -10,
              child: SpeakButton('$title. $subtitle', color: color, size: 22),
            ),
          ],
        ),
      ),
    );
  }
}
