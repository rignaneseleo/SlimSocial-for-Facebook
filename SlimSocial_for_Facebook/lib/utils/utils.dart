import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_custom_tabs/flutter_custom_tabs.dart';
import 'package:flutter_file_downloader/flutter_file_downloader.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:open_file_plus/open_file_plus.dart';
import 'package:share_plus/share_plus.dart';
import 'package:slimsocial_for_facebook/controllers/fb_controller.dart';
import 'package:slimsocial_for_facebook/style/color_schemes.g.dart';
import 'package:slimsocial_for_facebook/utils/download_request.dart';
// flutter_custom_tabs also exports `launchUrl`, so this one needs a prefix.
import 'package:url_launcher/url_launcher.dart' as url_launcher;

Future<void> launchInAppUrl(BuildContext context, String url) async {
  try {
    if (PrefController.usesSystemBrowser()) {
      await url_launcher.launchUrl(
        Uri.parse(url),
        mode: url_launcher.LaunchMode.externalApplication,
      );
      return;
    }

    await launchUrl(
      Uri.parse(url),
      customTabsOptions: const CustomTabsOptions(
        showTitle: true,
        urlBarHidingEnabled: false,
        shareState: CustomTabsShareState.on,
        colorSchemes: CustomTabsColorSchemes(
          colorScheme: CustomTabsColorScheme.light,
        ),
        browser: CustomTabsBrowserConfiguration(
          prefersDefaultBrowser: true,
          fallbackCustomTabs: <String>[
            // ref. https://play.google.com/store/apps/details?id=org.mozilla.firefox
            'org.mozilla.firefox',
            // ref. https://play.google.com/store/apps/details?id=com.microsoft.emmx
            'com.microsoft.emmx',
          ],
        ),
      ),
    );
  } catch (e) {
    // An exception is thrown if browser app is not installed on Android device.
    debugPrint(e.toString());
  }
}

void showToast(String text) => Fluttertoast.showToast(
      msg: text,
      toastLength: Toast.LENGTH_SHORT,
      gravity: ToastGravity.BOTTOM,
      backgroundColor: FacebookColors.blue,
      textColor: FacebookColors.white,
      fontSize: 16,
    );

extension StringExtension on String {
  String capitalize() {
    //a missing translation resolves to an empty string, and indexing it
    //used to throw a RangeError while building the settings screen
    if (isEmpty) return this;
    return "${this[0].toUpperCase()}${substring(1).toLowerCase()}";
  }
}

extension StringNullExtension on String? {
  bool isNullOrEmpty() {
    if (this == null) return true;
    if (this!.trim().isEmpty) return true;

    return false;
  }
}

Future<String?> downloadImage(String url) async {
  final file = await FileDownloader.downloadFile(
    url: url,
    onDownloadError: (String? error) {
      showToast("error_trylater".tr());
    },
  );
  return file?.path;
}

/// Downloads [url] into Downloads, tells the reader, and opens it.
///
/// Lives here rather than on a screen because two callers have to behave the
/// same way: the app bar's save button, and the navigation delegate, which is
/// where Facebook's own Save menu item lands (#348). Duplicating the toasts is
/// how the two drifted apart before.
Future<void> saveImageFromUrl(String url) async {
  showToast("${"downloading".tr()}...");
  final path = await downloadImage(url);
  if (path == null) return;

  showToast('image_saved'.tr());
  //not awaited: the toast is the confirmation, and opening the viewer is a
  //convenience that must not hold up the caller
  unawaited(OpenFile.open(path));
}

/// Whether a `blob:` Save the reader started is still waiting for its bytes.
///
/// The download channel is registered on the page, so any script the page
/// carries can post on it whenever it likes — including a bare `{"error":1}`
/// that would otherwise raise "try later" over a reader who tapped nothing.
/// Only the navigation delegate sets this, immediately before it asks the page
/// for the bytes, so the toast can be limited to a Save that actually started.
///
/// A plain global rather than state on a screen: the feed and Messenger each
/// have their own screen, but only one download can be in flight at a time,
/// and [saveBlobDownload] is reached from a channel callback that has no
/// screen of its own.
///
/// The flag expires after [blobDownloadWindow]: if the page never answers
/// (it navigated away, or its script threw), a later message must not find
/// it still set.
bool get blobDownloadPending {
  final at = _blobDownloadRequestedAt;
  return at != null && DateTime.now().difference(at) < blobDownloadWindow;
}

set blobDownloadPending(bool pending) =>
    _blobDownloadRequestedAt = pending ? DateTime.now() : null;

DateTime? _blobDownloadRequestedAt;

/// Backdates the pending Save, to test its expiry.
@visibleForTesting
void markBlobDownloadRequestedAt(DateTime at) => _blobDownloadRequestedAt = at;

/// How long a started `blob:` Save waits for its bytes.
const Duration blobDownloadWindow = Duration(seconds: 30);

/// Minimum time between two direct writes into Downloads. A second file
/// inside this gap goes to the share sheet.
const Duration directSaveGap = Duration(seconds: 5);

/// Largest file written directly; a larger one goes to the share sheet, so a
/// huge payload is never copied across the platform channel.
const int directSaveMaxBytes = 15 * 1024 * 1024;

DateTime? _lastDirectSaveAt;

