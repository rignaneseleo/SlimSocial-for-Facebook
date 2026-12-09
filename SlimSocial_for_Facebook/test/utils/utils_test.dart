import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_plus/share_plus.dart';
// `share_plus` re-exports the result types but not the platform class the
// instance is swapped on, so this comes from the interface package directly.
// ignore: depend_on_referenced_packages
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart'
    show SharePlatform;
import 'package:slimsocial_for_facebook/utils/utils.dart';

/// The smallest valid PNG: a 1x1 transparent pixel.
const String _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
    '/58BAAAA//8DAAM=';

/// Records what would have reached the share sheet.
///
/// A subclass rather than a mock: [SharePlatform]'s own constructor carries
/// the token the interface verifies, so nothing more is needed to stand in for
/// the platform here.
class _RecordingSharePlatform extends SharePlatform {
  final List<List<XFile>> shared = [];

  @override
  Future<ShareResult> shareXFiles(
    List<XFile> files, {
    String? subject,
    String? text,
    Rect? sharePositionOrigin,
    List<String>? fileNameOverrides,
  }) async {
    shared.add(files);
    return const ShareResult('', ShareResultStatus.success);
  }
}

void main() {
  group('capitalize', () {
    test('upper-cases the first letter and lower-cases the rest', () {
      expect('settings'.capitalize(), 'Settings');
      expect('SETTINGS'.capitalize(), 'Settings');
    });

    test('returns an empty string instead of throwing', () {
      // A missing translation resolves to '', and indexing it used to throw a
      // RangeError while the settings screen was being built.
      expect(''.capitalize(), '');
    });

    test('handles a single character', () {
      expect('a'.capitalize(), 'A');
    });
  });

  group('isNullOrEmpty', () {
    test('treats null, empty and blank as empty', () {
      expect(null.isNullOrEmpty(), isTrue);
      expect(''.isNullOrEmpty(), isTrue);
      expect('   '.isNullOrEmpty(), isTrue);
    });

    test('treats real content as not empty', () {
      expect('a'.isNullOrEmpty(), isFalse);
    });
  });

  group('saveBlobDownload', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    const toastChannel = MethodChannel('PonnamKarthik/fluttertoast');
    late List<MethodCall> toasts;
    late _RecordingSharePlatform share;

    setUp(() {
      toasts = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(toastChannel, (call) async {
            toasts.add(call);
            return true;
          });
      share = _RecordingSharePlatform();
      SharePlatform.instance = share;
      //a plain global outlives the test that set it
      blobDownloadPending = false;
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(toastChannel, null);
    });

    test('hands an unrequested file to the share sheet', () async {
      saveBlobDownload(
        jsonEncode({
          'type': 'image/png',
          'data': 'data:image/png;base64,$_pngBase64',
        }),
      );
      await pumpEventQueue();

      expect(share.shared, hasLength(1));
      final file = share.shared.single.single;
      expect(file.mimeType, 'image/png');
      // A PNG starts with the eight-byte signature.
      expect((await file.readAsBytes()).sublist(0, 4), [
        0x89,
        0x50,
        0x4E,
        0x47,
      ]);
    });

    group('a Save the reader started', () {
      const downloadsChannel = MethodChannel('slimsocial/downloads');
      late List<MethodCall> saves;

      String pngMessage() => jsonEncode({
        'type': 'image/png',
        'data': 'data:image/png;base64,$_pngBase64',
      });

      void answerSaves(Object? Function(MethodCall) answer) {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(downloadsChannel, (call) async {
              saves.add(call);
              return answer(call);
            });
      }

      setUp(() {
        saves = [];
        blobDownloadPending = true;
        resetDirectSaveRateLimit();
      });

      tearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(downloadsChannel, null);
      });

      test('goes straight into Downloads', () async {
        // #363: Save opened the share sheet, and on phones whose file manager
        // is not a share target nothing could be kept.
        answerSaves((_) => 'content://media/external/downloads/1');
        saveBlobDownload(pngMessage());
        await pumpEventQueue();

        expect(saves, hasLength(1));
        final args = saves.single.arguments as Map;
        expect(args['mimeType'], 'image/png');
        expect(args['name'] as String, endsWith('.png'));
        expect((args['bytes'] as Uint8List).sublist(0, 4), [
          0x89,
          0x50,
          0x4E,
          0x47,
        ]);
        expect(share.shared, isEmpty);
        expect((toasts.single.arguments as Map)['msg'], 'image_saved');
      });

      test('falls back to the share sheet when the write fails', () async {
        // The native side answers null on Android 9 and older, and when the
        // write itself fails.
        answerSaves((_) => null);
        saveBlobDownload(pngMessage());
        await pumpEventQueue();

        expect(saves, hasLength(1));
        expect(share.shared, hasLength(1));
        expect(toasts, isEmpty);
      });

      test('falls back to the share sheet without the native side', () async {
        // No handler registered: the call ends in MissingPluginException.
        saveBlobDownload(pngMessage());
        await pumpEventQueue();

        expect(share.shared, hasLength(1));
        expect(toasts, isEmpty);
      });

      test(
        'falls back to the share sheet when the native side throws',
        () async {
          answerSaves((_) => throw PlatformException(code: 'bad_args'));
          saveBlobDownload(pngMessage());
          await pumpEventQueue();

          expect(saves, hasLength(1));
          expect(share.shared, hasLength(1));
          expect(toasts, isEmpty);
        },
      );

      test('writes only images directly', () async {
        // The page names the type, so a script could ask for an .apk or .html
        // to land in Downloads. Anything but an image goes to the share sheet.
        answerSaves((_) => 'content://media/external/downloads/1');
        saveBlobDownload(
          jsonEncode({
            'type': 'application/vnd.android.package-archive',
            'data': 'data:application/octet-stream;base64,$_pngBase64',
          }),
        );
        await pumpEventQueue();

        expect(saves, isEmpty);
        expect(share.shared, hasLength(1));
      });

      test('writes one file per pending Save', () async {
        // The first message answers the Save; a second one is not the
        // reader's download. The rate limit is reset in between, so only the
        // cleared flag can stop the second write.
        answerSaves((_) => 'content://media/external/downloads/1');
        saveBlobDownload(pngMessage());
        await pumpEventQueue();
        resetDirectSaveRateLimit();
        saveBlobDownload(pngMessage());
        await pumpEventQueue();

        expect(saves, hasLength(1));
        expect(share.shared, hasLength(1));
      });

      test('writes at most one file per gap, even with a new Save', () async {
        // A script can start blob downloads in a loop, and each one sets the
        // pending flag. The rate limit caps how often that reaches storage.
        answerSaves((_) => 'content://media/external/downloads/1');
        saveBlobDownload(pngMessage());
        await pumpEventQueue();
        blobDownloadPending = true;
        saveBlobDownload(pngMessage());
        await pumpEventQueue();

        expect(saves, hasLength(1));
        expect(share.shared, hasLength(1));
      });
      test('never writes a file the reader did not ask for', () async {
        // Any script on the page can post a file on the channel. Without a
        // pending Save it goes to the share sheet, which asks the reader first.
        blobDownloadPending = false;
        answerSaves((_) => 'content://media/external/downloads/1');
        saveBlobDownload(pngMessage());
        await pumpEventQueue();

        expect(saves, isEmpty);
        expect(share.shared, hasLength(1));
      });
    });

    group('mayWriteDirectly', () {
      final now = DateTime(2026, 12, 7);

      setUp(resetDirectSaveRateLimit);

      test('accepts an image of normal size', () {
        expect(mayWriteDirectly('image/jpeg', 2 * 1024 * 1024, now), isTrue);
        expect(mayWriteDirectly('IMAGE/PNG', 10, now), isTrue);
      });

      test('refuses other types', () {
        // The page names the type, and the file extension comes from it.
        expect(mayWriteDirectly('image/apk', 10, now), isFalse);
        expect(mayWriteDirectly('image/html', 10, now), isFalse);
        expect(mayWriteDirectly('image/svg+xml', 10, now), isFalse);
        expect(mayWriteDirectly('video/mp4', 10, now), isFalse);
        expect(mayWriteDirectly('text/html', 10, now), isFalse);
        expect(mayWriteDirectly('', 10, now), isFalse);
      });

      test('refuses a file over the size cap', () {
        expect(
          mayWriteDirectly('image/jpeg', directSaveMaxBytes + 1, now),
          isFalse,
        );
      });
    });

    group('blobDownloadPending', () {
      test('expires when the page never answers', () {
        markBlobDownloadRequestedAt(
          DateTime.now().subtract(
            blobDownloadWindow + const Duration(seconds: 1),
          ),
        );
        expect(blobDownloadPending, isFalse);
      });

      test('is not pending once cleared', () {
        blobDownloadPending = true;
        expect(blobDownloadPending, isTrue);
        blobDownloadPending = false;
        expect(blobDownloadPending, isFalse);
      });
    });

    test('tells the reader when the page could not read the blob', () async {
      // #363: Facebook revokes the blob url as soon as it has clicked its own
      // download link. The reader has already seen "Downloading...", so the
      // failure has to end in a word rather than in silence.
      blobDownloadPending = true;
      saveBlobDownload(jsonEncode({'error': 'unavailable'}));
      await pumpEventQueue();

      expect(share.shared, isEmpty);
      expect(toasts, hasLength(1));
      // `.tr()` yields the raw key here: no localization is loaded.
      expect((toasts.single.arguments as Map)['msg'], 'error_trylater');
    });

    test('stays silent on a failure the reader never asked for', () async {
      // The channel is open to every script the page carries, so a bare
      // `{"error":1}` posted on it would otherwise raise "try later" over a
      // reader who tapped nothing at all.
      saveBlobDownload(jsonEncode({'error': 'unavailable'}));
      await pumpEventQueue();

      expect(share.shared, isEmpty);
      expect(toasts, isEmpty);
    });

    test('reports one failure only once', () async {
      // The flag is cleared by the message that answers it: a second
      // `{"error":1}` is no longer the reader's download.
      blobDownloadPending = true;
      saveBlobDownload(jsonEncode({'error': 'unavailable'}));
      saveBlobDownload(jsonEncode({'error': 'unavailable'}));
      await pumpEventQueue();

      expect(toasts, hasLength(1));
    });

    test('stays silent on a message that is not ours', () async {
      // Any script on the page can post on the channel, and a toast for each
      // one would be a way to shout at the reader from inside a page.
      saveBlobDownload('not json at all');
      await pumpEventQueue();

      expect(share.shared, isEmpty);
      expect(toasts, isEmpty);
    });
  });
}
