import 'dart:convert';

import 'package:onexray/core/pigeon/model.dart';
import 'package:onexray/core/db/database/enum.dart';
import 'package:onexray/service/connect/compiler.dart';
import 'package:onexray/service/advanced/platform_policy.dart';
import 'package:onexray/service/connect/settings.dart';
import 'package:onexray/service/connect/traffic.dart';

/// One database value for all settings which can change a running connection.
class ConnectionConfiguration {
  final ConnectionSettings connection;
  final PlatformPolicy policy;

  ConnectionConfiguration({
    ConnectionSettings? connection,
    PlatformPolicy? policy,
  }) : connection = connection ?? ConnectionSettings(),
       policy = policy ?? PlatformPolicy.defaults();

  factory ConnectionConfiguration.fromJson(Map<String, dynamic> json) =>
      ConnectionConfiguration(
        connection: ConnectionSettings.fromJson(
          json['connection'] as Map<String, dynamic>? ?? {},
        ),
        policy: PlatformPolicy.fromJson(
          json['policy'] as Map<String, dynamic>? ?? {},
        ),
      );

  Map<String, dynamic> toJson() => {
    'connection': connection.toJson(),
    'policy': policy.toJson(),
  };
  String encode() => jsonEncode(toJson());
}

class RuntimeNode {
  final int id;
  final String name;
  final int? sourceId;

  const RuntimeNode({required this.id, required this.name, this.sourceId});

  factory RuntimeNode.fromServer(ResolvedServer server) => RuntimeNode(
    id: server.id,
    name: server.name,
    sourceId: server.sourceId > 0 ? server.sourceId : null,
  );

  factory RuntimeNode.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final name = json['name'];
    final sourceId = json['sourceId'];
    if (id is! int ||
        id <= 0 ||
        name is! String ||
        name.isEmpty ||
        (sourceId != null && (sourceId is! int || sourceId <= 0))) {
      throw const FormatException('Invalid runtime node');
    }
    return RuntimeNode(id: id, name: name, sourceId: sourceId as int?);
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    if (sourceId != null) 'sourceId': sourceId,
  };
}

class RuntimeProfile {
  final int id;
  final int sourceId;
  final String name;
  final String type;

  const RuntimeProfile({
    required this.id,
    required this.sourceId,
    required this.name,
    required this.type,
  });

  factory RuntimeProfile.fromProfile(ResolvedProfile profile) => RuntimeProfile(
    id: profile.id,
    sourceId: profile.sourceId,
    name: profile.name,
    type: profile.type,
  );

  factory RuntimeProfile.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final sourceId = json['sourceId'];
    final name = json['name'];
    final type = json['type'];
    if (id is! int ||
        id <= 0 ||
        sourceId is! int ||
        sourceId <= 0 ||
        name is! String ||
        name.trim().isEmpty ||
        type != CoreConfigType.Remnawave.name) {
      throw const FormatException('Invalid runtime profile');
    }
    return RuntimeProfile(
      id: id,
      sourceId: sourceId,
      name: name,
      type: type as String,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'sourceId': sourceId,
    'name': name,
    'type': type,
  };
}

class RuntimeSelectionFallback {
  final ServerSelection originalSelection;
  final String reason;
  final String? sourceName;

  const RuntimeSelectionFallback({
    required this.originalSelection,
    required this.reason,
    this.sourceName,
  });

  Map<String, dynamic> toJson() => {
    'originalSelection': originalSelection.toJson(),
    'reason': reason,
    if (sourceName != null) 'sourceName': sourceName,
  };

  factory RuntimeSelectionFallback.fromJson(Map<String, dynamic> value) {
    if (value['originalSelection'] is! Map<String, dynamic> ||
        value['reason'] is! String ||
        (value['sourceName'] != null && value['sourceName'] is! String)) {
      throw const FormatException('Invalid selection fallback metadata');
    }
    return RuntimeSelectionFallback(
      originalSelection: ServerSelection.fromJson(
        value['originalSelection'] as Map<String, dynamic>,
      ),
      reason: value['reason'] as String,
      sourceName: value['sourceName'] as String?,
    );
  }
}

