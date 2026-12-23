// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'auto_update_json.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

AutoUpdateJson _$AutoUpdateJsonFromJson(Map<String, dynamic> json) =>
    AutoUpdateJson(
      json['subscriptionEnabled'] as bool?,
      (json['subscriptionInterval'] as num?)?.toInt(),
      json['useServerSubscriptionInterval'] as bool?,
      json['geoDataEnabled'] as bool?,
      (json['geoDataInterval'] as num?)?.toInt(),
    );

Map<String, dynamic> _$AutoUpdateJsonToJson(AutoUpdateJson instance) =>
    <String, dynamic>{
      'subscriptionEnabled': ?instance.subscriptionEnabled,
      'subscriptionInterval': ?instance.subscriptionInterval,
      'useServerSubscriptionInterval': ?instance.useServerSubscriptionInterval,
      'geoDataEnabled': ?instance.geoDataEnabled,
      'geoDataInterval': ?instance.geoDataInterval,
    };
