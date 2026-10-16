import 'package:picakeep/foundation/app_update_version.dart';

/// These are public download shares, not NAS login credentials.
const appUpdateFeiniuShareUrl = 'https://share.fnnas.net/s/8be5e7ccc7db4629bb';
const appUpdateLanzouShareUrl = 'https://lingyusheng.lanzoul.com/b0341pxhmh';
const appUpdateLanzouPassword = '1145';

typedef AppUpdateLoader = Future<AppUpdateRelease> Function();

class AppUpdateRelease {
  const AppUpdateRelease({
    required this.version,
    this.notes = '',
    this.sourceName = '飞牛分享',
    this.fileName,
  });

  final AppUpdateVersion version;
  final String notes;
  final String sourceName;
  final String? fileName;
}

/// A safe, user-facing error. Never display raw responses or NAS session data.
class AppUpdateException implements Exception {
  const AppUpdateException(this.message);

  final String message;

  @override
  String toString() => message;
}
