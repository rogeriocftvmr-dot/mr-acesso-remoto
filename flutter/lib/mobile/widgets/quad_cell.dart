// Caminho no repositório: flutter/lib/mobile/widgets/quad_cell.dart
// Quad dentro da sessão — MR Acesso Remoto (build 22; pool e
// transferência entre quadrados na build 28; enquadramento justo,
// mini-barra sobreposta e barra de funções na build 29; dois
// toques robustos na build 32).
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/dvr_model.dart';
import '../../models/input_model.dart';
import '../../models/model.dart';
import '../../models/mr_session_pool.dart';
import '../../models/platform_model.dart';
import '../../models/quad_model.dart';
import '../../models/quad_transfer.dart';
import '../../common/widgets/quad_transfer_sheet.dart';
import 'mr_cursor_overlay.dart';

/// Um quadrado do quad.
///
/// Cada quadrado tem a sua própria sessão, vinda do pool de sessões
/// aquecidas (build 28): ao abrir a sessão principal, os monitores já
/// conectam em segundo plano; abrir o quad só adota. É isso que
/// permite misturar: dois quadrados podem ser dois monitores do MESMO
/// cliente e os outros dois podem ser de outro cliente. Fechar o quad
/// devolve as sessões ao pool; reabrir é instantâneo.
///
/// Transferência (build 28): o botão da mini-barra copia pasta/arquivo
/// daqui para este aparelho e cola/envia para os outros quadrados
/// (vários de uma vez). Não existe cliente -> cliente direto: passa
/// por este aparelho, e a folha diz isso. O quadrado se registra no
/// coordenador ao adotar a sessão do pool e se desregistra ao
/// desmontar; fechar o quad cancela o que estiver andando.
///
/// Toque no quad: um toque seleciona o quadrado e move o mouse do
/// cliente para onde tocou; dois toques abrem em tela cheia. Na tela
/// cheia o toque controla (clica, arrasta, segurar = clique direito,
/// dois dedos rolam) e dois toques voltam ao quad. Para o clique da
/// tela cheia não disparar antes do segundo toque, o clique simples
/// espera a janela de dois toques (450 ms na build 32 — era 250 ms
/// e o segundo toque dele não entrava) — é o preço do "dois cliques
/// volta" que ele pediu; o botão de voltar na mini-barra continua
/// imediato.
/// Build 29: ações que a barra de funções do quad (igual à da
/// sessão única) dispara no quadrado selecionado/em tela cheia.
/// A célula se registra ao montar e se desregistra ao desmontar;
/// nenhuma ação mexe em conexão, token ou pool.
class QuadCellActions {
  final VoidCallback toggleKeyboard;

  /// Build 30: troca mouse/trackpad <-> toque direto neste quadrado.
  final VoidCallback toggleMouseMode;
  final bool Function() isMouseMode;
  final VoidCallback clickLeft;
  final VoidCallback clickRight;
  final VoidCallback scrollUp;
  final VoidCallback scrollDown;
  final VoidCallback closeCell;

  const QuadCellActions({
    required this.toggleKeyboard,
    required this.toggleMouseMode,
    required this.isMouseMode,
    required this.clickLeft,
    required this.clickRight,
    required this.scrollUp,
    required this.scrollDown,
    required this.closeCell,
  });
}

class QuadCell extends StatefulWidget {
  final int index;
  final QuadSlotSpec spec;
  final QuadModel model;

  /// Build 28: sem uso (abertura em paralelo, sem escalonar). Mantido
  /// só para não quebrar quem ainda passa o parâmetro.
  final Duration startDelay;

  /// Abre a folha "Adicionar tela" / "Trocar tela" deste quadrado.
  final VoidCallback onChangeSlot;

  /// Build 29: entrega as ações deste quadrado para a barra de
  /// funções do quad (null ao desmontar).
  final void Function(int index, QuadCellActions? actions)? onActionsReady;

  const QuadCell({
    Key? key,
    required this.index,
    required this.spec,
    required this.model,
    required this.onChangeSlot,
    this.onActionsReady,
    this.startDelay = Duration.zero,
  }) : super(key: key);

  @override
  State<QuadCell> createState() => _QuadCellState();
}

