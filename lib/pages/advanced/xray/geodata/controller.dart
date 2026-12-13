import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:onexray/core/db/database/database.dart';
import 'package:onexray/core/model/geo_dat.dart';
import 'package:onexray/core/model/geo_data_type.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/connect/dialogs.dart'
    show ConnectCallout, ConnectDialogButton;
import 'package:onexray/pages/shared/page_cubit.dart';
import 'package:onexray/pages/shared/widgets/adaptive_dialog.dart';
import 'package:onexray/service/advanced/xray/geodata/model.dart';
import 'package:onexray/service/advanced/xray/geodata/progress.dart';
import 'package:onexray/service/advanced/xray/geodata/service.dart';
import 'package:onexray/service/shared/failure.dart';
import 'package:onexray/service/advanced/xray/geodata/validator.dart';

@immutable
class GeoDataPageState {
  GeoDataPageState({
    List<GeoDataFile> files = const [],
    List<GeoDataData> pending = const [],
    Map<int, String> errors = const {},
    this.formError,
    this.type = GeoDataType.ip,
    this.loading = true,
    this.failed = false,
    this.failure,
    this.formBusy = false,
    this.updatingAll = false,
    Set<int> updating = const {},
    Set<int> deleting = const {},
    Map<int, GeoDataUpdateProgress> progress = const {},
    this.adding = false,
  }) : files = List.unmodifiable(files),
       pending = List.unmodifiable(pending),
       errors = Map.unmodifiable(errors),
       updating = Set.unmodifiable(updating),
       deleting = Set.unmodifiable(deleting),
       progress = Map.unmodifiable(progress);

  final List<GeoDataFile> files;
  final List<GeoDataData> pending;
  final Map<int, String> errors;
  final String? formError;
  final GeoDataType type;
  final bool loading;
  final bool failed;
  final Object? failure;
  final bool formBusy;
  final bool updatingAll;
  final Set<int> updating;
  final Set<int> deleting;
  final Map<int, GeoDataUpdateProgress> progress;
  final bool adding;

  List<GeoDataFile> get defaults =>
      files.where((file) => file.builtIn).toList(growable: false);
  List<GeoDataFile> get custom =>
      files.where((file) => !file.builtIn).toList(growable: false);
  bool get canUpdateAll =>
      !updatingAll && updating.isEmpty && deleting.isEmpty && progress.isEmpty;
  bool fileBusy(int id) =>
      updatingAll ||
      updating.contains(id) ||
      deleting.contains(id) ||
      progress.containsKey(id);
  bool processing(int id) => progress[id]?.active ?? updating.contains(id);

  GeoDataPageState copyWith({
    List<GeoDataFile>? files,
    List<GeoDataData>? pending,
    Map<int, String>? errors,
    String? formError,
    bool clearFormError = false,
    GeoDataType? type,
    bool? loading,
    bool? failed,
    Object? failure,
    bool? formBusy,
    bool? updatingAll,
    Set<int>? updating,
    Set<int>? deleting,
    Map<int, GeoDataUpdateProgress>? progress,
    bool? adding,
  }) => GeoDataPageState(
    files: files ?? this.files,
    pending: pending ?? this.pending,
    errors: errors ?? this.errors,
    formError: clearFormError ? null : formError ?? this.formError,
    type: type ?? this.type,
    loading: loading ?? this.loading,
    failed: failed ?? this.failed,
    failure: failed == false ? null : failure ?? this.failure,
    formBusy: formBusy ?? this.formBusy,
    updatingAll: updatingAll ?? this.updatingAll,
    updating: updating ?? this.updating,
    deleting: deleting ?? this.deleting,
    progress: progress ?? this.progress,
    adding: adding ?? this.adding,
  );
}

class GeoDataController extends PageCubit<GeoDataPageState> {
  GeoDataController({GeoDataService? service})
    : service = service ?? GeoDataService(),
      super(GeoDataPageState());

  final GeoDataService service;
  final name = TextEditingController();
  final url = TextEditingController();
  StreamSubscription<List<GeoDataFile>>? _subscription;
  StreamSubscription<List<GeoDataData>>? _pendingSubscription;
  var _attempt = 0;

