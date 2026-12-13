import 'package:drift/drift.dart';

class GeoData extends Table {
  IntColumn get id => integer().autoIncrement()();

  TextColumn get name => text()();

  TextColumn get type => text()();

  TextColumn get url => text()();

  DateTimeColumn get timestamp => dateTime()();

  IntColumn get categoryCount => integer()();

  IntColumn get ruleCount => integer()();

  BoolColumn get installed => boolean().withDefault(const Constant(true))();

  TextColumn get etag => text().nullable()();

  TextColumn get lastModified => text().nullable()();
}