class _QuadCellState extends State<QuadCell> {
  /// Build 28: a sessão vive no pool (pré-aquecida ao abrir a sessão
  /// principal, mantida ao fechar o quad). O quadrado só adota:
  /// abrir o quad com imagem pronta é o normal, não a exceção.
  MrWarmSession? _entry;
  Timer? _clockTimer;
  Worker? _focusedWorker;
  final TextEditingController _passwordController = TextEditingController();

  FFI? get _ffi => _entry?.ffi;
  Rx<DvrCellStatus> get _status => _entry!.status;
  Rxn<MrCellError> get _cellError => _entry!.cellError;
  RxnString get _waitText => _entry!.waitText;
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

  static const String _initText =
      '1111111111111111111111111111111111111111111111111111111111111111';
  final TextEditingController _textController =
      TextEditingController(text: _initText);
  final FocusNode _keyboardFocusNode = FocusNode();
  bool _keyboardOpen = false;
  bool _resettingText = false;

  /// Build 30: modo mouse/trackpad (padrão) — arrastar o dedo
  /// movimenta o cursor visível sem apertar botão; toque clica onde
  /// o cursor está; segurar e arrastar seleciona/arrasta. Modo
  /// toque direto: o dedo clica/arrasta onde toca (comportamento
  /// anterior). Troca na mini-barra e na barra de funções.
  bool _mouseMode = true;

  /// Última posição remota do cursor mandada por esta célula
  /// (desenho imediato da seta, sem esperar o cliente responder).
  final ValueNotifier<Offset?> _cursorRemotePos = ValueNotifier(null);

  final Map<int, Offset> _pointers = {};
  Timer? _longPressTimer;
  Timer? _singleTapTimer;
  Offset? _downPos;
  DateTime? _downAt;
  bool _dragging = false;

  /// Build 32: dois toques robustos. Na grade, janela de 600 ms
  /// entre soltar o primeiro toque e encostar o segundo (era
  /// 400 ms), primeiro toque de até 500 ms encostado (era 400 ms)
  /// e folga de 40 px sem mexer (era 24 px) — o toque dele é mais
  /// lento e menos preciso que a janela antiga. Na tela cheia,
  /// janela de 450 ms (era 250 ms soltar->soltar): o preço é o
  /// clique simples esperar esses 450 ms antes de clicar no
  /// cliente, senão o primeiro clique dispararia e dois toques
  /// nunca voltariam ao quad. Nos dois casos o segundo toque tem
  /// que ser perto do primeiro (72 px): dois cliques longe um do
  /// outro são dois cliques, não dois toques — o anterior clica
  /// na hora, sem esperar.
  static const Duration _gridDoubleTapWindow =
      Duration(milliseconds: 600);
  static const Duration _gridTapMaxDuration =
      Duration(milliseconds: 500);
  static const double _gridTapSlop = 40;
  static const Duration _doubleTapWindow = Duration(milliseconds: 450);
  static const double _doubleTapSlop = 72;
  Offset? _pendingTapPos;
  DateTime? _pendingTapAt;
  bool _rightClicked = false;
  double _scrollAccum = 0;

  QuadModel get _model => widget.model;
  QuadSlotSpec get _spec => widget.spec;
  bool get _focused => _model.focusedIndex.value == widget.index;
  bool get _selected => _model.selectedIndex.value == widget.index;