/// The prepared or active runtime input. It is never stored separately.
/// Each backend's startup input retains the metadata required to restore the UI and
/// protect active nodes; the Xray JSON remains solely in coreInvokeText.
class ConnectionRuntime {
  final ConnectionConfiguration configuration;
  final ConnectionPlatform platform;
  final StartVpnRequest request;
  final String xrayJson;
  final List<RuntimeNode> entries;
  final RuntimeNode? finalExit;
  final RuntimeProfile? profile;

  /// Personal Raw identity at preparation time, independent of later row names.
  final String? rawName;
  final String? notice;
  final RuntimeSelectionFallback? selectionFallback;
  final DateTime startedAt;
  final bool apnsProxyPresetApplied;
  late final List<RuntimeObservationPath> observationPaths =
      configuration.connection.expert || profile != null
      ? const []
      : RuntimeObservationPath.fromConfiguration(
          xrayJson: xrayJson,
          entryNames: [for (final entry in entries) entry.name],
          finalExitName: finalExit?.name,
        );

  ConnectionRuntime._({
    required this.configuration,
    required this.platform,
    required this.request,
    required this.xrayJson,
    required this.entries,
    required this.finalExit,
    this.profile,
    this.rawName,
    required this.startedAt,
    this.notice,
    this.selectionFallback,
    this.apnsProxyPresetApplied = false,
  });

  ConnectionRuntime withStartedAt(DateTime value) => ConnectionRuntime._(
    configuration: configuration,
    platform: platform,
    request: request,
    xrayJson: xrayJson,
    entries: entries,
    finalExit: finalExit,
    profile: profile,
    rawName: rawName,
    startedAt: value,
    notice: notice,
    selectionFallback: selectionFallback,
    apnsProxyPresetApplied: apnsProxyPresetApplied,
  );

  factory ConnectionRuntime.create({
    required ConnectionConfiguration configuration,
    required CompiledConnection compiled,
    required ConnectionPlatform platform,
    required StartVpnRequest request,
    String? notice,
    String? rawName,
    RuntimeSelectionFallback? selectionFallback,
    DateTime? startedAt,
    bool apnsProxyPresetApplied = false,
  }) {
    startedAt ??= DateTime.now();
    final entries = [
      for (final server in compiled.entries) RuntimeNode.fromServer(server),
    ];
    final finalExit = compiled.finalExit == null
        ? null
        : RuntimeNode.fromServer(compiled.finalExit!);
    final profile = compiled.profile == null
        ? null
        : RuntimeProfile.fromProfile(compiled.profile!);
    final metadataJson = jsonEncode({
      'version': 1,
      'startedAt': startedAt.microsecondsSinceEpoch,
      'platform': platform.name,
      if (apnsProxyPresetApplied) 'apnsProxyPresetApplied': true,
      'configuration': configuration.toJson(),
      'entries': [for (final entry in entries) entry.toJson()],
      'finalExit': finalExit?.toJson(),
      if (profile != null) 'profile': profile.toJson(),
      'rawName': ?rawName,
      if (selectionFallback != null)
        'selectionFallback': selectionFallback.toJson(),
    });
    final storedRequest = StartVpnRequest(
      request.tun,
      request.socksPort,
      request.metricsPort,
      request.coreInvokeText,
      snapshotToken: request.snapshotToken,
      metadataJson: metadataJson,
      captureMode: request.captureMode,
      autoSetSystemProxy: request.autoSetSystemProxy,
    );
    return ConnectionRuntime._(
      configuration: configuration,
      platform: platform,
      request: storedRequest,
      xrayJson: compiled.xrayJson,
      entries: List.unmodifiable(entries),
      finalExit: finalExit,
      profile: profile,
      rawName: rawName,
      notice: notice,
      selectionFallback: selectionFallback,
      startedAt: startedAt,
      apnsProxyPresetApplied: apnsProxyPresetApplied,
    );
  }