  Future<void> initialize() async {
    if (!isPageActive) return;
    service.updateProgress
      ..removeListener(_progressChanged)
      ..addListener(_progressChanged);
    emit(
      state.copyWith(
        loading: true,
        failed: false,
        progress: service.updateProgress.value,
      ),
    );
    final attempt = ++_attempt;
    await _subscription?.cancel();
    await _pendingSubscription?.cancel();
    if (!isPageActive || attempt != _attempt) return;
    bool current() => attempt == _attempt;
    void fail(Object error) {
      if (current()) {
        emit(state.copyWith(loading: false, failed: true, failure: error));
      }
    }

    final installed = service.ensureInstalled();
    final published = service.watchPublished().listen((files) {
      if (current()) {
        emit(state.copyWith(files: files, loading: false, failed: false));
      }
    }, onError: fail);
    final pending = service.watchPending().listen((rows) {
      if (current()) emit(state.copyWith(pending: rows));
    }, onError: fail);
    _subscription = published;
    _pendingSubscription = pending;
    try {
      await installed;
    } catch (error) {
      await published.cancel();
      await pending.cancel();
      fail(error);
    }
  }

  void _progressChanged() =>
      emit(state.copyWith(progress: service.updateProgress.value));

  void toggleAdd() {
    if (state.formBusy) return;
    final adding = !state.adding;
    if (!adding) {
      name.clear();
      url.clear();
    }
    emit(state.copyWith(adding: adding, clearFormError: true));
  }

  void changeType(GeoDataType? value) {
    if (value == null || state.formBusy) return;
    emit(state.copyWith(type: value));
  }

  Future<void> add(BuildContext context) async {
    if (state.formBusy) return;
    final l = AppLocalizations.of(context)!;
    final input = GeoDataInput(
      fileName: name.text,
      type: state.type,
      url: url.text,
    );
    emit(state.copyWith(formBusy: true, clearFormError: true));
    try {
      final validation = await GeoDataValidator.validate(
        input.fileName.trim(),
        input.url.trim(),
      );
      if (!isPageActive) return;
      if (!validation.item1) {
        emit(state.copyWith(formError: validation.item2));
        return;
      }
      await service.add(input);
      if (!isPageActive) return;
      name.clear();
      url.clear();
      emit(state.copyWith(adding: false));
      if (context.mounted) _message(context, l.prototypeGeodataAdded);
    } catch (error) {
      emit(state.copyWith(formError: appFailureMessage(l, error)));
    } finally {
      emit(state.copyWith(formBusy: false));
    }
  }

  Future<void> update(BuildContext context, GeoDataData? file) async {
    final key = file == null || file.id < 0 ? -1 : file.id;
    if (state.fileBusy(key)) return;
    final l = AppLocalizations.of(context)!;
    final errors = {...state.errors}..remove(key);
    emit(state.copyWith(updating: {...state.updating, key}, errors: errors));
    try {
      final status = file == null || file.id < 0
          ? await service.updateDefaults()
          : await service.updateCustom(file);
      if (context.mounted) {
        _message(
          context,
          status == GeoDataUpdateStatus.upToDate
              ? l.geodataUpToDate
              : l.prototypeGeodataUpdated,
        );
      }
    } catch (error) {
      emit(
        state.copyWith(
          errors: {...state.errors, key: appFailureMessage(l, error)},
        ),
      );
    } finally {
      final updating = {...state.updating}..remove(key);
      emit(state.copyWith(updating: updating));
    }
  }

  Future<void> updateAll(BuildContext context) async {
    if (!state.canUpdateAll) return;
    final l = AppLocalizations.of(context)!;
    emit(state.copyWith(updatingAll: true, errors: const {}));
    try {
      final result = await service.updateAll();
      final errors = {
        for (final entry in result.errors.entries)
          entry.key: appFailureMessage(l, entry.value),
      };
      emit(state.copyWith(errors: errors));
      if (errors.isEmpty && context.mounted) {
        _message(
          context,
          result.allUpToDate
              ? l.geodataAllUpToDate
              : l.prototypeAllGeodataUpdated,
        );
      }
    } catch (error) {
      if (!failureCancelled(error)) {
        emit(state.copyWith(errors: {-1: appFailureMessage(l, error)}));
      }
    } finally {
      emit(state.copyWith(updatingAll: false));
    }
  }