  @override
  void initState() {
    super.initState();
    // Adota a sessão aquecida deste monitor (ou nasce uma agora, em
    // paralelo com os outros quadrados, sem escalonar).
    final entry = MrSessionPool.acquire(
      peerId: _spec.peerId,
      displayIndex: _spec.displayIndex,
      connToken: _siblingToken(),
    );
    _entry = entry;
    entry.onFirstImageExtra = () {
      if (mounted) _applyCellPolicy();
    };
    if (entry.status.value == DvrCellStatus.connected) {
      _applyCellPolicy();
    }
    // Build 28 (transferência): registra DEPOIS de adotar a sessão do
    // pool. Os callbacks leem a entrada na hora do uso — se o pool
    // reconectar e trocar o FFI por baixo, o token sai da sessão viva;
    // "conectado" é o status da entrada, não um estado do widget.
    MrQuadTransferHub.instance.registerCell(MrQuadCellRef(
      index: widget.index,
      label: _spec.label,
      peerId: _spec.peerId,
      ffi: () => _entry?.ffi,
      connected: () => _entry?.status.value == DvrCellStatus.connected,
    ));
    widget.onActionsReady?.call(
      widget.index,
      QuadCellActions(
        toggleKeyboard: _toggleKeyboardFromBar,
        toggleMouseMode: () {
          if (mounted) setState(() => _mouseMode = !_mouseMode);
        },
        isMouseMode: () => _mouseMode,
        clickLeft: () => _ffi?.inputModel.tap(MouseButtons.left),
        clickRight: () => _ffi?.inputModel.tap(MouseButtons.right),
        scrollUp: () => _ffi?.inputModel.scroll(-1),
        scrollDown: () => _ffi?.inputModel.scroll(1),
        closeCell: () {
          MrSessionPool.close(_entry);
          _model.setSlot(widget.index, null);
        },
      ),
    );
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_firstImageAt != null && mounted) {
        final text =
            _formatDuration(DateTime.now().difference(_firstImageAt!));
        if (text != _sessionTime.value) _sessionTime.value = text;
      }
    });
    _focusedWorker = ever<int?>(_model.focusedIndex, (index) {
      final ffi = _ffi;
      if (ffi == null || !mounted) return;
      if (index == widget.index) {
        ffi.inputModel.enterOrLeave(true);
        entry.unmuteAudio();
        entry.setQuality(kRemoteImageQualityBalanced);
        // Build 31: tela cheia não nasce preta nem congelada —
        // destrava o buffer de quadros e pede o quadro completo
        // ao abrir (refresh sozinho não passava com o buffer
        // marcado como não buscado).
        entry.revive();
      } else {
        entry.muteAudio();
        // Build 31: fora de foco NÃO pede qualidade baixa. O QoS
        // do host é global e segue o pedido mais recente: os
        // quadrados vizinhos derrubavam o bitrate da tela cheia
        // e de tudo (imagem parada). Ver mr_session_pool.
        if (_keyboardOpen) _closeKeyboard();
      }
    });
  }

  @override
  void dispose() {
    widget.onActionsReady?.call(widget.index, null);
    // Desregistra antes de devolver a sessão ao pool: some dos
    // destinos de transferência e, se nenhum outro quadrado usa este
    // cliente, a sessão auxiliar de transferência dele fecha aqui.
    MrQuadTransferHub.instance.unregisterCell(widget.index);
    _clockTimer?.cancel();
    _longPressTimer?.cancel();
    _singleTapTimer?.cancel();
    _focusedWorker?.dispose();
    _cursorRemotePos.dispose();
    _textController.dispose();
    _keyboardFocusNode.dispose();
    _passwordController.dispose();
    // Devolve ao pool: fechar o quad não mata as sessões; reabrir
    // adota as mesmas, com imagem pronta. Quem fecha de verdade é o
    // botão de esvaziar, o "Tentar de novo" e fechar a principal.
    _entry?.onFirstImageExtra = null;
    MrSessionPool.release(_entry);
    super.dispose();
  }

  /// Token da sessão irmã: (1) sessão principal viva (gFFI), se o
  /// cliente deste quadrado é o dela; (2) registro por cliente.
  /// O token carrega também a rota que a principal provou (relay ou
  /// direto), para a irmã ir direto pelo mesmo caminho.
  String? _siblingToken() {
    final peerId = _spec.peerId.replaceAll(' ', '');
    if (!gFFI.closed && gFFI.id.replaceAll(' ', '') == peerId) {
      final token = bind.sessionGetConnToken(sessionId: gFFI.sessionId);
      if (token != null && token.isNotEmpty) return token;
    }
    return MrSiblingTokens.forPeer(_spec.peerId);
  }

  void _applyCellPolicy() {
    final entry = _entry;
    if (entry == null) return;
    // Build 31: só o foco pede qualidade; fora de foco só cala o
    // áudio (qualidade baixa de quadrado vizinho envenenava o
    // QoS global do host — ver mr_session_pool.setQuality).
    if (_focused) {
      entry.setQuality(kRemoteImageQualityBalanced);
      entry.revive();
    } else {
      entry.muteAudio();
    }
  }

  /// "Tentar de novo": fecha a sessão morta de verdade e remonta o
  /// quadrado, que adquire uma sessão nova do pool.
  void _retry() {
    MrSessionPool.close(_entry);
    _model.retrySlot(widget.index);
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
  // Toque
  // ------------------------------------------------------------------

  Rect? _fitRect(Size box, ui.Image image) =>
      _fitRectSize(box, Size(image.width.toDouble(), image.height.toDouble()));

  Rect? _fitRectSize(Size box, Size remote) {
    if (box.isEmpty || remote.width == 0 || remote.height == 0) return null;
    // Build 29: contain justo (math.min), igual no desenho e no
    // toque — ver _QuadImagePainter. Cover (build 27) preenchia,
    // mas cortava barra de título e barra de tarefas do cliente.
    final scale = math.min(box.width / remote.width, box.height / remote.height);
    final w = remote.width * scale;
    final h = remote.height * scale;
    return Rect.fromLTWH((box.width - w) / 2, (box.height - h) / 2, w, h);
  }

  /// Tamanho da tela do cliente mesmo sem imagem decodificada
  /// (build 31): tela cheia preta/congelada não pode matar o
  /// toque — a geometria vem do peer info, não do quadro.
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
  /// (trackpad), com leve aceleração para atravessar a tela sem
  /// precisar de vários arrastos. Não aperta botão nenhum.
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

  /// Clique onde o cursor está (modo mouse), sem mover para o dedo.
  void _tapAtCursor(MouseButtons button) {
    final ffi = _ffi;
    if (ffi == null) return;
    final pos = _cursorRemotePos.value;
    if (pos != null) ffi.inputModel.moveMouse(pos.dx, pos.dy);
    ffi.inputModel.tap(button);
  }

  /// No quad: um toque seleciona e move o mouse; dois toques abrem.
  ///
  /// Build 31: toque bruto (Listener), sem GestureDetector. O
  /// reconhecedor de dois toques competia com o toque simples e
  /// com as camadas por cima do quadrado (véu de conexão, barra):
  /// apertar não movimentava nem abria. Aqui o dedo encostou,
  /// selecionou e moveu; arrastar movimenta; segundo toque rápido
  /// abre grande na hora.
  DateTime? _gridLastTapUpAt;
  Offset? _gridLastTapPos;
  Offset? _gridDownPos;
  DateTime? _gridDownAt;
  int? _gridPointer;

  void _onGridPointerDown(PointerDownEvent event) {
    _model.selectedIndex.value = widget.index;
    _gridPointer = event.pointer;
    _gridDownPos = event.localPosition;
    _gridDownAt = DateTime.now();
    _moveTo(event.localPosition);
    // Build 32: segundo toque encostando dentro da janela de
    // 600 ms e perto do primeiro abre grande na hora, no encostar
    // (rapidez aprovada); longe dele é seleção/mouse, não abre.
    final last = _gridLastTapUpAt;
    final lastPos = _gridLastTapPos;
    if (last != null &&
        lastPos != null &&
        DateTime.now().difference(last) <= _gridDoubleTapWindow &&
        (event.localPosition - lastPos).distance <= _doubleTapSlop) {
      _gridLastTapUpAt = null;
      _gridLastTapPos = null;
      _model.focusedIndex.value = widget.index;
    }
  }

  void _onGridPointerMove(PointerMoveEvent event) {
    if (event.pointer != _gridPointer) return;
    _moveTo(event.localPosition);
  }

  void _onGridPointerUp(PointerEvent event) {
    if (event.pointer != _gridPointer) return;
    _gridPointer = null;
    final down = _gridDownPos;
    final at = _gridDownAt;
    _gridDownPos = null;
    _gridDownAt = null;
    if (down == null || at == null) return;
    final quick =
        DateTime.now().difference(at) <= _gridTapMaxDuration;
    final still = (event.localPosition - down).distance <= _gridTapSlop;
    if (quick && still && _model.focusedIndex.value != widget.index) {
      _gridLastTapUpAt = DateTime.now();
      _gridLastTapPos = event.localPosition;
    } else if (_model.focusedIndex.value != widget.index) {
      // Arrastou ou segurou: não arma dois toques para o próximo
      // encostar (era assim que um arrasto abria tela cheia).
      _gridLastTapUpAt = null;
      _gridLastTapPos = null;
    }
  }

  /// Clique do toque simples (no cursor, no modo mouse; onde
  /// tocou, no toque direto).
  void _clickAtTap(Offset pos) {
    if (_mouseMode) {
      _tapAtCursor(MouseButtons.left);
    } else {
      _moveTo(pos);
      _ffi?.inputModel.tap(MouseButtons.left);
    }
  }

  /// Dispara já o clique do toque pendente (build 32): usado quando
  /// o gesto seguinte prova que não era dois toques — toque longe,
  /// arrasto, segurar (clique direito) ou cancelamento. Sem isso o
  /// clique sairia atrasado, já com o cursor em outro lugar.
  void _flushPendingTap() {
    _singleTapTimer?.cancel();
    _singleTapTimer = null;
    final pos = _pendingTapPos;
    _pendingTapPos = null;
    _pendingTapAt = null;
    if (pos != null && mounted) _clickAtTap(pos);
  }

  /// Descarta o toque pendente sem clicar: dois toques (volta ao
  /// quad) e rolagem de dois dedos, como antes.
  void _discardPendingTap() {
    _singleTapTimer?.cancel();
    _singleTapTimer = null;
    _pendingTapPos = null;
    _pendingTapAt = null;
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length == 2) {
      _longPressTimer?.cancel();
      _discardPendingTap();
      if (_dragging) {
        _ffi?.inputModel.tapUp(MouseButtons.left);
        _dragging = false;
      }
      _scrollAccum = 0;
      return;
    }
    if (_pointers.length > 1) return;
    _downPos = event.localPosition;
    _downAt = DateTime.now();
    _dragging = false;
    _rightClicked = false;
    // Build 32: encostou de novo com clique pendente — segura a
    // decisão até soltar (dois toques), segurar (clique direito)
    // ou arrastar; o timer de 450 ms não dispara no meio do gesto.
    _singleTapTimer?.cancel();
    // Build 30: no modo mouse o cursor NÃO pula para o dedo ao
    // encostar (senão volta a selecionar onde tocou); no toque
    // direto, pula como antes.
    if (!_mouseMode) _moveTo(event.localPosition);
    _longPressTimer?.cancel();
    _longPressTimer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted || _dragging || _pointers.length != 1) return;
      // Toque anterior era clique de verdade: clica antes do
      // clique direito, na ordem em que ele tocou.
      _flushPendingTap();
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
      // Segurar e arrastar no modo mouse: vira seleção/arrasto com
      // o botão esquerdo apertado onde o cursor está.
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
      // Trackpad: arrastar só movimenta o cursor visível.
      // Segurar (clique direito) e depois arrastar vira seleção:
      // tratado abaixo quando _dragging liga pelo segurar+arrastar.
      // Arrastar para movimentar não é segundo toque: o clique
      // pendente sai já, com o cursor onde estava.
      if (_pendingTapPos != null &&
          (event.localPosition - down).distance > 24) {
        _flushPendingTap();
      }
      if (previous != null) {
        _moveCursorBy(event.localPosition - previous);
      }
      return;
    }
    if (!_dragging && (event.localPosition - down).distance > 10) {
      // Mexeu: vira arrasto. O clique pendente do toque anterior
      // sai antes do arrasto, na ordem em que ele tocou.
      _longPressTimer?.cancel();
      _flushPendingTap();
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
      // Build 32: dois toques voltam ao quad. Conta como dois
      // toques se o segundo encostou dentro da janela de 450 ms
      // depois de soltar o primeiro e perto dele (72 px); soltar
      // pode demorar um pouco sem perder o gesto. Se não vier o
      // segundo, o clique simples sai ao fim da janela.
      final pos = event.localPosition;
      final pendingPos = _pendingTapPos;
      final pendingAt = _pendingTapAt;
      final downAt = _downAt ?? DateTime.now();
      final isDoubleTap = pendingPos != null &&
          pendingAt != null &&
          downAt.difference(pendingAt) <= _doubleTapWindow &&
          (pos - pendingPos).distance <= _doubleTapSlop;
      if (isDoubleTap) {
        _discardPendingTap();
        _model.focusedIndex.value = null;
      } else {
        // Toque simples (ou longe/fora da janela): o pendente
        // anterior clica já e este espera a janela pelo segundo
        // toque antes de clicar.
        _flushPendingTap();
        _pendingTapPos = pos;
        _pendingTapAt = DateTime.now();
        _singleTapTimer = Timer(_doubleTapWindow, () {
          if (!mounted) return;
          _pendingTapPos = null;
          _pendingTapAt = null;
          _clickAtTap(pos);
        });
      }
    }
    _downPos = null;
    _downAt = null;
    _rightClicked = false;
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _pointers.remove(event.pointer);
    _longPressTimer?.cancel();
    if (_dragging) {
      _ffi?.inputModel.tapUp(MouseButtons.left);
      _dragging = false;
    }
    // Gesto interrompido pelo sistema: o toque já completado
    // clica; o interrompido não vira meio dois-toques depois.
    _flushPendingTap();
    _downPos = null;
    _downAt = null;
    _rightClicked = false;
  }

  // ------------------------------------------------------------------
  // Teclado da tela cheia (mesmo truque da grade)
  // ------------------------------------------------------------------

  /// Teclado pela barra de funções: se este quadrado não está em
  /// tela cheia, abre em tela cheia primeiro (teclado em quadrado
  /// pequeno não serve) e então mostra o teclado.
  void _toggleKeyboardFromBar() {
    if (!_focused) {
      _model.focusedIndex.value = widget.index;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_keyboardOpen) _toggleKeyboard();
      });
      return;
    }
    _toggleKeyboard();
  }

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

  // ------------------------------------------------------------------
  // Tela
  // ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final focused = _focused;
      final selected = _selected;
      return Container(
        decoration: BoxDecoration(
          // Build 29: fundo HUD, não preto — as faixas laterais do
          // contain justo viram moldura do painel.
          color: MyTheme.hudPanel,
          border: Border.all(
            color: focused
                ? const Color(0xFF8B5CF6) // violeta: tela cheia
                : selected
                    ? MyTheme.hudCyan
                    : MyTheme.hudBorderCyan,
            width: focused || selected ? 2.0 : 1.0,
          ),
          borderRadius: BorderRadius.circular(6),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Stack(
            children: [
              // Build 29: a imagem ocupa o quadrado inteiro; a
              // mini-barra flutua por cima (translúcida) em vez de
              // roubar ~40 px de altura de cada linha do quad —
              // em deitado isso era quase 1/3 da altura da tela.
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
      // Build 31: barra sólida (sem translucidez sobre a imagem:
      // véu na faixa de cima e mistura alfa a cada quadro).
      color: MyTheme.hudPanel,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Row(
        children: [
          if (focused)
            _miniBarButton(
              Icons.arrow_back,
              'Voltar ao quad',
              () => _model.focusedIndex.value = null,
            ),
          _buildStatusDot(),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _spec.label,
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
          ]
          else ...[
            _miniBarButton(
              Icons.swap_horiz,
              'Trocar tela',
              widget.onChangeSlot,
            ),
            _miniBarButton(
              Icons.fullscreen,
              'Tela cheia',
              () => _model.focusedIndex.value = widget.index,
            ),
          ],
          _miniBarButton(
            Icons.drive_folder_upload,
            'Transferir pasta/arquivo',
            () => showQuadCellTransferMenu(context, widget.index),
          ),
          _miniBarButton(
            Icons.close,
            'Esvaziar quadrado',
            () {
              // Esvaziar é fechar de verdade: não volta ao pool.
              MrSessionPool.close(_entry);
              _model.setSlot(widget.index, null);
            },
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
          if (_status.value == DvrCellStatus.needsPassword) {
            return _buildPasswordBody(_spec.label);
          }
          if (_status.value == DvrCellStatus.error) {
            final err = _cellError.value;
            return _buildStateBody(
              err == null ? 'Erro de conexão' : '${err.title}\n${err.text}',
              actionLabel: 'Tentar de novo',
              onAction: _retry,
            );
          }
          if (_status.value == DvrCellStatus.noProgress) {
            return _buildStateBody(
              'Não conectou',
              actionLabel: 'Tentar de novo',
              onAction: _retry,
            );
          }
          return Stack(
            fit: StackFit.expand,
            children: [
              _buildImage(focused),
              // Build 30: cursor do cliente sempre visível.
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
              // imagem (visual: sem véu sobre imagem viva — antes o
              // Obx do status não reconstruía quando o quadro
              // chegava pelo ChangeNotifier e o véu fosco ficava
              // por cima, parecendo seleção) e nunca bloqueando o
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
              // Build 28: progresso/erro da transferência dentro do
              // próprio quadrado, sem diálogo por cima do quad.
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: MrQuadTransferOverlay(cellIndex: widget.index),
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
    // Build 31: fronteira de repintura própria — o quadro novo da
    // imagem não repinta mini-barra/relógio/status, e vice-versa.
    final image = RepaintBoundary(
      child: AnimatedBuilder(
        animation: ffi.imageModel,
        builder: (context, _) => CustomPaint(
          painter: _QuadImagePainter(image: ffi.imageModel.image),
          size: Size.infinite,
          willChange: true,
        ),
      ),
    );
    if (focused) {
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: image,
      );
    }
    // No quad: um toque seleciona e move o mouse do cliente; dois
    // toques abrem em tela cheia. Não clica no cliente daqui.
    // Build 31: Listener bruto (ver _onGridPointerDown).
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _onGridPointerDown,
      onPointerMove: _onGridPointerMove,
      onPointerUp: _onGridPointerUp,
      onPointerCancel: _onGridPointerUp,
      child: image,
    );
  }

  Widget _buildConnectingOverlay() {
    // Só aparece sem imagem (ver _buildBody): fundo HUD sólido,
    // nenhum véu translúcido sobre imagem viva.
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
                _waitText.value ?? 'Conectando a ${_spec.label}…',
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
              // Alfa na própria imagem, sem camada de Opacity.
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
                    _spec.label,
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
                        style: const TextStyle(color: MyTheme.hudBg),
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

/// Desenha a imagem remota no quadrado.
///
/// Build 29 — decisão contain justo, não cover: com o quad forçado
/// deitado, cada quadrado fica ~2,2:1 e a tela do cliente é 16:9
/// (1,78:1). Cover preencheria cortando ~20% da altura (barra de
/// título e barra de tarefas somem — justo onde o técnico clica).
/// Contain mostra a tela inteira no maior tamanho sem deformar;
/// as faixas laterais são fundo HUD com moldura ciano, não preto
/// solto. O toque usa o MESMO retângulo (_fitRect, math.min), então
/// o ponto tocado é o ponto clicado, inclusive nas bordas.
class _QuadImagePainter extends CustomPainter {
  final ui.Image? image;

  _QuadImagePainter({required this.image});

  @override
  void paint(Canvas canvas, Size size) {
    final img = image;
    if (img == null || size.isEmpty) return;
    final scale = math.min(size.width / img.width, size.height / img.height);
    final w = img.width * scale;
    final h = img.height * scale;
    final dst = Rect.fromLTWH((size.width - w) / 2, (size.height - h) / 2, w, h);
    final src = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
    canvas.drawImageRect(
      img,
      src,
      dst,
      // Build 31: reduzir (1920 -> quadrado) com medium (mipmaps)
      // é nítido e muito mais leve que high (bicúbico a cada quadro,
      // em 4 quadrados ao mesmo tempo = pesado e fosco). Ampliar
      // mantém high.
      Paint()
        ..filterQuality =
            scale < 1 ? FilterQuality.medium : FilterQuality.high,
    );
    // Moldura HUD em volta da imagem enquadrada.
    canvas.drawRRect(
      RRect.fromRectAndRadius(dst.deflate(0.75), const Radius.circular(4)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = MyTheme.hudCyan.withOpacity(0.85),
    );
  }

  @override
  bool shouldRepaint(_QuadImagePainter oldDelegate) =>
      oldDelegate.image != image;
}
