import 'package:onexray/core/app_update/ed25519.dart';
import 'package:onexray/core/network/client.dart';
import 'package:xml/xml.dart';

const sparkleXmlNamespace =
    'http://www.andymatuschak.org/xml-namespaces/sparkle';

final class AppcastEnclosure {
  final String os;
  final String version;
  final String shortVersion;
  final Uri downloadUri;
  final int length;
  final String edSignature;

  const AppcastEnclosure({
    required this.os,
    required this.version,
    required this.shortVersion,
    required this.downloadUri,
    required this.length,
    required this.edSignature,
  });
}

abstract final class AppcastParser {
  static const _allowedDownloadHosts = {
    'github.com',
    'objects.githubusercontent.com',
  };

  /// Parses a Sparkle-formatted `appcast.xml` and returns the validated
  /// enclosure matching [targetOs] (for example `windows-x64` or `windows-arm64`).
  static AppcastEnclosure? parseForOs(
    String xmlText, {
    required String targetOs,
    bool restrictToGitHubHost = true,
  }) {
    final document = XmlDocument.parse(xmlText);
    final channel = document.rootElement.getElement('channel');
    if (channel == null) return null;

    for (final item in channel.findElements('item')) {
      final enclosure = item.getElement('enclosure');
      if (enclosure == null) continue;

      final os = _sparkleAttribute(enclosure, 'os')?.trim();
      if (os != targetOs) continue;

      final urlText = enclosure.getAttribute('url')?.trim() ?? '';
      final uri = Uri.tryParse(urlText);
      if (uri == null || !NetClient.isHttpsDownloadUri(uri)) {
        continue;
      }
      if (restrictToGitHubHost &&
          !_allowedDownloadHosts.contains(uri.host.toLowerCase())) {
        continue;
      }

      final lengthText = enclosure.getAttribute('length')?.trim() ?? '';
      final length = int.tryParse(lengthText);
      if (length == null || length <= 0) continue;

      final edSignature =
          _sparkleAttribute(enclosure, 'edSignature')?.trim() ?? '';
      if (!Ed25519Verifier.isValidSignatureBase64(edSignature)) {
        continue;
      }

      final version =
          (_sparkleElementText(item, 'version') ??
                  _sparkleAttribute(enclosure, 'version') ??
                  '')
              .trim();
      final shortVersion =
          (_sparkleElementText(item, 'shortVersionString') ??
                  _sparkleAttribute(enclosure, 'shortVersionString') ??
                  version)
              .trim();
      if (version.isEmpty || shortVersion.isEmpty) continue;

      return AppcastEnclosure(
        os: os!,
        version: version,
        shortVersion: shortVersion,
        downloadUri: uri,
        length: length,
        edSignature: edSignature,
      );
    }

    return null;
  }

  static String? _sparkleAttribute(XmlElement element, String localName) {
    return element.getAttribute(localName, namespaceUri: sparkleXmlNamespace) ??
        element.getAttribute('sparkle:$localName');
  }

  static String? _sparkleElementText(XmlElement parent, String localName) {
    final namespaced = parent.getElement(
      localName,
      namespaceUri: sparkleXmlNamespace,
    );
    if (namespaced != null) return namespaced.innerText;
    for (final child in parent.childElements) {
      if (child.name.local == localName && child.name.prefix == 'sparkle') {
        return child.innerText;
      }
    }
    return null;
  }
}
