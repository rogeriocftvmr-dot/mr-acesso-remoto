// Caminho no repositório: flutter/lib/mobile/widgets/dvr_mobile_cell.dart
// Painel DVR do MR Acesso Remoto — grade no celular (build 21).
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/dvr_client_registry.dart';
import '../../models/dvr_model.dart';
import '../../models/input_model.dart';
import '../../models/model.dart';
import '../../models/mr_session_pool.dart';
import '../../models/platform_model.dart';
import 'mr_cursor_overlay.dart';

/// Um quadro da grade DVR no celular.
///
/// Cada quadro tem a sua própria sessão ([FFI] com UUID novo — é o mesmo
/// mecanismo que o painel do PC usa, sem tocar no núcleo). A sessão é
/// montada assim que o quadro entra na grade, antes de qualquer imagem
/// chegar: o estado só decide o que fica por cima (lição do P0-1 do PC).
///
/// Na grade, tocar no quadro NÃO clica no cliente: abre o quadro em tela
/// cheia. Na tela cheia o toque controla: tocar clica onde tocou,
/// arrastar move/arrasta, segurar é clique direito e dois dedos rolam a
/// página. Zoom de pinça e modos de mouse ficam na "Sessão completa".
///
/// A senha nunca aparece aqui: na primeira conexão de cada cliente o
/// diálogo de senha da própria sessão aparece por cima da grade (por
/// isso o "Logar todos" monta os quadros um a um). Depois, a senha
/// guardada entra sozinha.
/// Build 30: ações que a barra de funções do Painel DVR (igual à
/// da sessão única e à do quad) dispara no quadro comandado.
class DvrCellActions {
  final VoidCallback toggleKeyboard;
  final VoidCallback toggleMouseMode;
  final bool Function() isMouseMode;
  final VoidCallback clickLeft;
  final VoidCallback clickRight;
  final VoidCallback scrollUp;
  final VoidCallback scrollDown;
  final void Function(int monitor) switchDisplay;
  final int Function() displayCount;
  final int Function() currentDisplay;
  final VoidCallback openFullSession;
  final VoidCallback disconnect;

  const DvrCellActions({
    required this.toggleKeyboard,
    required this.toggleMouseMode,
    required this.isMouseMode,
    required this.clickLeft,
    required this.clickRight,
    required this.scrollUp,
    required this.scrollDown,
    required this.switchDisplay,
    required this.displayCount,
    required this.currentDisplay,
    required this.openFullSession,
    required this.disconnect,
  });
}

class DvrMobileCell extends StatefulWidget {
  final DvrClient client;
  final DvrSlot slot;
  final DvrModel model;

  /// Build 30: entrega as ações deste quadro para a barra de
  /// funções do painel (null ao desmontar).
  final void Function(String clientId, DvrCellActions? actions)?
      onActionsReady;

  const DvrMobileCell({
    Key? key,
    required this.client,
    required this.slot,
    required this.model,
    this.onActionsReady,
  }) : super(key: key);

  @override
  State<DvrMobileCell> createState() => _DvrMobileCellState();
}

class _DvrMobileCellState extends State<DvrMobileCell> {
  /// Build 28: a sessão vive no pool. Fechar a grade devolve ao pool
  /// (reabrir é instantâneo); desconectar o quadro fecha de verdade.
  MrWarmSession? _entry;
  Timer? _clockTimer;
  Worker? _focusedWorker;
  final TextEditingController _passwordController = TextEditingController();
  final Rx<DvrCellStatus> _idleStatus = DvrCellStatus.idle.obs;
  final Rxn<MrCellError> _idleError = Rxn<MrCellError>();
  final RxnString _idleWait = RxnString();

  FFI? get _ffi => _entry?.ffi;
  Rx<DvrCellStatus> get _status => _entry?.status ?? _idleStatus;
  Rxn<MrCellError> get _cellError => _entry?.cellError ?? _idleError;
  RxnString get _waitText => _entry?.waitText ?? _idleWait;
  bool get _wrongPassword => _entry?.wrongPassword ?? false;
  DateTime? get _firstImageAt => _entry?.firstImageAt;

  void _submitPassword() {
    final password = _passwordController.text;
    if (password.isEmpty) return;
    _passwordController.clear();
    _entry?.submitPassword(password);
  }

