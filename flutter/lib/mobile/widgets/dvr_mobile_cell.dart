// Caminho no repositório: flutter/lib/mobile/widgets/dvr_mobile_cell.dart
// Painel DVR do MR Acesso Remoto — grade no celular (build 21).
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/dvr_client_registry.dart';
import '../../models/dvr_model.dart';
import '../../models/input_model.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';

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
class DvrMobileCell extends StatefulWidget {
  final DvrClient client;
  final DvrSlot slot;
  final DvrModel model;

  const DvrMobileCell({
    Key? key,
    required this.client,
    required this.slot,
    required this.model,
  }) : super(key: key);

  @override
  State<DvrMobileCell> createState() => _DvrMobileCellState();
}

class _DvrMobileCellState extends State<DvrMobileCell> {
  FFI? _ffi;
  Timer? _clockTimer;
  Timer? _progressTimer;
  Timer? _retryTimer; // build 27: reconexão automática
  int _attempts = 0; // build 27
  Worker? _focusedWorker;
  final Rx<DvrCellStatus> _status = DvrCellStatus.idle.obs;
  final Rxn<MrCellError> _cellError = Rxn<MrCellError>();
  final TextEditingController _passwordController = TextEditingController();
  bool _wrongPassword = false;

  /// Build 26: espera de aceite / código de verificação desta sessão,
  /// mostrado DENTRO do quadrado (antes caía no diálogo global, que
  /// numa sessão de quadrado não aparece, e o quadrado ficava girando
  /// até virar "Não conectou" sem explicação). null = conectando normal.
  final RxnString _waitText = RxnString();

  /// Build 24: erro e pedido de senha desta sessão ficam DENTRO do
  /// quadrado. Antes iam para o diálogo global: o erro de um quadrado
  /// travava o quad inteiro e o pedido de senha empilhava atrás,
  /// deixando os quadrados girando para sempre (15/12).
  bool _handleCellMsgBox(Map<String, dynamic> evt) {
    if (!mounted) return false;
    final type = (evt['type'] ?? '').toString();
    final title = (evt['title'] ?? '').toString();
    final text = (evt['text'] ?? '').toString();
    if (type == 'input-password' || type == 're-input-password') {
      _wrongPassword = type == 're-input-password';
      _waitText.value = null;
      _status.value = DvrCellStatus.needsPassword;
      _progressTimer?.cancel();
      return true;
    }
    // Build 26: o computador do cliente está esperando alguém aceitar
    // lá (modo clique). Texto dentro do quadrado e SEM o timer de
    // noProgress: quem fecha se ninguém aceitar é o host (180 s), e o
    // erro dele chega aqui pelo ramo de erro abaixo.
    if (type == 'wait-remote-accept-nook') {
      _waitText.value = 'Aguardando aceite no computador do cliente…';
      _status.value = DvrCellStatus.connecting;
      final ffi = _ffi;
      if (ffi != null) _armProgressTimer(ffi); // build 27: não espera 180 s
      return true;
    }
    // Build 26: código de verificação não se digita no quadrado; a
    // sessão principal daquele cliente é quem pede e recebe o código.
    if (type == 'input-2fa') {
      _waitText.value =
          'Este computador pede código de verificação — abra a sessão principal dele.';
      _status.value = DvrCellStatus.connecting;
      _progressTimer?.cancel();
      return true;
    }
    if (text == 'Waiting for image...' || type == 'success') {
      return true; // a imagem chega pelo callback; sem diálogo
    }
    if (type.contains('error') ||
        title == 'Connection Error' ||
        type == 'restarting' ||
        type == 'restarting-show') {
      _progressTimer?.cancel();
      if (_autoRetry(text)) return true; // build 27
      _cellError.value = MrCellError(
        _translateCellError(title),
        _translateCellError(text),
      );
      _waitText.value = null;
      _status.value = DvrCellStatus.error;
      return true;
    }
    return false;
  }


