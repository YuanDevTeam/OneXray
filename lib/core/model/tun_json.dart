import 'package:json_annotation/json_annotation.dart';

part 'tun_json.g.dart';

@JsonSerializable(explicitToJson: true, includeIfNull: false)
class TunJson {
  // windows
  String? tunIPv4;
  String? tunIPv6;
  // all
  String? tunDnsIPv4;
  String? tunDnsIPv6;
  // apple
  bool? enableDot;
  String? dnsServerName;
  // all
  bool? enableIPv6;

  // apple
  bool? includeAllNetworks;
  bool? excludeLocalNetworks;
  bool? excludeCellularServices;
  bool? excludeAPNs;
  bool? excludeDeviceCommunication;
  List<String>? excludedRoutes;
  // iOS only
  bool? hideVpnIcon;
  bool? onDemandEnabled;
  List<OnDemandRule>? onDemandRules;
  // android
  String? perAppVPNMode;
  List<String>? allowAppList;
  List<String>? disallowAppList;
  bool? androidTunUidCheck;

  TunJson(
    this.tunIPv4,
    this.tunIPv6,
    this.tunDnsIPv4,
    this.tunDnsIPv6,
    this.enableDot,
    this.dnsServerName,
    this.enableIPv6,
    this.includeAllNetworks,
    this.excludeLocalNetworks,
    this.excludeCellularServices,
    this.excludeAPNs,
    this.excludeDeviceCommunication,
    this.excludedRoutes,
    this.hideVpnIcon,
    this.onDemandEnabled,
    this.onDemandRules,
    this.perAppVPNMode,
    this.allowAppList,
    this.disallowAppList, {
    this.androidTunUidCheck,
  });

  factory TunJson.fromJson(Map<String, dynamic> json) =>
      _$TunJsonFromJson(json);

  Map<String, dynamic> toJson() => _$TunJsonToJson(this);
}

@JsonSerializable(explicitToJson: true, includeIfNull: false)
class OnDemandRule {
  String? mode;
  String? interfaceType;
  List<String>? ssid;

  OnDemandRule(this.mode, this.interfaceType, this.ssid);

  factory OnDemandRule.fromJson(Map<String, dynamic> json) =>
      _$OnDemandRuleFromJson(json);

  Map<String, dynamic> toJson() => _$OnDemandRuleToJson(this);
}