  Future<void> delete(BuildContext context, GeoDataData file) async {
    if (state.fileBusy(file.id) || file.id < 0) return;
    final l = AppLocalizations.of(context)!;
    emit(state.copyWith(deleting: {...state.deleting, file.id}));
    try {
      final confirmed = await showAppDialog<bool>(
        context,
        (context) => AppDialog(
          title: l.prototypeDeleteCustomDatasetQuestion,
          subtitle: '${file.name}.dat',
          expandLastAction: false,
          body: ConnectCallout(
            icon: LucideIcons.circleAlert,
            text: l.prototypeDeleteDatasetWarning,
            warning: true,
          ),
          actions: [
            ConnectDialogButton(
              onPressed: () => Navigator.pop(context, false),
              label: l.prototypeCancel,
              secondary: true,
            ),
            ConnectDialogButton(
              onPressed: () => Navigator.pop(context, true),
              label: l.prototypeDelete,
              icon: LucideIcons.trash2,
              destructive: true,
            ),
          ],
        ),
      );
      if (confirmed != true || !isPageActive) return;
      final errors = {...state.errors}..remove(file.id);
      emit(state.copyWith(errors: errors));
      await service.deleteGeoDat(file);
    } catch (error) {
      emit(
        state.copyWith(
          errors: {...state.errors, file.id: appFailureMessage(l, error)},
        ),
      );
    } finally {
      final deleting = {...state.deleting}..remove(file.id);
      emit(state.copyWith(deleting: deleting));
    }
  }

  static void _message(BuildContext context, String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  @override
  Future<void> disposePageResources() async {
    service.updateProgress.removeListener(_progressChanged);
    await _subscription?.cancel();
    await _pendingSubscription?.cancel();
    name.dispose();
    url.dispose();
  }
}

@immutable
class GeoDataFilePageState {
  const GeoDataFilePageState({
    this.file,
    this.query = '',
    this.loading = true,
    this.failed = false,
    this.failure,
  });

  final PublishedGeoData? file;
  final String query;
  final bool loading;
  final bool failed;
  final Object? failure;

  List<XrayGeoListCodes> get codes {
    final normalizedQuery = query.trim().toLowerCase();
    return List.unmodifiable(
      (file?.index.codes ?? const <XrayGeoListCodes>[]).where(
        (entry) => entry.code!.toLowerCase().contains(normalizedQuery),
      ),
    );
  }

  GeoDataFilePageState copyWith({
    PublishedGeoData? file,
    bool clearFile = false,
    String? query,
    bool? loading,
    bool? failed,
    Object? failure,
  }) => GeoDataFilePageState(
    file: clearFile ? null : file ?? this.file,
    query: query ?? this.query,
    loading: loading ?? this.loading,
    failed: failed ?? this.failed,
    failure: failed == false ? null : failure ?? this.failure,
  );
}

class GeoDataFileController extends PageCubit<GeoDataFilePageState> {
  GeoDataFileController(this.fileId, {GeoDataService? service})
    : service = service ?? GeoDataService(),
      super(const GeoDataFilePageState());

  final int fileId;
  final GeoDataService service;
  StreamSubscription<PublishedGeoData?>? _subscription;

  void searchChanged(String value) => emit(state.copyWith(query: value));

  void initialize() {
    emit(state.copyWith(loading: true, failed: false));
    _subscription = service.watchFile(fileId).listen(
      (file) {
        emit(
          state.copyWith(
            file: file,
            clearFile: file == null,
            loading: false,
            failed: false,
          ),
        );
      },
      onError: (Object error) =>
          emit(state.copyWith(loading: false, failed: true, failure: error)),
    );
  }

  Future<void> copy(BuildContext context, String value, String success) async {
    final l = AppLocalizations.of(context)!;
    try {
      await Clipboard.setData(ClipboardData(text: value));
      if (context.mounted) GeoDataController._message(context, success);
    } catch (error) {
      if (context.mounted) {
        GeoDataController._message(context, l.prototypeCopyFailed);
      }
    }
  }

  @override
  Future<void> disposePageResources() async {
    await _subscription?.cancel();
  }
}