  /// Build 27: reconexão automática e rápida. Erro de conexão (ex.:
  /// "Software caused connection abort (os error 103)"), espera de
  /// aceite que não anda ou 28 s sem imagem NÃO param o quadrado nem
  /// pedem toque: fecha a sessão morta e tenta de novo sozinho, até
  /// 6 vezes, com espera curta crescente (1, 2, 3, 5, 8 s). Só depois
  /// disso mostra o erro com "Tentar de novo". Era isto que fazia o
  /// quad demorar minutos: cada quadrado que caía ficava parado
  /// esperando o técnico, e a espera de aceite no host dura até 180 s.
  bool _autoRetry(String motivo) {
    if (!mounted || _attempts >= 6) return false;
    _attempts++;
    _waitText.value = 'Reconectando sozinho… tentativa $_attempts de 6';
    _status.value = DvrCellStatus.connecting;
    _progressTimer?.cancel();
    _retryTimer?.cancel();
    final espera = [1, 2, 3, 5, 8, 8][_attempts - 1];
    _retryTimer = Timer(Duration(seconds: espera), () {
      if (!mounted) return;
      _stopSession(keepStatus: true);
      _startSession();
    });
    return true;
  }

  /// Build 27: vigia de progresso curto (28 s). Sem imagem nesse
  /// tempo, reconecta sozinho em vez de girar por minutos.
  void _armProgressTimer(FFI ffi) {
    _progressTimer?.cancel();
    _progressTimer = Timer(const Duration(seconds: 28), () {
      if (!mounted || _ffi != ffi) return;
      if (_status.value == DvrCellStatus.connecting &&
          !_autoRetry('sem imagem')) {
        _status.value = DvrCellStatus.noProgress;
      }
    });
  }

  String _translateCellError(String s) {
    switch (s) {
      case 'Connection Error':
        return 'Erro de conexão';
      case 'ID does not exist':
        return 'ID não existe. Confira o ID cadastrado (sem zero na frente).';
      case 'Failed to connect to rendezvous server':
        return 'Não conseguiu falar com o servidor. Confira a internet.';
      case 'Timeout':
        return 'Demorou demais para conectar.';
      default:
        if (s.contains('connection abort') || s.contains('os error 103')) {
          return 'A conexão caiu no caminho. Tentando de novo sozinho.';
        }
        return s;
    }
  }

  void _submitPassword() {
    final ffi = _ffi;
    final password = _passwordController.text;
    if (ffi == null || password.isEmpty) return;
    _passwordController.clear();
    _waitText.value = null;
    _status.value = DvrCellStatus.connecting;
    ffi.login('', '', ffi.sessionId, password, true);
    _armProgressTimer(ffi); // build 27
  }

