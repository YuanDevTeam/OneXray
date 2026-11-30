import 'package:material_ui/material_ui.dart';
import 'package:onexray/l10n/localizations/app_localizations.dart';
import 'package:onexray/pages/advanced/tunnel/controller.dart';
import 'package:onexray/service/advanced/policy_editor.dart';
import 'package:onexray/service/shared/xray/lan_proxy_auth.dart';

class LanProxyController extends PolicyEditorController {
  LanProxyController({super.draft, PolicyEditorService? service})
    : super(service: service ?? PolicyEditorService(validateInterface: false)) {
    portController.addListener(_portChanged);
    if (draft != null) _readFields();
  }

  final portController = TextEditingController();
  final portFocusNode = FocusNode();
  final usernameController = TextEditingController();
  final passwordController = TextEditingController();
  final usernameFocusNode = FocusNode();
  final passwordFocusNode = FocusNode();
  bool _invalidPort = false;
  LanProxyAuthField? _invalidCredential;
  String _lastPortText = '';

  bool get authEnabled => group('lanProxy')['authEnabled'] == true;
  String? get portError => _invalidPort ? state.error : null;
  String? credentialError(LanProxyAuthField field) =>
      _invalidCredential == field ? state.error : null;

  @override
  String? get error =>
      _invalidPort || _invalidCredential != null ? null : super.error;

  void credentialChanged(LanProxyAuthField field) {
    if (_invalidCredential != field) return;
    _invalidCredential = null;
    emit(state.copyWith(error: null));
  }

  void _portChanged() {
    final text = portController.text;
    if (text == _lastPortText) return;
    _lastPortText = text;
    if (!_invalidPort) return;
    _invalidPort = false;
    emit(state.copyWith(error: null));
  }

  void _reveal(FocusNode focusNode) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!isPageActive) return;
      focusNode.requestFocus();
      final fieldContext = focusNode.context;
      if (fieldContext != null && fieldContext.mounted) {
        Scrollable.ensureVisible(
          fieldContext,
          alignment: .5,
          duration: const Duration(milliseconds: 120),
        );
      }
    });
  }

  void _readFields() {
    final proxy = group('lanProxy');
    portController.text = '${proxy['port']}';
    usernameController.text = proxy['username'] as String? ?? '';
    passwordController.text = proxy['password'] as String? ?? '';
  }

  @override
  Future<void> load(BuildContext context) async {
    await super.load(context);
    if (isPageActive && draft != null) _readFields();
  }

  @override
  String saveLabel(AppLocalizations l) => l.prototypeSave;

  @override
  Future<bool> save(BuildContext context, {bool pop = true}) {
    if (blocked || runtimeBusy || draft == null) return Future.value(false);
    final l = AppLocalizations.of(context)!;
    final port = int.tryParse(portController.text.trim());
    _invalidCredential = null;
    if (port == null || port < 1024 || port > 65535) {
      _invalidPort = true;
      emit(state.copyWith(error: l.localApiPortInvalid));
      _reveal(portFocusNode);
      return Future.value(false);
    }
    _invalidPort = false;
    final username = usernameController.text;
    final password = passwordController.text;
    final credentialError = authEnabled
        ? lanProxyCredentialError(username: username, password: password)
        : null;
    if (credentialError case final field?) {
      _invalidCredential = field;
      final (error, focusNode) = switch (field) {
        LanProxyAuthField.username => (
          l.lanProxyUsernameInvalid,
          usernameFocusNode,
        ),
        LanProxyAuthField.password => (
          l.lanProxyPasswordInvalid,
          passwordFocusNode,
        ),
      };
      emit(state.copyWith(error: error));
      _reveal(focusNode);
      return Future.value(false);
    }
    update('lanProxy', {
      ...group('lanProxy'),
      'port': port,
      'username': username,
      'password': password,
    });
    return super.save(context, pop: pop);
  }

  @override
  void disposePageResources() {
    portController.removeListener(_portChanged);
    portController.dispose();
    portFocusNode.dispose();
    usernameController.dispose();
    passwordController.dispose();
    usernameFocusNode.dispose();
    passwordFocusNode.dispose();
    super.disposePageResources();
  }
}