  factory ConnectionRuntime.fromRequest(StartVpnRequest request) {
    final metadataText = request.metadataJson;
    final invokeText = request.coreInvokeText;
    if (metadataText == null ||
        utf8.encode(metadataText).length > 64 * 1024 ||
        invokeText == null) {
      throw const FormatException('Runtime metadata is unavailable');
    }
    final metadata = jsonDecode(metadataText);
    if (metadata is! Map<String, dynamic> ||
        metadata['version'] != 1 ||
        metadata['startedAt'] is! int ||
        metadata['platform'] is! String ||
        metadata['configuration'] is! Map<String, dynamic> ||
        metadata['entries'] is! List ||
        (metadata['entries'] as List).any(
          (entry) => entry is! Map<String, dynamic>,
        ) ||
        (metadata['finalExit'] != null &&
            metadata['finalExit'] is! Map<String, dynamic>) ||
        (metadata['profile'] != null &&
            metadata['profile'] is! Map<String, dynamic>) ||
        (metadata['rawName'] != null && metadata['rawName'] is! String) ||
        (metadata['apnsProxyPresetApplied'] != null &&
            metadata['apnsProxyPresetApplied'] is! bool) ||
        (metadata['selectionFallback'] != null &&
            metadata['selectionFallback'] is! Map<String, dynamic>)) {
      throw const FormatException('Invalid runtime metadata');
    }
    final run = LibXrayRunConfig.fromInvokeText(invokeText).request;
    if (run.xrayJson == null) {
      throw const FormatException('Invalid runtime request');
    }
    return ConnectionRuntime._(
      configuration: ConnectionConfiguration.fromJson(
        metadata['configuration'] as Map<String, dynamic>,
      ),
      platform: ConnectionPlatform.values.byName(
        metadata['platform'] as String,
      ),
      startedAt: DateTime.fromMicrosecondsSinceEpoch(
        metadata['startedAt'] as int,
      ),
      request: request,
      apnsProxyPresetApplied: metadata['apnsProxyPresetApplied'] == true,
      rawName: metadata['rawName'] as String?,
      selectionFallback: metadata['selectionFallback'] == null
          ? null
          : RuntimeSelectionFallback.fromJson(
              metadata['selectionFallback'] as Map<String, dynamic>,
            ),
      xrayJson: run.xrayJson!,
      entries: List.unmodifiable(
        (metadata['entries'] as List).map(
          (entry) => RuntimeNode.fromJson(entry as Map<String, dynamic>),
        ),
      ),
      finalExit: metadata['finalExit'] == null
          ? null
          : RuntimeNode.fromJson(metadata['finalExit'] as Map<String, dynamic>),
      profile: metadata['profile'] == null
          ? null
          : RuntimeProfile.fromJson(
              metadata['profile'] as Map<String, dynamic>,
            ),
    );
  }

  String get identity =>
      '${startedAt.microsecondsSinceEpoch}:${request.metricsPort}';
  bool get isProxy =>
      request.captureMode == 'proxy' &&
      const {
        ConnectionPlatform.macos,
        ConnectionPlatform.windows,
        ConnectionPlatform.linux,
      }.contains(platform);
  Set<int> get nodeIds => {
    for (final entry in entries) entry.id,
    if (finalExit != null) finalExit!.id,
    if (profile != null) profile!.id,
  };
  Set<int> get sourceIds => {
    for (final entry in entries)
      if (entry.sourceId != null) entry.sourceId!,
    if (finalExit?.sourceId != null) finalExit!.sourceId!,
    if (profile != null) profile!.sourceId,
  };
  bool references({Set<int> nodeIds = const {}, int? sourceId}) =>
      this.nodeIds.any(nodeIds.contains) ||
      (sourceId != null && sourceIds.contains(sourceId));
}