/// Resets the direct-save rate limit between tests.
@visibleForTesting
void resetDirectSaveRateLimit() => _lastDirectSaveAt = null;

/// Extensions a direct write may carry. The page names the MIME type, and the
/// file name is built from it, so `image/apk` or `image/svg+xml` must not pass
/// on the `image/` prefix alone.
const Set<String> _directSaveExtensions = {
  'jpg',
  'jpeg',
  'png',
  'gif',
  'webp',
  'heic',
  'heif',
  'avif',
  'bmp',
};

/// Whether a file of [mimeType] and [length] bytes may be written straight
/// into Downloads at [now]: a raster image type, not too large, and not too
/// soon after the last direct write.
bool mayWriteDirectly(String mimeType, int length, DateTime now) {
  if (!mimeType.toLowerCase().startsWith('image/')) return false;
  if (!_directSaveExtensions.contains(extensionForMimeType(mimeType))) {
    return false;
  }
  if (length > directSaveMaxBytes) return false;
  final last = _lastDirectSaveAt;
  return last == null || now.difference(last) >= directSaveGap;
}

/// Native side of [saveBytesToDownloads], registered in `MainActivity.kt`.
const MethodChannel _downloadsChannel = MethodChannel('slimsocial/downloads');

/// Writes [bytes] into the shared Downloads folder as [name].
///
/// Returns false when the file could not be written: Android 9 or older
/// (MediaStore.Downloads needs Android 10), a platform without the channel,
/// or a write that failed. The caller then falls back to the share sheet.
Future<bool> saveBytesToDownloads(
  Uint8List bytes,
  String name,
  String mimeType,
) async {
  try {
    final uri = await _downloadsChannel.invokeMethod<String>(
      'saveToDownloads',
      {'bytes': bytes, 'name': name, 'mimeType': mimeType},
    );
    return uri != null;
  } on MissingPluginException {
    return false;
  } on PlatformException catch (e) {
    debugPrint("saveToDownloads failed: ${e.code}");
    return false;
  } on Object catch (e) {
    //whatever went wrong, the share sheet is still a way to keep the file
    debugPrint("saveToDownloads failed: ${e.runtimeType}");
    return false;
  }
}

/// Saves a file the page read out of a `blob:` url (#363).
///
/// An image goes straight into Downloads when a Save is pending (see
/// [blobDownloadPending]) and [mayWriteDirectly] allows it. Everything else
/// goes to the share sheet, which asks the reader before anything is kept: a
/// file with no pending Save, a non-image type, a file over
/// [directSaveMaxBytes], a second file inside [directSaveGap], Android 9 or
/// older, and a failed write.
///
/// The pending flag is set by any `blob:` download the page starts, and the
/// WebView cannot tell whether a tap started it. So a page script can still
/// cause a direct write: at most one image every [directSaveGap], never a
/// file of another type.
///
/// [message] is what `CustomJs.fetchBlobFunc` posted.
/// [parseBlobDownloadMessage] does the deciding, because this is hostile
/// input: any script on the page can post on a channel the app registers. A
/// rejected message is described, never quoted — `debugPrint` output is
/// collected as a breadcrumb on whatever is reported next.
void saveBlobDownload(String message) {
  final result = parseBlobDownloadMessage(message);

  //whatever the page posted, the download it could belong to is over: clear
  //the flag before anything can return early, so one failed Save cannot leave
  //a later unprompted `{"error":1}` armed to toast
  final wasPending = blobDownloadPending;
  blobDownloadPending = false;

  //the reader has already seen "Downloading...", so a download the page could
  //not read has to end in a word rather than in nothing at all (#363). With
  //nothing pending the same message is a page shouting at a reader who tapped
  //nothing, so it ends in silence — as does a message that is not ours at all
  if (result is BlobDownloadFailed) {
    if (wasPending) showToast("error_trylater".tr());
    return;
  }
  if (result is! BlobDownloadFile) {
    debugPrint("ignored blob download: ${message.length} chars");
    return;
  }
  final blob = result;
  final name = blobShareFileName(blob.mimeType, DateTime.now());

  //the channel callback is synchronous; the save runs on its own
  unawaited(_deliverBlob(blob, name, requested: wasPending));
}

Future<void> _deliverBlob(
  BlobDownloadFile blob,
  String name, {
  required bool requested,
}) async {
  final now = DateTime.now();
  if (requested && mayWriteDirectly(blob.mimeType, blob.bytes.length, now)) {
    //claimed before the write, so two files arriving together cannot both
    //pass the rate limit
    _lastDirectSaveAt = now;
    if (await saveBytesToDownloads(blob.bytes, name, blob.mimeType)) {
      showToast('image_saved'.tr());
      return;
    }
  }

  //there is nothing to do with the sheet's outcome: the reader either picks a
  //target or dismisses it. `XFile.fromData` drops `name` outside the web, and
  //share_plus then names the temp file `<uuid>.<extensionFromMime>`, which is
  //`.jpe` for a jpeg (#379). `fileNameOverrides` is the name share_plus writes
  //the file under.
  await Share.shareXFiles(
    [XFile.fromData(blob.bytes, mimeType: blob.mimeType, name: name)],
    fileNameOverrides: [name],
  );
}