  Widget _buildPasswordBody(String label) {
    return Container(
      color: MyTheme.hudPanel,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center),
              const SizedBox(height: 6),
              Text(
                _wrongPassword
                    ? 'Senha errada. Digite a senha do computador do cliente.'
                    : 'Digite a senha do computador do cliente. Ela fica guardada para as próximas vezes.',
                style: TextStyle(color: Colors.grey[400], fontSize: 13),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _passwordController,
                obscureText: true,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(
                  labelText: 'Senha do cliente',
                  labelStyle: TextStyle(color: Colors.white54),
                ),
                onSubmitted: (_) => _submitPassword(),
              ),
              const SizedBox(height: 12),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                    backgroundColor: MyTheme.hudCyan),
                onPressed: _submitPassword,
                child: const Text('Conectar',
                    style: TextStyle(color: MyTheme.hudBg)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  final RxString _sessionTime = ''.obs;
  Size _bodySize = Size.zero;

  // Teclado da tela cheia (mesmo truque da sessão única: campo escondido
  // cheio de "1", o que muda vira tecla).
  static const String _initText =
      '1111111111111111111111111111111111111111111111111111111111111111';
  final TextEditingController _textController =
      TextEditingController(text: _initText);
  final FocusNode _keyboardFocusNode = FocusNode();
  bool _keyboardOpen = false;
  bool _resettingText = false;

  // Toque na tela cheia.
  /// Build 30: modo mouse/trackpad (padrão) igual ao quad: arrastar
  /// movimenta o cursor visível, toque clica nele, segurar+arrastar
  /// seleciona, dois toques voltam à grade. Toque direto é opção.
  bool _mouseMode = true;
  final ValueNotifier<Offset?> _cursorRemotePos = ValueNotifier(null);
  final Map<int, Offset> _pointers = {};
  Timer? _longPressTimer;
  Timer? _singleTapTimer;
  Offset? _downPos;
  bool _dragging = false;
  bool _rightClicked = false;
  double _scrollAccum = 0;

  DvrModel get _model => widget.model;
  DvrClient get _client => widget.client;
  bool get _focused => _model.focusedCellId.value == _client.id;

  @override
  void initState() {
    super.initState();
    widget.onActionsReady?.call(
      _client.id,
      DvrCellActions(
        toggleKeyboard: _toggleKeyboardFromBar,
        toggleMouseMode: () {
          if (mounted) setState(() => _mouseMode = !_mouseMode);
        },
        isMouseMode: () => _mouseMode,
        clickLeft: () => _tapAtCursor(MouseButtons.left),
        clickRight: () => _tapAtCursor(MouseButtons.right),
        scrollUp: () => _ffi?.inputModel.scroll(-1),
        scrollDown: () => _ffi?.inputModel.scroll(1),
        switchDisplay: (monitor) => _entry?.switchDisplay(monitor),
        displayCount: () => _entry?.displayCount ?? 0,
        currentDisplay: () => _entry?.currentDisplay ?? 0,
        openFullSession: _openFullSession,
        disconnect: _disconnect,
      ),
    );
    if (widget.slot.mounted) {
      _acquire();
    }
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_firstImageAt != null && mounted) {
        final text =
            _formatDuration(DateTime.now().difference(_firstImageAt!));
        if (text != _sessionTime.value) _sessionTime.value = text;
      }
    });
    // Som segue o quadro em tela cheia: na grade todos calam;
    // em tela cheia, só aquele fala (build 31: sem qualidade baixa).
    _focusedWorker = ever<String?>(_model.focusedCellId, (id) {
      final entry = _entry;
      final ffi = _ffi;
      if (entry == null || ffi == null || !mounted) return;
      if (id == _client.id) {
        ffi.inputModel.enterOrLeave(true);
        entry.unmuteAudio();
        entry.setQuality(kRemoteImageQualityBalanced);
        // Build 31: tela cheia não nasce preta nem congelada.
        entry.revive();
      } else {
        entry.muteAudio();
        // Build 31: fora de foco não pede qualidade baixa (QoS
        // global do host — ver mr_session_pool.setQuality).
        if (_keyboardOpen) _closeKeyboard();
      }
    });
  }

  @override
  void didUpdateWidget(DvrMobileCell oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasMounted = oldWidget.slot.mounted;
    final isMounted = widget.slot.mounted;
    final nonceChanged =
        widget.slot.sessionNonce != oldWidget.slot.sessionNonce;
    if (!isMounted && wasMounted) {
      _release();
    } else if (isMounted && !wasMounted) {
      _acquire();
    } else if (isMounted && nonceChanged) {
      // "Tentar de novo": fecha a morta de verdade e adquire outra.
      MrSessionPool.close(_entry);
      _entry = null;
      _acquire();
    }
  }

  @override
  void dispose() {
    widget.onActionsReady?.call(_client.id, null);
    _clockTimer?.cancel();
    _longPressTimer?.cancel();
    _singleTapTimer?.cancel();
    _cursorRemotePos.dispose();
    _focusedWorker?.dispose();
    _textController.dispose();
    _passwordController.dispose();
    _keyboardFocusNode.dispose();
    _release();
    super.dispose();
  }

  void _acquire() {
    _sessionTime.value = '';
    final entry = MrSessionPool.acquire(
      peerId: _client.id,
      displayIndex: 0,
      connToken: MrSiblingTokens.forPeer(_client.id),
    );
    _entry = entry;
    entry.onFirstImageExtra = () {
      _model.setCellConnected(_client.id, true);
      if (mounted) _applyCellPolicy();
    };
    if (entry.status.value == DvrCellStatus.connected) {
      _model.setCellConnected(_client.id, true);
      _applyCellPolicy();
    }
  }

  void _release() {
    _entry?.onFirstImageExtra = null;
    MrSessionPool.release(_entry);
    _entry = null;
    _sessionTime.value = '';
    _model.setCellConnected(_client.id, false);
  }

  /// Desconectar é fechar de verdade: não volta ao pool.
  void _disconnect() {
    MrSessionPool.close(_entry);
    _model.disconnectClient(_client.id);
  }

  void _applyCellPolicy() {
    final entry = _entry;
    if (entry == null) return;
    // Build 31: só o foco pede qualidade; na grade só cala o
    // áudio. Qualidade baixa de quadro vizinho envenenava o QoS
    // global do host e congelava as telas (ver pool).
    if (_focused) {
      entry.setQuality(kRemoteImageQualityBalanced);
      entry.revive();
    } else {
      entry.muteAudio();
    }
  }

  String _formatDuration(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    final s = d.inSeconds % 60;
    if (h > 0) {
      return '${h.toString().padLeft(2, '0')}:'
          '${m.toString().padLeft(2, '0')}:'
          '${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  // ------------------------------------------------------------------
  // Toque na tela cheia
  // ------------------------------------------------------------------

  /// Retângulo onde a imagem remota aparece dentro do quadro (contain).
  Rect? _fitRect(Size box, ui.Image image) =>
      _fitRectSize(box, Size(image.width.toDouble(), image.height.toDouble()));

  Rect? _fitRectSize(Size box, Size remote) {
    if (box.isEmpty || remote.width == 0 || remote.height == 0) return null;
    final scale = math.max(box.width / remote.width, box.height / remote.height); // build 27: preenche o quadrado (cover)
    final w = remote.width * scale;
    final h = remote.height * scale;
    return Rect.fromLTWH((box.width - w) / 2, (box.height - h) / 2, w, h);
  }

  /// Build 31: geometria da tela do cliente mesmo sem imagem
  /// (preto/congelado não mata o toque).
  Size? _remoteSize() {
    final ffi = _ffi;
    if (ffi == null) return null;
    final image = ffi.imageModel.image;
    if (image != null) {
      return Size(image.width.toDouble(), image.height.toDouble());
    }
    final rect = ffi.ffiModel.rect;
    if (rect != null && rect.width > 0 && rect.height > 0) {
      return Size(rect.width, rect.height);
    }
    final displays = ffi.ffiModel.pi.displays;
    final current = ffi.ffiModel.pi.currentDisplay;
    if (current >= 0 && current < displays.length) {
      final d = displays[current];
      if (d.width > 0 && d.height > 0) {
        return Size(d.width.toDouble(), d.height.toDouble());
      }
    }
    return null;
  }

  /// Converte o toque no quadro para a coordenada da tela do cliente.
  Offset? _toRemote(Offset local) {
    final ffi = _ffi;
    final remote = _remoteSize();
    if (ffi == null || remote == null) return null;
    final fit = _fitRectSize(_bodySize, remote);
    if (fit == null) return null;
    final rect = ffi.ffiModel.rect;
    final originX = rect?.left ?? 0;
    final originY = rect?.top ?? 0;
    final remoteW = rect?.width ?? remote.width;
    final remoteH = rect?.height ?? remote.height;
    final x = originX + (local.dx - fit.left) / fit.width * remoteW;
    final y = originY + (local.dy - fit.top) / fit.height * remoteH;
    return Offset(
      x.clamp(originX, originX + remoteW - 1),
      y.clamp(originY, originY + remoteH - 1),
    );
  }

  void _moveTo(Offset local) {
    final ffi = _ffi;
    final remote = _toRemote(local);
    if (ffi == null || remote == null) return;
    _cursorRemotePos.value = remote;
    ffi.inputModel.moveMouse(remote.dx, remote.dy);
  }

  /// Modo mouse: anda o cursor pelo deslocamento do dedo
  /// (trackpad, leve aceleração), sem apertar botão.
  void _moveCursorBy(Offset deltaLocal) {
    final ffi = _ffi;
    final remote = _remoteSize();
    if (ffi == null || remote == null) return;
    final fit = _fitRectSize(_bodySize, remote);
    if (fit == null || fit.isEmpty) return;
    final rect = ffi.ffiModel.rect;
    final originX = rect?.left ?? 0;
    final originY = rect?.top ?? 0;
    final remoteW = rect?.width ?? remote.width;
    final remoteH = rect?.height ?? remote.height;
    final current = _cursorRemotePos.value ??
        (ffi.cursorModel.offset.dx < -9000
            ? Offset(originX + remoteW / 2, originY + remoteH / 2)
            : ffi.cursorModel.offset);
    const gain = 1.7;
    final next = Offset(
      (current.dx + deltaLocal.dx / fit.width * remoteW * gain)
          .clamp(originX, originX + remoteW - 1),
      (current.dy + deltaLocal.dy / fit.height * remoteH * gain)
          .clamp(originY, originY + remoteH - 1),
    );
    _cursorRemotePos.value = next;
    ffi.inputModel.moveMouse(next.dx, next.dy);
  }

  void _tapAtCursor(MouseButtons button) {
    final ffi = _ffi;
    if (ffi == null) return;
    final pos = _cursorRemotePos.value;
    if (pos != null) ffi.inputModel.moveMouse(pos.dx, pos.dy);
    ffi.inputModel.tap(button);
  }

  /// Teclado pela barra: abre em tela cheia primeiro, se preciso.
  void _toggleKeyboardFromBar() {
    if (!_focused) {
      _model.focusedCellId.value = _client.id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_keyboardOpen) _toggleKeyboard();
      });
      return;
    }
    _toggleKeyboard();
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length == 2) {
      // Segundo dedo: cancela clique/arrasto e vira rolagem.
      _longPressTimer?.cancel();
      _singleTapTimer?.cancel();
      if (_dragging) {
        _ffi?.inputModel.tapUp(MouseButtons.left);
        _dragging = false;
      }
      _scrollAccum = 0;
      return;
    }
    if (_pointers.length > 1) return;
    _downPos = event.localPosition;
    _dragging = false;
    _rightClicked = false;
    if (!_mouseMode) _moveTo(event.localPosition);
    // Segurar sem mexer = clique direito (no cursor, no modo mouse).
    _longPressTimer?.cancel();
    _longPressTimer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted || _dragging || _pointers.length != 1) return;
      _rightClicked = true;
      if (_mouseMode) {
        _tapAtCursor(MouseButtons.right);
      } else {
        _ffi?.inputModel.tap(MouseButtons.right);
      }
    });
  }

  void _onPointerMove(PointerMoveEvent event) {
    final previous = _pointers[event.pointer];
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length == 2 && previous != null) {
      // Dois dedos: rola a página do cliente.
      _scrollAccum += event.localPosition.dy - previous.dy;
      while (_scrollAccum.abs() >= 24) {
        final step = _scrollAccum > 0 ? 1 : -1;
        _ffi?.inputModel.scroll(step);
        _scrollAccum -= step * 24;
      }
      return;
    }
    if (_pointers.length != 1) return;
    final down = _downPos;
    if (down == null) return;
    if (_mouseMode && _rightClicked && !_dragging) {
      if ((event.localPosition - down).distance > 12) {
        _dragging = true;
        final pos = _cursorRemotePos.value;
        if (pos != null) _ffi?.inputModel.moveMouse(pos.dx, pos.dy);
        _ffi?.inputModel.tapDown(MouseButtons.left);
      }
      return;
    }
    if (_mouseMode && _dragging) {
      if (previous != null) {
        _moveCursorBy(event.localPosition - previous);
      }
      return;
    }
    if (_rightClicked) return;
    if (_mouseMode && !_dragging) {
      if (previous != null) {
        _moveCursorBy(event.localPosition - previous);
      }
      return;
    }
    if (!_dragging && (event.localPosition - down).distance > 10) {
      // Mexeu: vira arrasto (botão esquerdo apertado onde começou).
      _longPressTimer?.cancel();
      _dragging = true;
      _moveTo(down);
      _ffi?.inputModel.tapDown(MouseButtons.left);
    }
    if (_dragging) _moveTo(event.localPosition);
  }

  void _onPointerUp(PointerEvent event) {
    final wasSingle = _pointers.length == 1;
    _pointers.remove(event.pointer);
    _longPressTimer?.cancel();
    if (!wasSingle) return;
    if (_dragging) {
      if (!_mouseMode) _moveTo(event.localPosition);
      _ffi?.inputModel.tapUp(MouseButtons.left);
      _dragging = false;
    } else if (!_rightClicked) {
      // Build 30: dois toques voltam à grade sem reconectar; toque
      // simples espera 250 ms e clica (no cursor, no modo mouse;
      // onde tocou, no toque direto).
      final pos = event.localPosition;
      if (_singleTapTimer?.isActive ?? false) {
        _singleTapTimer?.cancel();
        _model.focusedCellId.value = null;
      } else {
        _singleTapTimer = Timer(const Duration(milliseconds: 250), () {
          if (!mounted) return;
          if (_mouseMode) {
            _tapAtCursor(MouseButtons.left);
          } else {
            _moveTo(pos);
            _ffi?.inputModel.tap(MouseButtons.left);
          }
        });
      }
    }
    _downPos = null;
    _rightClicked = false;
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _pointers.remove(event.pointer);
    _longPressTimer?.cancel();
    if (_dragging) {
      _ffi?.inputModel.tapUp(MouseButtons.left);
      _dragging = false;
    }
    _downPos = null;
    _rightClicked = false;
  }

  // ------------------------------------------------------------------
  // Teclado da tela cheia
  // ------------------------------------------------------------------

  void _toggleKeyboard() {
    if (_keyboardOpen) {
      _closeKeyboard();
    } else {
      setState(() => _keyboardOpen = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _keyboardFocusNode.requestFocus();
      });
    }
  }

  void _closeKeyboard() {
    if (!_keyboardOpen) return;
    setState(() => _keyboardOpen = false);
    _keyboardFocusNode.unfocus();
  }

  void _onKeyboardChanged(String newValue) {
    if (_resettingText) return;
    final ffi = _ffi;
    if (ffi == null) return;
    final input = ffi.inputModel;
    if (newValue.length < _initText.length) {
      for (var i = 0; i < _initText.length - newValue.length; i++) {
        input.inputKey('VK_BACK');
      }
    } else if (newValue.length > _initText.length) {
      for (final char in newValue.substring(_initText.length).split('')) {
        if (char == '\n') {
          input.inputKey('VK_RETURN');
        } else if (char == ' ') {
          input.inputKey('VK_SPACE');
        } else {
          input.inputKey(char);
        }
      }
    }
    _resettingText = true;
    _textController.value = const TextEditingValue(
      text: _initText,
      selection: TextSelection.collapsed(offset: _initText.length),
    );
    _resettingText = false;
  }

  /// Fecha o quadro e abre a sessão normal (voz, arquivos, chat, zoom).
  Future<void> _openFullSession() async {
    final id = _client.id;
    _model.focusedCellId.value = null;
    MrSessionPool.close(_entry);
    _model.disconnectClient(id);
    await connect(context, id);
  }

  // ------------------------------------------------------------------
  // Tela
  // ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final focused = _focused;
      return Container(
        decoration: BoxDecoration(
          color: MyTheme.hudPanel,
          border: Border.all(
            color: focused ? const Color(0xFF8B5CF6) : MyTheme.hudBorderCyan,
            width: focused ? 2.0 : 1.0,
          ),
          borderRadius: BorderRadius.circular(6),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Stack(
            children: [
              Positioned.fill(child: _buildBody(focused)),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: _buildMiniBar(focused),
              ),
            ],
          ),
        ),
      );
    });
  }

  Widget _miniBarButton(IconData icon, String tooltip, VoidCallback onPressed) {
    return IconButton(
      icon: Icon(icon, size: 20, color: Colors.white70),
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      onPressed: onPressed,
    );
  }

  Widget _buildStatusDot() {
    return Obx(() {
      final Color color;
      switch (_status.value) {
        case DvrCellStatus.connected:
          color = const Color.fromARGB(255, 50, 190, 166);
          break;
        case DvrCellStatus.connecting:
          color = Colors.amber;
          break;
        case DvrCellStatus.noProgress:
        case DvrCellStatus.error:
          color = const Color.fromARGB(255, 224, 79, 95);
          break;
        case DvrCellStatus.needsPassword:
          color = Colors.amber;
          break;
        case DvrCellStatus.idle:
          color = Colors.grey;
          break;
      }
      return Container(
        width: 10,
        height: 10,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      );
    });
  }

  Widget _buildMiniBar(bool focused) {
    return Container(
      // Build 31: barra sólida (sem translucidez sobre a imagem).
      color: MyTheme.hudPanel,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Row(
        children: [
          if (focused)
            _miniBarButton(
              Icons.arrow_back,
              'Voltar à grade',
              () => _model.focusedCellId.value = null,
            ),
          _buildStatusDot(),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _client.name,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.bold,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Obx(() => _sessionTime.value.isEmpty
              ? const SizedBox.shrink()
              : Text(
                  _sessionTime.value,
                  style: TextStyle(color: Colors.grey[400], fontSize: 12),
                )),
          if (focused) ...[
            _miniBarButton(
              _mouseMode ? Icons.mouse : Icons.touch_app,
              _mouseMode
                  ? 'Mouse — tocar para toque direto'
                  : 'Toque direto — tocar para mouse',
              () => setState(() => _mouseMode = !_mouseMode),
            ),
            _miniBarButton(Icons.keyboard, 'Teclado', _toggleKeyboard),
            _miniBarButton(
              Icons.open_in_full,
              'Sessão completa',
              _openFullSession,
            ),
          ] else if (widget.slot.mounted)
            _miniBarButton(
              Icons.fullscreen,
              'Tela cheia',
              () => _model.focusedCellId.value = _client.id,
            ),
          _miniBarButton(
            Icons.close,
            'Desconectar',
            _disconnect,
          ),
        ],
      ),
    );
  }

  Widget _buildBody(bool focused) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _bodySize = constraints.biggest;
        return Obx(() {
          // A sessão vive montada desde que o quadro entra na grade; o
          // estado só decide o que fica por cima da imagem.
          if (!widget.slot.mounted) {
            return _buildStateBody(
              'Desconectado',
              actionLabel: 'Conectar',
              onAction: () => _model.connectClient(_client),
            );
          }
          if (_status.value == DvrCellStatus.needsPassword) {
            return _buildPasswordBody(_client.name);
          }
          if (_status.value == DvrCellStatus.error) {
            final err = _cellError.value;
            return _buildStateBody(
              err == null ? 'Erro de conexão' : '${err.title}\n${err.text}',
              actionLabel: 'Tentar de novo',
              onAction: () => _model.connectClient(_client),
            );
          }
          if (_status.value == DvrCellStatus.noProgress) {
            return _buildStateBody(
              'Não conectou',
              actionLabel: 'Tentar de novo',
              onAction: () => _model.connectClient(_client),
            );
          }
          return Stack(
            fit: StackFit.expand,
            children: [
              _buildImage(focused),
              if (_ffi != null)
                Positioned.fill(
                  child: MrCursorOverlay(
                    ffi: _ffi!,
                    bodySize: _bodySize,
                    fitRect: _fitRect,
                    localRemotePos: _cursorRemotePos,
                  ),
                ),
              // Build 31 (integração): aviso de conexão SÓ sem
              // imagem (visual: sem véu azulado sobre imagem viva —
              // antes o Obx do status não reconstruía quando o
              // quadro chegava e o hudPanel a 54% ficava por cima,
              // fosco parecendo seleção) e nunca bloqueando o
              // toque (stream: IgnorePointer dentro do
              // AnimatedBuilder que escuta a chegada da imagem).
              if (_ffi == null)
                IgnorePointer(child: _buildConnectingOverlay())
              else
                AnimatedBuilder(
                  animation: _ffi!.imageModel,
                  builder: (context, _) => _ffi!.imageModel.image == null
                      ? IgnorePointer(child: _buildConnectingOverlay())
                      : const SizedBox.shrink(),
                ),
              if (focused && _keyboardOpen) _buildHiddenKeyboardField(),
            ],
          );
        });
      },
    );
  }

  Widget _buildImage(bool focused) {
    final ffi = _ffi;
    if (ffi == null) return Container(color: MyTheme.hudPanel);
    // Build 31: fronteira de repintura própria (imagem x barra).
    final image = RepaintBoundary(
      child: AnimatedBuilder(
        animation: ffi.imageModel,
        builder: (context, _) => CustomPaint(
          painter: _DvrImagePainter(image: ffi.imageModel.image),
          size: Size.infinite,
          willChange: true,
        ),
      ),
    );
    if (focused) {
      // Tela cheia: o toque controla o cliente.
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: image,
      );
    }
    // Na grade: tocar abre em tela cheia, não clica no cliente.
    // Build 31: Listener bruto — abre no encostar, sem esperar o
    // reconhecedor de toque disputar com as camadas por cima.
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => _model.focusedCellId.value = _client.id,
      child: image,
    );
  }

  Widget _buildConnectingOverlay() {
    // Só sem imagem (ver _buildBody): fundo HUD sólido, sem véu.
    return Container(
      color: MyTheme.hudPanel,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: MyTheme.hudCyan,
              ),
            ),
            const SizedBox(height: 10),
            // Obx próprio: o texto muda sem reconstruir a célula.
            Obx(
              () => Text(
                _waitText.value ?? 'Conectando a ${_client.name}…',
                style: const TextStyle(color: Colors.white, fontSize: 13),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHiddenKeyboardField() {
    return Positioned(
      left: 0,
      bottom: 0,
      width: 1,
      height: 1,
      child: TextField(
        controller: _textController,
        focusNode: _keyboardFocusNode,
        maxLines: null,
        keyboardType: TextInputType.multiline,
        autocorrect: false,
        onChanged: _onKeyboardChanged,
      ),
    );
  }

  Widget _buildStateBody(
    String text, {
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    return Container(
      color: MyTheme.hudPanel,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const Center(
            child: Image(
              image: AssetImage('assets/icon.png'),
              width: 96,
              height: 96,
              fit: BoxFit.contain,
              color: Color.fromRGBO(255, 255, 255, 0.15),
              colorBlendMode: BlendMode.modulate,
            ),
          ),
          Center(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _client.name,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    text,
                    style: TextStyle(color: Colors.grey[400], fontSize: 13),
                    textAlign: TextAlign.center,
                  ),
                  if (actionLabel != null) ...[
                    const SizedBox(height: 12),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: MyTheme.hudCyan,
                      ),
                      onPressed: onAction,
                      child: Text(
                        actionLabel,
                        style: const TextStyle(color: MyTheme.hudPanel),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Desenha a imagem remota encaixada (contain) no quadro. Não usa o
/// canvas da sessão única, que é dimensionado para a janela inteira.
class _DvrImagePainter extends CustomPainter {
  final ui.Image? image;

  _DvrImagePainter({required this.image});

  @override
  void paint(Canvas canvas, Size size) {
    final img = image;
    if (img == null || size.isEmpty) return;
    final scale = math.max(size.width / img.width, size.height / img.height); // build 27: preenche o quadrado (cover)
    final w = img.width * scale;
    final h = img.height * scale;
    final dst = Rect.fromLTWH((size.width - w) / 2, (size.height - h) / 2, w, h);
    final src = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
    canvas.drawImageRect(
      img,
      src,
      dst,
      // Build 31: medium (mipmaps) ao reduzir = nítido e leve;
      // high (bicúbico por quadro) só ao ampliar.
      Paint()
        ..filterQuality =
            scale < 1 ? FilterQuality.medium : FilterQuality.high,
    );
  }

  @override
  bool shouldRepaint(_DvrImagePainter oldDelegate) =>
      oldDelegate.image != image;
}
