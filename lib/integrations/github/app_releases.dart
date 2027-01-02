import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart';

import '../../core/json.dart';
import '../../core/network.dart';
import '../../domain/app_version.dart';

const releaseRepository = 'shirumesu/MelonBanG';
final releasePage = Uri.https('github.com', '/$releaseRepository/releases');

/// Public half of the P-256 key CI signs every release manifest with.
const _manifestKey =
    '04c9e5d6daccf8aa367d38e103c1f27dd70e8643c741f7f0aa49f0e9c9c7eae179'
    '4bc9445978d49ed1fd6adbdecc42bc41627b83d8a1360a1c818eb5eb24ee0b89';

class ReleaseFile {
  const ReleaseFile(this.urls, this.sha256, this.size);
  final List<Uri> urls;
  final String sha256;
  final int size;
}

class AppRelease {
  const AppRelease(this.version, this.notes, this.package);
  final String version;
  final String notes;

  final ReleaseFile package;
}

/// Reads the public release feed and files rather than the REST API, which
/// allows 60 unauthenticated requests per IP an hour and runs out on shared
/// proxy exits. A package is trusted only through the signed `manifest.json`
/// that names it.
class AppReleases {
  AppReleases(this.api);
  final ApiClient api;

  /// Null when nothing is newer or the newest has no package for [platform].
  Future<AppRelease?> newerThan(
    String current,
    String platform, {
    required bool prereleases,
  }) async {
    final installed = SemanticVersion.parse(current);
    final feed = await _text(
      Uri.https('github.com', '/$releaseRepository/releases.atom'),
    );
    final newer = [
      for (final match in RegExp('/releases/tag/v([^"/]+)"').allMatches(feed))
        if (SemanticVersion.tryParse(match[1]!) case final version?
            when version.compareTo(installed) > 0)
          version,
    ];
    final offered = [
      for (final version in newer)
        if (prereleases || !version.prerelease) version,
    ];
    if (offered.isEmpty) return null;
    final latest = offered.reduce((a, b) => a.compareTo(b) >= 0 ? a : b);
    final tag = 'v$latest';
    Uri asset(String name) => Uri.https(
      'github.com',
      '/$releaseRepository/releases/download/$tag/$name',
    );
    // The raw file host is blocked on some networks where GitHub itself is not;
    // the update is offered without notes there.
    final notes = _text(
      Uri.https(
        'raw.githubusercontent.com',
        '/$releaseRepository/$tag/CHANGELOG.md',
      ),
    ).then<String?>((text) => text, onError: (Object _) => null);
    // Not `.wait`, whose error would hide the request's own.
    final [manifestBytes, signature] = await Future.wait([
      _download(asset('manifest.json')),
      _download(asset('manifest.json.sig')),
    ]);
    final changelog = await notes;
    if (!_verify(manifestBytes, signature)) {
      throw StateError('新版本 $tag 的更新信息没有通过签名验证');
    }
    final manifest = object(jsonDecode(utf8.decode(manifestBytes)));
    if (manifest['version'] != latest.toString()) {
      throw StateError('新版本 $tag 的更新信息与版本号不一致');
    }
    final package = object(object(manifest['platforms'])[platform]);
    if (package['urls'] is! List || package['sha256'] is! String) return null;
    if ((package['urls'] as List).isEmpty) {
      throw StateError('新版本 $tag 没有给出下载地址');
    }
    return AppRelease(
      latest.toString(),
      changelog == null
          ? ''
          : _unseenNotes(changelog, installed, latest, newer),
      ReleaseFile(
        [for (final url in package['urls'] as List) Uri.parse('$url')],
        '${package['sha256']}',
        number(package['size']).toInt(),
      ),
    );
  }

  Future<String> _text(Uri uri) async =>
      utf8.decode((await api.send(uri)).bodyBytes);

  Future<Uint8List> _download(Uri uri) async {
    final response = await api.send(
      uri,
      headers: {'Accept': 'application/octet-stream'},
    );
    return response.bodyBytes;
  }
}

/// The sections [installed] lacks. A stable release ships its last prerelease
/// unchanged, so a copy running that one has it all: [newer] then holds no
/// later prerelease of the version.
String _unseenNotes(
  String changelog,
  SemanticVersion installed,
  SemanticVersion latest,
  List<SemanticVersion> newer,
) {
  bool sameCore(SemanticVersion version) =>
      version.core.join('.') == latest.core.join('.');
  if (installed.prerelease &&
      !latest.prerelease &&
      sameCore(installed) &&
      !newer.any((version) => version.prerelease && sameCore(version))) {
    return '$latest 是正式版，内容与正在使用的 $installed 相同。';
  }
  return Changelog.parse(changelog).notes(after: installed, through: latest);
}

bool _verify(Uint8List message, Uint8List signature) {
  final curve = ECCurve_prime256v1();
  final key = ECPublicKey(
    curve.curve.decodePoint([
      for (var i = 0; i < _manifestKey.length; i += 2)
        int.parse(_manifestKey.substring(i, i + 2), radix: 16),
    ]),
    curve,
  );
  // OpenSSL writes the signature as a DER sequence of r and s.
  final List<ASN1Integer> values;
  try {
    values = (ASN1Parser(signature).nextObject() as ASN1Sequence).elements!
        .cast<ASN1Integer>()
        .toList();
    if (values.length != 2) return false;
  } on Object catch (_) {
    return false;
  }
  final verifier = ECDSASigner(SHA256Digest())
    ..init(false, PublicKeyParameter<ECPublicKey>(key));
  return verifier.verifySignature(
    message,
    ECSignature(values.first.integer!, values.last.integer!),
  );
}