  Widget _buildPasswordBody(String label) {
    return Container(
      color: Colors.black,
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
                    backgroundColor: MyTheme.accent),
                onPressed: _submitPassword,
                child: const Text('Conectar',
                    style: TextStyle(color: Colors.black)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  final RxString _sessionTime = ''.obs;
  DateTime? _firstImageAt;
  bool _audioMutedByDvr = false;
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
  final Map<int, Offset> _pointers = {};
  Timer? _longPressTimer;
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
    if (widget.slot.mounted) {
      _startSession();
    }
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_firstImageAt != null && mounted) {
        _sessionTime.value =
            _formatDuration(DateTime.now().difference(_firstImageAt!));
      }
    });
    // Som e qualidade seguem o quadro em tela cheia: na grade todos
    // calam e ficam em qualidade baixa; em tela cheia, só aquele fala.
    _focusedWorker = ever<String?>(_model.focusedCellId, (id) {
      final ffi = _ffi;
      if (ffi == null || !mounted) return;
      if (id == _client.id) {
        ffi.inputModel.enterOrLeave(true);
        _unmuteAudio(ffi);
        _setQuality(ffi, kRemoteImageQualityBalanced);
      } else {
        _muteAudio(ffi);
        _setQuality(ffi, kRemoteImageQualityLow);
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
      _stopSession();
    } else if (isMounted && (!wasMounted || nonceChanged)) {
      // Montado ou reiniciado ("Tentar de novo"): sessão nova do zero.
      _stopSession(keepStatus: true);
      _startSession();
    }
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _progressTimer?.cancel();
    _retryTimer?.cancel();
    _longPressTimer?.cancel();
    _focusedWorker?.dispose();
    _textController.dispose();
    _passwordController.dispose();
    _keyboardFocusNode.dispose();
    _stopSession();
    super.dispose();
  }

  void _startSession() {
    _status.value = DvrCellStatus.connecting;
    _waitText.value = null;
    _firstImageAt = null;
    _sessionTime.value = '';
    _audioMutedByDvr = false;
    // Sessão própria do quadro: UUID novo, sem usar o singleton da
    // sessão única (gFFI continua livre para a conexão normal).
    final ffi = FFI(Uuid().v4obj());
    _ffi = ffi;
    _cellError.value = null;
    _wrongPassword = false;
    ffi.ffiModel.mrCellMsgBoxHandler = _handleCellMsgBox;
    ffi.ffiModel.mrFixedDisplay = true; // build 25: quadro fixo
    ffi.ffiModel.updateEventListener(ffi.sessionId, _client.id);
    ffi.imageModel.addCallbackOnFirstImage((String peerId) {
      if (!mounted || _ffi != ffi) return;
      _firstImageAt = DateTime.now();
      _waitText.value = null;
      _status.value = DvrCellStatus.connected;
      _attempts = 0; // build 27
      _retryTimer?.cancel();
      _progressTimer?.cancel();
      // Build 26 (sessão irmã): esta sessão já está autorizada —
      // guarda o token dela para a próxima célula do mesmo cliente
      // (outro quadro dele, ou este quadro reconectado) herdar a
      // autorização em vez de pedir senha/aceite de novo.
      MrSiblingTokens.remember(
        _client.id,
        bind.sessionGetConnToken(sessionId: ffi.sessionId),
      );
      _model.setCellConnected(_client.id, true);
      _applyCellPolicy(ffi);
    });
    // Build 26: a grade não tem sessão principal; o token vem do
    // registro por cliente (primeira célula dele já autorizada, no
    // quad ou nesta grade). Sem token, sessão nova normal: a
    // primeira célula continua pedindo senha/aceite.
    ffi.start(_client.id, connToken: MrSiblingTokens.forPeer(_client.id));
    _armProgressTimer(ffi); // build 27
  }

  void _stopSession({bool keepStatus = false}) {
    final ffi = _ffi;
    _ffi = null;
    _progressTimer?.cancel();
    _progressTimer = null;
    _firstImageAt = null;
    _sessionTime.value = '';
    if (!keepStatus) _status.value = DvrCellStatus.idle;
    _model.setCellConnected(_client.id, false);
    if (ffi != null) {
      // Fecha já, sem esperar: quadro desmontado não segura sessão.
      unawaited(bind.sessionClose(sessionId: ffi.sessionId));
      unawaited(ffi.close());
    }
  }

  void _applyCellPolicy(FFI ffi) {
    // Na grade: qualidade baixa (4 decodificadores no celular) e áudio
    // desligado. Em tela cheia o _focusedWorker sobe a qualidade e
    // libera o som só deste quadro.
    _setQuality(
        ffi, _focused ? kRemoteImageQualityBalanced : kRemoteImageQualityLow);
    if (!_focused) _muteAudio(ffi);
  }

  void _setQuality(FFI ffi, String quality) {
    bind.sessionSetImageQuality(sessionId: ffi.sessionId, value: quality);
  }

  void _muteAudio(FFI ffi) {
    final muted = bind.sessionGetToggleOptionSync(
      sessionId: ffi.sessionId,
      arg: 'disable-audio',
    );
    if (!muted) {
      bind.sessionToggleOption(
        sessionId: ffi.sessionId,
        value: 'disable-audio',
      );
      _audioMutedByDvr = true;
    }
  }

  void _unmuteAudio(FFI ffi) {
    if (!_audioMutedByDvr) return;
    final muted = bind.sessionGetToggleOptionSync(
      sessionId: ffi.sessionId,
      arg: 'disable-audio',
    );
    if (muted) {
      bind.sessionToggleOption(
        sessionId: ffi.sessionId,
        value: 'disable-audio',
      );
    }
    _audioMutedByDvr = false;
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
  Rect? _fitRect(Size box, ui.Image image) {
    if (box.isEmpty || image.width == 0 || image.height == 0) return null;
    final scale = math.max(box.width / image.width, box.height / image.height); // build 27: preenche o quadrado (cover)
    final w = image.width * scale;
    final h = image.height * scale;
    return Rect.fromLTWH((box.width - w) / 2, (box.height - h) / 2, w, h);
  }

  /// Converte o toque no quadro para a coordenada da tela do cliente.
  Offset? _toRemote(Offset local) {
    final ffi = _ffi;
    final image = ffi?.imageModel.image;
    if (ffi == null || image == null) return null;
    final fit = _fitRect(_bodySize, image);
    if (fit == null) return null;
    final rect = ffi.ffiModel.rect;
    final originX = rect?.left ?? 0;
    final originY = rect?.top ?? 0;
    final remoteW = rect?.width ?? image.width.toDouble();
    final remoteH = rect?.height ?? image.height.toDouble();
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
    ffi.inputModel.moveMouse(remote.dx, remote.dy);
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length == 2) {
      // Segundo dedo: cancela clique/arrasto e vira rolagem.
      _longPressTimer?.cancel();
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
    _moveTo(event.localPosition);
    // Segurar sem mexer = clique direito.
    _longPressTimer?.cancel();
    _longPressTimer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted || _dragging || _pointers.length != 1) return;
      _rightClicked = true;
      _ffi?.inputModel.tap(MouseButtons.right);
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
    if (_pointers.length != 1 || _rightClicked) return;
    final down = _downPos;
    if (down == null) return;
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
      _moveTo(event.localPosition);
      _ffi?.inputModel.tapUp(MouseButtons.left);
      _dragging = false;
    } else if (!_rightClicked) {
      // Toque simples: clica onde tocou.
      _moveTo(event.localPosition);
      _ffi?.inputModel.tap(MouseButtons.left);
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
          color: Colors.black,
          border: Border.all(
            color: focused ? MyTheme.accent : MyTheme.hudBorderCyan,
            width: focused ? 2.0 : 1.0,
          ),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Column(
          children: [
            _buildMiniBar(focused),
            Expanded(child: _buildBody(focused)),
          ],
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
            () => _model.disconnectClient(_client.id),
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
              if (_status.value == DvrCellStatus.connecting)
                _buildConnectingOverlay(),
              if (focused && _keyboardOpen) _buildHiddenKeyboardField(),
            ],
          );
        });
      },
    );
  }

  Widget _buildImage(bool focused) {
    final ffi = _ffi;
    if (ffi == null) return Container(color: Colors.black);
    final image = AnimatedBuilder(
      animation: ffi.imageModel,
      builder: (context, _) => CustomPaint(
        painter: _DvrImagePainter(image: ffi.imageModel.image),
        size: Size.infinite,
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
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _model.focusedCellId.value = _client.id,
      child: image,
    );
  }

  Widget _buildConnectingOverlay() {
    return Container(
      color: Colors.black54,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: MyTheme.accent,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              _waitText.value ?? 'Conectando a ${_client.name}…',
              style: const TextStyle(color: Colors.white, fontSize: 13),
              textAlign: TextAlign.center,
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
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const Center(
            child: Opacity(
              opacity: 0.15,
              child: Image(
                image: AssetImage('assets/icon.png'),
                width: 96,
                height: 96,
                fit: BoxFit.contain,
              ),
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
                        backgroundColor: MyTheme.accent,
                      ),
                      onPressed: onAction,
                      child: Text(
                        actionLabel,
                        style: const TextStyle(color: Colors.black),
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
      Paint()..filterQuality = FilterQuality.medium,
    );
  }

  @override
  bool shouldRepaint(_DvrImagePainter oldDelegate) =>
      oldDelegate.image != image;
}
