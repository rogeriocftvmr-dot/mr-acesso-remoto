// Caminho no repositório: flutter/lib/mobile/widgets/dvr_mobile_cell.dart
// Painel DVR do MR Acesso Remoto — grade no celular (build 21;
// contain justo sem corte nas bordas e dois toques robustos na
// build 32; abrir grande instantâneo, sem tela preta, e tela
// cheia limpa sem mini-barra na build 33; leveza na build 34:
// clone do último quadro com respiro de 300 ms, modo de
// desempenho por foco/visibilidade, quadro escondido estático e
// filtro leve na grade).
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
/// cheia (um toque só, no encostar — mantido na build 32). Na tela
/// cheia o toque controla: tocar clica onde tocou, arrastar
/// move/arrasta, segurar é clique direito, dois dedos rolam a página
/// e dois toques voltam à grade. Para o clique simples não disparar
/// antes do segundo toque ele espera a janela de dois toques
/// (450 ms na build 32 — era 250 ms e o segundo toque dele não
/// entrava); voltar pelo botão de grade da barra de baixo
/// continua imediato. Build 33: tela cheia limpa, sem mini-barra.
/// Zoom de pinça e modos de mouse ficam na "Sessão completa".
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
  final VoidCallback toggleFollowScreen;
  final bool Function() isFollowScreen;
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
    required this.toggleFollowScreen,
    required this.isFollowScreen,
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

  /// Build 33: último quadro conhecido, clonado (mesmo mecanismo
  /// do quad). O modelo de imagem descarta o quadro anterior a
  /// cada quadro novo e pode ficar nulo na troca grade <-> tela
  /// cheia; sem este clone a tela grande nascia preta esperando o
  /// próximo quadro. Com ele, abrir pinta NA HORA a imagem que
  /// estava no quadro e o ao vivo assume por cima. "Conectando"
  /// só se nunca houve imagem neste quadro.
  ui.Image? _lastFrame;
  ui.Image? _lastFrameSource;

  /// Build 37: já houve imagem alguma vez. Depois disso NUNCA
  /// mais overlay "Conectando" — voltar ao quad pinta o último
  /// quadro e a sessão viva no pool assume, sem reconectar.
  bool _everHadImage = false;

  /// Build 34: respiro do clone (igual ao quad). Clonar a cada
  /// quadro em cada quadro da grade era custo puro: o clone só
  /// serve de reserva para abrir/voltar sem preto. No listener
  /// ele renova no máximo a cada 300 ms; abrir, voltar e trocar
  /// o foco forçam a captura na hora (force). Se o fluxo parar
  /// logo depois de um clone pulado, a reserva fica no máximo
  /// 300 ms atrás do ao vivo, que segue pintado por cima.
  static const Duration _cloneThrottle = Duration(milliseconds: 300);
  DateTime? _lastCloneAt;
  void Function()? _frameListener;
  ImageModel? _frameModel;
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
  // Build 42: segurar-e-arrastar so arma se o dedo ficar
  // PARADO 650 ms (build 43; 350 armava na pausa natural dele) antes de mexer (timer). Arrastar direto,
  // mesmo devagar ou pausando no meio, NUNCA aperta botao:
  // a regra antiga (tempo desde encostar >= 350 ms com o
  // dedo ja mexido) apertava o esquerdo em todo arrasto com
  // mais de 350 ms e selecionava icones/texto sozinho.
  Timer? _holdArmTimer;
  bool _holdArmed = false;
  bool _doubleConsumed = false;
  Offset? _downPos;
  DateTime? _downAt;
  bool _dragging = false;
  // Build 38: dedo mexeu alem da folga = arrasto de cursor,
  // nunca clique ao soltar (correcao do Rogério em 21/12:
  // "eu solto, ai ele abre tipo para copiar", "tá acionando
  // sozinho"). Sem esta marca, o modo mouse arrastava o
  // cursor e o soltar caia no clique esquerdo; e o timer
  // de segurar (500 ms) nao era cancelado no arrasto do
  // trackpad, entao pausar com o dedo abria o menu do
  // clique direito sozinho.
  bool _moved = false;
  static const double _tapSlop = 24;
  static const Duration _tapMaxDuration =
      Duration(milliseconds: 500);
  static const Duration _rightClickHold =
      Duration(milliseconds: 1000);

  /// Build 32: dois toques robustos na tela cheia. Janela de
  /// 450 ms entre soltar o primeiro toque e encostar o segundo
  /// (era 250 ms soltar->soltar, curto demais para o ritmo dele) e
  /// tolerância de 72 px entre os dois toques. O preço é o clique
  /// simples esperar esses 450 ms antes de clicar no cliente —
  /// sem a espera, o primeiro clique dispararia e dois toques
  /// nunca voltariam à grade. Toque longe do anterior não espera:
  /// o anterior clica na hora e o novo vira o pendente.
  static const double _doubleTapSlop = 72;
  Offset? _pendingTapPos;
  DateTime? _pendingTapAt;
  bool _rightClicked = false;
  // Build 47 (video dele 27/12: selecionar nao funciona, botao
  // direito nao abre o menu de copiar): segurar parado ARMA o
  // direito, mas ele so sai ao SOLTAR parado. Se arrastar depois
  // de segurar (mesmo passando de 1 s), o direito cancela e vira
  // selecionar/arrastar pasta com o esquerdo apertado. Antes o
  // direito disparava em 1000 ms e travava o arrasto (_rightClicked
  // bloqueava o move): quem segurava um pouco mais nunca selecionava.
  bool _rightArmed = false;
  // Build 47: fila de botoes. O clique do nucleo vai SEM posicao
  // (sendMouse so manda botao): a posicao e a do ultimo movimento
  // que CHEGOU. Movimento e clique sem esperar um ao outro faziam
  // o botao cair fora da setinha visivel. Agora toda acao de botao
  // entra na fila: espera o movimento exato, depois aperta/solta,
  // na ordem, sem atropelo entre apertar, arrastar e soltar.
  Future<void> _buttonChain = Future<void>.value();
  bool _pressPending = false;
  void _enqueueButton(Future<void> Function() op) {
    _buttonChain = _buttonChain.then((_) => op());
  }
  double _scrollAccum = 0;
  // Build 40 (pedido dele 23/12, igual AnyDesk/TeamViewer):
  // pinca aproxima, tela acompanha o mouse ou fica fixa.
  double _zoom = 1;
  Offset _pan = Offset.zero;
  bool _followScreen = true;
  double? _pinchStartDist;
  double _pinchStartZoom = 1;
  Offset? _twoFingerFocal;
  int _twoFingerMode = 0; // 0 decidindo, 1 pinca, 2 rolagem

  DvrModel get _model => widget.model;
  DvrClient get _client => widget.client;
  bool get _focused => _model.focusedCellId.value == _client.id;

  /// Build 34: outro cliente está em tela cheia e este quadro está
  /// escondido atrás dela (Offstage na página). Escondido não
  /// reconstrói a cada quadro nem desenha cursor: pinta o último
  /// quadro parado e a sessão decodifica devagar (setPerfMode).
  bool get _hidden {
    final focusedId = _model.focusedCellId.value;
    return focusedId != null && focusedId != _client.id;
  }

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
        toggleFollowScreen: () { if (mounted) setState(() => _followScreen = !_followScreen); },
        isFollowScreen: () => _followScreen,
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
    // Build 33: nada síncrono no meio da troca de lugar da célula
    // (grade <-> tela cheia, mesma GlobalKey). Antes revive()/
    // refresh/áudio/qualidade rodavam dentro da notificação do
    // focusedCellId, antes de a página remontar o quadro grande —
    // e a tela cheia ficava preta, sem mini-barra nem
    // "Conectando". Agora a célula pinta primeiro, com o último
    // quadro clonado, e a política roda no fim do quadro lendo o
    // estado final.
    _focusedWorker = ever<String?>(_model.focusedCellId, (id) {
      // Build 34: troca de foco força o clone (sem o respiro de
      // 300 ms) em TODOS os quadros: quem abre, quem volta e quem
      // fica escondido guardam o quadro exato deste instante.
      _captureLastFrame(force: true);
      if (id != _client.id && _keyboardOpen) _closeKeyboard();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _applyFocusPolicy();
      });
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
    _holdArmTimer?.cancel();
    _gridHoldTimer?.cancel();
    _gridRightTimer?.cancel();
    _cursorRemotePos.dispose();
    _focusedWorker?.dispose();
    _detachFrameListener();
    _lastFrame?.dispose();
    _lastFrame = null;
    _lastFrameSource = null;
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
    _attachFrameListener(entry);
    // Build 34: modo de desempenho ao montar/adotar (focado,
    // grade ou escondido, conforme o estado atual do painel) — a
    // sessão pode vir aquecida do pool em outro ritmo.
    _applyPerfMode();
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
    _detachFrameListener();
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

  /// Build 33: guarda o clone do quadro atual. Build 34: no
  /// listener (quadro novo) só renova a cada 300 ms; com [force]
  /// captura na hora — abrir grande, voltar à grade, trocar o
  /// foco e montar. Quadro nulo ou já descartado nunca apaga o
  /// clone bom.
  void _captureLastFrame({bool force = false}) {
    final image = _ffi?.imageModel.image;
    if (image != null) _everHadImage = true;
    if (image == null || identical(image, _lastFrameSource)) return;
    final now = DateTime.now();
    final lastCloneAt = _lastCloneAt;
    if (!force &&
        lastCloneAt != null &&
        now.difference(lastCloneAt) < _cloneThrottle) {
      return;
    }
    try {
      final clone = image.clone();
      final old = _lastFrame;
      _lastFrame = clone;
      _lastFrameSource = image;
      // Só marca o respiro depois de clonar: se o clone falhar, o
      // próximo quadro tenta de novo sem esperar 300 ms.
      _lastCloneAt = now;
      // Dispose do clone velho só depois da pintura: o pintor pode
      // estar com ele na mão neste quadro.
      if (old != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      }
    } catch (e) {
      debugPrint('MR DVR: clone do último quadro falhou: $e');
    }
  }

  void _attachFrameListener(MrWarmSession entry) {
    _detachFrameListener();
    final ffi = entry.ffi;
    if (ffi == null) return;
    // Build 34: listener com respiro de 300 ms (ver _cloneThrottle).
    _frameListener = () => _captureLastFrame();
    _frameModel = ffi.imageModel;
    _frameModel!.addListener(_frameListener!);
    // Ao montar/adotar, captura forçada: a reserva já nasce com a
    // imagem que a sessão aquecida tinha.
    _captureLastFrame(force: true);
  }

  void _detachFrameListener() {
    final listener = _frameListener;
    _frameListener = null;
    // Remove do modelo certo mesmo se a sessão já trocou/saiu.
    if (listener != null) _frameModel?.removeListener(listener);
    _frameModel = null;
  }

  /// Build 33: abre grande reusando sessão e imagem do quadro —
  /// sem reconectar, sem refresh, sem esperar quadro novo. Clone
  /// capturado ANTES de mudar o foco.
  void _openFullscreen() {
    _captureLastFrame(force: true);
    // Build 35: ritmo cheio já no toque, ANTES de mudar o foco.
    // Antes o setPerfMode(focused) só rodava no post-frame da
    // política de foco: a tela grande nascia ainda no ritmo da
    // grade/escondida e, com a área de trabalho parada, nenhum
    // quadro novo chegava para repintar o lugar novo.
    _entry?.setPerfMode(focused: true, visible: true);
    _model.focusedCellId.value = _client.id;
  }

  /// Build 37: voltar à grade é SÓ pelo botão voltar do
  /// aparelho ou pelo botão de grade da barra (página). Dois
  /// toques na tela grande NÃO voltam — abre grande e fica.
  void _closeFullscreen() {
    _captureLastFrame(force: true);
    _entry?.setPerfMode(focused: false, visible: true);
    _model.focusedCellId.value = null;
  }

  /// Build 34: ritmo de decodificação conforme o lugar do quadro
  /// (contrato com o pool): em tela cheia, sem freio; na grade
  /// visível, respiro curto; escondido atrás da tela cheia de
  /// outro cliente, respiro longo. Chamado ao montar/adotar e na
  /// política de foco (fim do quadro, estado final). Nunca
  /// derruba a pintura: erro aqui só registra.
  void _applyPerfMode() {
    final entry = _entry;
    if (entry == null) return;
    try {
      if (_focused) {
        entry.setPerfMode(focused: true, visible: true);
      } else if (_hidden) {
        entry.setPerfMode(focused: false, visible: false);
      } else {
        entry.setPerfMode(focused: false, visible: true);
      }
    } catch (e) {
      debugPrint('MR DVR: modo de desempenho falhou: $e');
    }
  }

  /// Política de foco só depois de pintar no lugar novo (build 33).
  /// Tela ao vivo na grade NÃO recebe revive/refresh ao abrir —
  /// pedir quadro completo à toa segurava/apagava a imagem.
  /// Revive só com quadro velho de verdade. Fora de foco nunca
  /// pede qualidade baixa (build 31: QoS global do host).
  void _applyFocusPolicy() {
    final entry = _entry;
    if (entry == null || !mounted) return;
    // Build 34: o ritmo vale mesmo se a sessão ainda não tem FFI
    // (conectando); por isso antes do corte por ffi nulo.
    _applyPerfMode();
    final ffi = _ffi;
    if (ffi == null) return;
    try {
      if (_focused) {
        ffi.inputModel.enterOrLeave(true);
        entry.unmuteAudio();
        entry.setQuality(kRemoteImageQualityBalanced);
        // Build 35: quadro completo SEMPRE ao abrir grande.
        // O clone cobre o instante da abertura; o refresh garante
        // quadro novo pintando no tamanho grande mesmo com a área
        // de trabalho parada (antes, quadro "recente" da grade
        // dispensava o revive e a tela grande ficava preta sem
        // nenhum quadro novo para repintar).
        entry.requestRefresh();
      } else {
        entry.muteAudio();
        // Build 49: voltando para a grade (ninguem em tela
        // cheia), quadro completo novo em TODOS os quadrados.
        // Quem ficou escondido atras da tela cheia/teclado
        // decodificava devagar e podia voltar preto (monitor 3)
        // sem quadro novo para repintar no tamanho da grade.
        if (!_hidden) entry.requestRefresh();
      }
    } catch (e) {
      debugPrint('MR DVR: política de foco falhou: $e');
    }
  }

  void _applyCellPolicy() {
    final entry = _entry;
    if (entry == null) return;
    // Build 31: só o foco pede qualidade; na grade só cala o
    // áudio. Qualidade baixa de quadro vizinho envenenava o QoS
    // global do host e congelava as telas (ver pool).
    if (_focused) {
      entry.setQuality(kRemoteImageQualityBalanced);
      // Build 33: revive só se o quadro já nasceu velho.
      final last = _ffi?.imageModel.lastFrameAt ?? _firstImageAt;
      if (last == null ||
          DateTime.now().difference(last) >
              const Duration(milliseconds: 1500)) {
        entry.revive();
      }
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
    // Build 36 — pedido do Rogério em 21/12: na grade, imagem
    // enquadrada sem esticar dentro do quadrado perfeito
    // (contain, math.min; faixas são fundo HUD). Aberto grande,
    // a tela do cliente preenche o celular de ponta a ponta,
    // sem faixa preta (cover, math.max, corte mínimo centrado,
    // sem distorcer). Desenho, toque e cursor usam ESTE mesmo
    // retângulo — no cover ele passa das bordas da caixa e o
    // deslocamento do corte entra na conta, então o ponto
    // tocado continua sendo o ponto clicado.
    // Build 37: cover SEMPRE (grade e tela grande) — a imagem
    // preenche o quadrado grande de ponta a ponta, sem faixa
    // preta dentro dele, corte mínimo centrado, sem distorcer.
    // Build 44 (teste dele 25/12): cover CORTAVA topo e base —
    // nao via barra de endereco/data e o mouse nao chegava na
    // pasta do topo. Volta o contain justo (math.min), igual ao
    // enquadramento aprovado no notebook: tela inteira visivel,
    // maior tamanho sem deformar, faixas sao fundo HUD. Zoom da
    // pinca multiplica este contain; afastar ate 1 volta
    // enquadrado, sem corte nenhum.
    final scale = math.min(box.width / remote.width, box.height / remote.height) *
        _zoom;
    final w = remote.width * scale;
    final h = remote.height * scale;
    return Rect.fromLTWH(
        (box.width - w) / 2 + _pan.dx, (box.height - h) / 2 + _pan.dy, w, h);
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

  /// Build 43: cursor deslocado do dedo (acima/esquerda, num
  /// canto visivel), nunca embaixo do dedo. Arrastar move o
  /// cursor deslocado mantendo a distancia; toque/dois toques
  /// clicam no cursor visivel, onde ele esta vendo o mouse.
  Offset _cursorLocalFor(Offset finger) =>
      MrCursorPrefs.cursorLocalFor(finger, _bodySize);
  void _moveCursorToFinger(Offset finger) =>
      _moveTo(_cursorLocalFor(finger));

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
    // Build 39: cursor mais rapido, aceleracao pela velocidade
    // do dedo, sem timer/throttle — cada movimento manda na hora.
    final speed = deltaLocal.distance;
    // Build 47: com o esquerdo APERTADO (selecionando caixa ou
    // arrastando pasta) o ganho e 1:1 exato, igual mouse de
    // verdade; o ganho 2,4 fazia a caixa/pasta passar do ponto.
    // Sem botao, segue rapido para atravessar a tela (build 39).
    final gain = _dragging
        ? 1.0
        : 2.4 + (speed > 18 ? 1.2 : (speed > 8 ? 0.6 : 0.0));
    final next = Offset(
      (current.dx + deltaLocal.dx / fit.width * remoteW * gain)
          .clamp(originX, originX + remoteW - 1),
      (current.dy + deltaLocal.dy / fit.height * remoteH * gain)
          .clamp(originY, originY + remoteH - 1),
    );
    _cursorRemotePos.value = next;
    ffi.inputModel.moveMouse(next.dx, next.dy);
    _followCursor(next, fit, originX, originY, remoteW, remoteH);
  }

  /// Build 47: posicao exata da setinha visivel (a que ele ve).
  Offset? _exactCursorPos() {
    final pos = _cursorRemotePos.value;
    if (pos != null) return pos;
    final off = _ffi?.cursorModel.offset;
    if (off != null && off.dx > -9000 && off.dy > -9000) return off;
    return null;
  }

  /// Build 47: botao EXATO na setinha. Espera o movimento ate a
  /// ponta chegar e so depois aperta e solta, tudo na fila.
  /// [finger] so no toque direto (clica onde tocou, deslocado).
  void _tapExact(MouseButtons button, {Offset? finger, int times = 1}) {
    final ffi = _ffi;
    if (ffi == null) return;
    if (finger != null && !_mouseMode) _moveCursorToFinger(finger);
    final pos = _exactCursorPos();
    _enqueueButton(() async {
      if (pos != null) await ffi.inputModel.moveMouse(pos.dx, pos.dy);
      for (var i = 0; i < times; i++) {
        await ffi.inputModel.tap(button);
      }
    });
  }

  void _tapAtCursor(MouseButtons button) => _tapExact(button);

  /// Build 47: apertar o esquerdo exato no inicio da selecao/
  /// arrasto da pasta. Enquanto o apertar nao sai, o cursor fica
  /// congelado no ponto inicial (o move nao anda), para a caixa
  /// nascer onde a setinha esta e nao alguns pixels depois.
  void _pressLeftExact(Offset down, {bool atCursor = false}) {
    final ffi = _ffi;
    if (ffi == null) return;
    if (!_mouseMode && !atCursor) _moveCursorToFinger(down);
    final pos = _exactCursorPos();
    _pressPending = true;
    _enqueueButton(() async {
      if (pos != null) await ffi.inputModel.moveMouse(pos.dx, pos.dy);
      await ffi.inputModel.tapDown(MouseButtons.left);
      _pressPending = false;
    });
  }

  /// Build 47: soltar exato no ponto final, depois do apertar
  /// na fila (soltar rapido nao passa na frente do apertar).
  void _releaseLeftExact() {
    final ffi = _ffi;
    if (ffi == null) return;
    final pos = _exactCursorPos();
    _enqueueButton(() async {
      if (pos != null) await ffi.inputModel.moveMouse(pos.dx, pos.dy);
      await ffi.inputModel.tapUp(MouseButtons.left);
    });
  }

  /// Teclado pela barra: abre em tela cheia primeiro, se preciso.
  void _toggleKeyboardFromBar() {
    if (!_focused) {
      _openFullscreen();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_keyboardOpen) _toggleKeyboard();
      });
      return;
    }
    _toggleKeyboard();
  }


  /// Build 44: pan nunca mostra vazio alem da tela do cliente.
  /// No contain enquadrado (zoom 1) a imagem cabe inteira e o
  /// pan e zero; ampliado, para nas bordas da imagem.
  Offset _clampPan(Offset pan) {
    final remote = _remoteSize();
    if (remote == null || _bodySize.isEmpty) return Offset.zero;
    final fit = _fitRectSize(_bodySize, remote);
    if (fit == null) return Offset.zero;
    // Build 46 (video dele no quad tela grande: "ate foi mais
    // embaixo mas tinha que descer so um pouquinho mais"):
    // margem extra de 64 px no passeio da tela grande, para a
    // base completa subir acima da barra flutuante/dedo. Na
    // grade (nao focado) nada muda: grade aprovada intocada.
    final margin = _focused ? 64.0 : 0.0;
    final maxDx = ((fit.width - _bodySize.width) / 2).clamp(0.0, double.infinity) +
        (fit.width > _bodySize.width ? margin : 0.0);
    final maxDy = ((fit.height - _bodySize.height) / 2).clamp(0.0, double.infinity) +
        (fit.height > _bodySize.height ? margin : 0.0);
    return Offset(pan.dx.clamp(-maxDx, maxDx).toDouble(),
        pan.dy.clamp(-maxDy, maxDy).toDouble());
  }

  /// Build 40: tela acompanha o mouse (opcao ligada) — cursor
  /// chegando na borda desce/sobe a imagem junto, para alcancar
  /// o que esta cortado embaixo/em cima e navegar no zoom.
  /// Desligada, a tela fica fixa e so o mouse anda.
  void _followCursor(Offset remotePos, Rect fit, double originX,
      double originY, double remoteW, double remoteH) {
    if (!_followScreen || _bodySize.isEmpty) return;
    final local = Offset(
      fit.left + (remotePos.dx - originX) / remoteW * fit.width,
      fit.top + (remotePos.dy - originY) / remoteH * fit.height,
    );
    const edge = 36.0;
    var dx = 0.0, dy = 0.0;
    if (local.dx < edge) dx = edge - local.dx;
    if (local.dx > _bodySize.width - edge) {
      dx = (_bodySize.width - edge) - local.dx;
    }
    if (local.dy < edge) dy = edge - local.dy;
    if (local.dy > _bodySize.height - edge) {
      dy = (_bodySize.height - edge) - local.dy;
    }
    if (dx == 0 && dy == 0) return;
    // Pan limitado ao excesso da imagem (cover/zoom): nunca
    // mostra vazio alem da tela do cliente.
    // Build 46: mesma margem extra do _clampPan, para a tela
    // acompanhar o mouse ate a base completa na tela grande.
    final margin = _focused ? 64.0 : 0.0;
    final maxDx = math.max(0.0, (fit.width - _bodySize.width) / 2) +
        (fit.width > _bodySize.width ? margin : 0.0);
    final maxDy = math.max(0.0, (fit.height - _bodySize.height) / 2) +
        (fit.height > _bodySize.height ? margin : 0.0);
    final next = Offset(
      (_pan.dx + dx).clamp(-maxDx, maxDx).toDouble(),
      (_pan.dy + dy).clamp(-maxDy, maxDy).toDouble(),
    );
    if (next != _pan && mounted) setState(() => _pan = next);
  }

  /// Build 40: clique duplo de verdade — dois cliques colados
  /// no mesmo ponto do cursor, sem depender da velocidade do
  /// dedo dele (antes cada clique saia ao soltar o toque e o
  /// intervalo passava da janela do Windows: pasta nao abria).
  // Build 42: clique e clique duplo sao ONDE O DEDO TOCOU,
  // nos dois modos. Antes, no modo mouse, clicava onde o cursor
  // estava: dois toques em cima da pasta clicavam em outro
  // lugar e a pasta nao abria. Arrastar continua movendo o
  // cursor sem clicar; tocar clica na pasta tocada.
  void _doubleClickAtTap(Offset pos) {
    // Build 45 (video dele 27/12): no modo mouse o cursor
    // CONTINUA onde esta e o clique sai nele; so no toque
    // direto o clique vai para onde o dedo tocou.
    // Build 47: os dois cliques colados e exatos na setinha.
    _tapExact(MouseButtons.left, finger: pos, times: 2);
  }

  /// Clique do toque simples (no cursor, no modo mouse; onde
  /// tocou, no toque direto).
  void _clickAtTap(Offset pos) =>
      _tapExact(MouseButtons.left, finger: pos);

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

  /// Descarta o toque pendente sem clicar: dois toques (volta à
  /// grade) e rolagem de dois dedos, como antes.
  void _discardPendingTap() {
    _singleTapTimer?.cancel();
    _singleTapTimer = null;
    _pendingTapPos = null;
    _pendingTapAt = null;
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length == 2) {
      _moved = true;
      _longPressTimer?.cancel();
      _holdArmTimer?.cancel();
      _holdArmed = false;
      _rightArmed = false;
      _discardPendingTap();
      if (_dragging) {
        _releaseLeftExact();
        _dragging = false;
      }
      _scrollAccum = 0;
      final pts = _pointers.values.toList();
      _pinchStartDist = (pts[0] - pts[1]).distance;
      _pinchStartZoom = _zoom;
      _twoFingerFocal = (pts[0] + pts[1]) / 2;
      _twoFingerMode = 0;
      return;
    }
    if (_pointers.length > 1) return;
    _downPos = event.localPosition;
    _downAt = DateTime.now();
    _dragging = false;
    _moved = false;
    _rightClicked = false;
    _rightArmed = false;
    _holdArmed = false;
    _doubleConsumed = false;
    _singleTapTimer?.cancel();
    // Build 42: segundo toque encostando perto e logo depois do
    // primeiro = segundo clique NA HORA, no ponto tocado. Os
    // dois cliques ficam colados no mesmo lugar (janela do
    // Windows) e a pasta abre, sem depender da velocidade de
    // soltar o dedo nem de onde o cursor estava antes. O
    // primeiro clique ja saiu ao soltar o primeiro toque.
    final lastPos = _pendingTapPos;
    final lastAt = _pendingTapAt;
    if (lastPos != null &&
        lastAt != null &&
        DateTime.now().difference(lastAt) <=
            const Duration(milliseconds: 700) &&
        (event.localPosition - lastPos).distance <= _doubleTapSlop) {
      _discardPendingTap();
      _doubleConsumed = true;
      _clickAtTap(event.localPosition);
      return;
    }
    _discardPendingTap();
    // Build 45: encostar o dedo NAO pula o mouse para o dedo
    // no modo mouse ("o mouse esta aqui, ele continua la e eu
    // so vou movimentar ele"). So o toque direto posiciona.
    if (!_mouseMode) _moveCursorToFinger(event.localPosition);
    // Build 42: segurar-e-arrastar (selecionar) so arma com o
    // dedo PARADO 650 ms (build 43; 350 armava na pausa natural dele). Mexeu antes disso = arrastar direto,
    // que so move o mouse e nunca aperta botao (regra da 38).
    _holdArmTimer?.cancel();
    _holdArmTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted && !_moved && !_dragging && _pointers.length == 1) {
        _holdArmed = true;
      }
    });
    _longPressTimer?.cancel();
    _longPressTimer = Timer(_rightClickHold, () {
      if (!mounted || _moved || _dragging || _pointers.length != 1) {
        return;
      }
      // Build 47: so ARMA o direito. Soltar parado = direito
      // exato na setinha (abre o menu de copiar). Arrastar =
      // cancela o direito e seleciona/arrasta (ver move).
      _rightArmed = true;
    });
  }

  void _onPointerMove(PointerMoveEvent event) {
    final previous = _pointers[event.pointer];
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length == 2 && previous != null) {
      // Build 40: dois dedos — afastar/juntar = pinca (zoom);
      // deslizar juntos para cima/baixo = rolagem (roda do
      // mouse). A decisao sai do primeiro movimento claro.
      final pts = _pointers.values.toList();
      final dist = (pts[0] - pts[1]).distance;
      final focal = (pts[0] + pts[1]) / 2;
      final startDist = _pinchStartDist ?? dist;
      final lastFocal = _twoFingerFocal ?? focal;
      if (_twoFingerMode == 0) {
        if ((dist - startDist).abs() > 14) {
          _twoFingerMode = 1;
        } else if ((focal - lastFocal).distance > 10) {
          _twoFingerMode = 2;
        }
      }
      // Build 44: comecou deslizando (rolagem) e depois juntou/
      // afastou os dedos de verdade = pinca. Antes o modo travava
      // em rolagem e o zoom nao saia ("zoom nao tira"). Rebaseia
      // distancia/zoom no ponto atual para nao dar salto.
      if (_twoFingerMode == 2 && (dist - startDist).abs() > 24) {
        _twoFingerMode = 1;
        _pinchStartDist = dist;
        _pinchStartZoom = _zoom;
      }
      if (_twoFingerMode == 1 && startDist > 0) {
        final z = (_pinchStartZoom * dist / startDist).clamp(1.0, 3.5).toDouble();
        if (mounted) {
          setState(() {
            // Ancora no ponto entre os dedos: o que esta sob a
            // pinca fica sob a pinca, aproximando e afastando.
            if (_zoom > 0 && z != _zoom && !_bodySize.isEmpty) {
              final center = Offset(_bodySize.width / 2, _bodySize.height / 2);
              final cOld = center + _pan;
              final cNew = focal - (focal - cOld) * (z / _zoom);
              _pan = cNew - center;
            }
            _zoom = z;
            if (_zoom <= 1.01) { _zoom = 1; _pan = Offset.zero; }
            _pan = _clampPan(_pan);
          });
        }
      } else if (_twoFingerMode == 2 && _zoom > 1.01) {
        // Build 45 ("da o zoom, mas nao sobe, nao desce...
        // poder arrastar ele pra la e pra outro, nao vai"):
        // ampliado, dois dedos deslizando PASSEIAM a imagem
        // para cima/baixo/lados ate as bordas (barra de
        // tarefas incluida). Sem zoom, segue a rolagem.
        if (mounted) {
          setState(() => _pan = _clampPan(_pan + (focal - lastFocal)));
        }
      } else if (_twoFingerMode == 2) {
        _scrollAccum += focal.dy - lastFocal.dy;
        while (_scrollAccum.abs() >= 16) {
          final step = _scrollAccum > 0 ? 1 : -1;
          _ffi?.inputModel.scroll(step);
          _scrollAccum -= step * 16;
        }
      }
      _twoFingerFocal = focal;
      return;
    }
    if (_pointers.length != 1) return;
    final down = _downPos;
    if (down == null) return;
    // Build 38/42: mexeu alem da folga = arrasto. Cancela o
    // clique direito e, se ainda nao armou o segurar, cancela
    // o armar: arrastar direto NUNCA aperta botao nem
    // seleciona, dure o tempo que durar.
    if (!_moved && (event.localPosition - down).distance > _tapSlop) {
      _moved = true;
      _longPressTimer?.cancel();
      if (!_holdArmed) _holdArmTimer?.cancel();
      // Build 47: arrastou depois de segurar = selecionar, nao
      // direito, mesmo se ja passou de 1 s segurando.
      _rightArmed = false;
    }
    if (_doubleConsumed) return;
    // Build 42: so seleciona/arrasta com botao apertado quem
    // segurou o dedo parado 650 ms ANTES de mexer (_holdArmed).
    // Build 47: apertar exato na setinha, na fila, cursor
    // congelado ate o apertar sair.
    if (!_dragging && _moved && _holdArmed) {
      _longPressTimer?.cancel();
      _dragging = true;
      _pressLeftExact(down);
      return;
    }
    if (_pressPending) return;
    // Build 47: dentro da folga do toque o mouse NAO deriva no
    // modo mouse (a deriva tirava o clique/selecao da setinha).
    if (_mouseMode && !_moved && !_dragging) return;
    // Build 45: modo mouse = trackpad de verdade. Arrastar
    // anda o cursor PELO DESLOCAMENTO do dedo a partir de
    // onde ele ja estava (_moveCursorBy existia desde a 39
    // mas nunca era chamado: o modo so trocava o rotulo e o
    // cursor pulava para o dedo). Com isso a tela acompanha
    // o mouse na borda (_followCursor) e da para passear no
    // zoom ate embaixo. Toque direto segue absoluto 1:1
    // deslocado do dedo (build 43), sem selecionar.
    if (_mouseMode) {
      if (previous != null) {
        _moveCursorBy(event.localPosition - previous);
      }
    } else {
      _moveCursorToFinger(event.localPosition);
    }
  }

  void _onPointerUp(PointerEvent event) {
    final wasSingle = _pointers.length == 1;
    _pointers.remove(event.pointer);
    _longPressTimer?.cancel();
    _holdArmTimer?.cancel();
    if (!wasSingle) return;
    final down = _downPos;
    final at = _downAt;
    final still = down != null &&
        (event.localPosition - down).distance <= _tapSlop;
    final quick = at != null &&
        DateTime.now().difference(at) <= _tapMaxDuration;
    if (_dragging) {
      _releaseLeftExact();
    } else if (_rightArmed && still && !_doubleConsumed) {
      // Build 47: segurou parado e soltou = botao direito exato
      // na setinha, abre o menu (copiar) onde ele esta vendo.
      _tapExact(MouseButtons.right, finger: down);
    } else if (!_moved && still && quick && !_rightClicked &&
        !_doubleConsumed) {
      // Build 42: toque curto clica NA HORA, onde tocou, e
      // guarda o toque: se o segundo encostar perto em ate
      // 700 ms, o segundo clique sai no encostar (ver
      // _onPointerDown) e vira clique duplo colado que abre a
      // pasta. Sem segundo toque, foi clique simples sem espera.
      _clickAtTap(event.localPosition);
      _pendingTapPos = event.localPosition;
      _pendingTapAt = DateTime.now();
    }
    _dragging = false;
    _moved = false;
    _holdArmed = false;
    _rightArmed = false;
    _doubleConsumed = false;
    _downPos = null;
    _downAt = null;
    _rightClicked = false;
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _pointers.remove(event.pointer);
    _longPressTimer?.cancel();
    _holdArmTimer?.cancel();
    _holdArmed = false;
    _rightArmed = false;
    _doubleConsumed = false;
    if (_dragging) {
      _releaseLeftExact();
      _dragging = false;
    }
    // Build 38: gesto interrompido nao clica nada.
    _discardPendingTap();
    _moved = false;
    _downPos = null;
    _downAt = null;
    _rightClicked = false;
  }

  // Grade (build 37): toque simples seleciona; segundo toque
  // rápido e perto abre grande.
  // Build 48 (mesma regra do quad, video dele 28/12): grade do
  // DVR tambem era absoluta — encostar/arrastar pulava o
  // cursor para o dedo. Agora encostar nao move, arrastar
  // anda relativo de onde a setinha esta, segurar parado e
  // arrastar seleciona/arrasta com ganho 1:1, segurar parado
  // e soltar = direito exato na setinha (menu de copiar).
  DateTime? _gridLastTapUpAt;
  Offset? _gridLastTapPos;
  Offset? _gridDownPos;
  DateTime? _gridDownAt;
  int? _gridPointer;
  Offset? _gridLastFingerPos;
  bool _gridSelected = false;
  Timer? _gridHoldTimer;
  bool _gridHoldArmed = false;
  bool _gridDragging = false;
  Timer? _gridRightTimer;
  bool _gridRightArmed = false;

  void _onGridPointerDown(PointerDownEvent event) {
    _gridSelected = true;
    _gridPointer = event.pointer;
    _gridDownPos = event.localPosition;
    _gridDownAt = DateTime.now();
    _gridLastFingerPos = event.localPosition;
    _gridHoldArmed = false;
    _gridDragging = false;
    _gridRightArmed = false;
    // Build 48: encostar NAO pula o cursor para o dedo.
    _gridHoldTimer?.cancel();
    _gridRightTimer?.cancel();
    _gridHoldTimer = Timer(const Duration(milliseconds: 450), () {
      if (mounted && _gridPointer != null && !_gridDragging) {
        _gridHoldArmed = true;
      }
    });
    _gridRightTimer?.cancel();
    _gridRightTimer = Timer(_rightClickHold, () {
      if (mounted && _gridPointer != null && !_gridDragging) {
        _gridRightArmed = true;
      }
    });
    final last = _gridLastTapUpAt;
    final lastPos = _gridLastTapPos;
    if (last != null &&
        lastPos != null &&
        DateTime.now().difference(last) <=
            const Duration(milliseconds: 600) &&
        (event.localPosition - lastPos).distance <= _doubleTapSlop) {
      _gridLastTapUpAt = null;
      _gridLastTapPos = null;
      _gridRightTimer?.cancel();
      _openFullscreen();
    }
  }

  void _onGridPointerMove(PointerMoveEvent event) {
    if (event.pointer != _gridPointer) return;
    final down = _gridDownPos;
    final lastFinger = _gridLastFingerPos;
    if (down == null || lastFinger == null) return;
    final delta = event.localPosition - lastFinger;
    _gridLastFingerPos = event.localPosition;
    final moved = (event.localPosition - down).distance > _tapSlop;
    if (moved) {
      _gridRightTimer?.cancel();
      _gridRightArmed = false;
      if (!_gridHoldArmed) _gridHoldTimer?.cancel();
    }
    if (!moved && !_gridDragging) return;
    if (!_gridDragging && moved && _gridHoldArmed) {
      // Apertar exato na setinha, na fila; cursor congelado
      // ate o apertar sair (build 47).
      _pressLeftExact(down, atCursor: true);
      _gridDragging = true;
      _dragging = true; // ganho 1:1 no _moveCursorBy
      return;
    }
    if (_pressPending) return;
    _moveCursorBy(delta);
  }

  void _onGridPointerUp(PointerEvent event) {
    if (event.pointer != _gridPointer || !_gridSelected) return;
    _gridPointer = null;
    _gridHoldTimer?.cancel();
    _gridRightTimer?.cancel();
    _gridHoldArmed = false;
    _gridLastFingerPos = null;
    if (_gridDragging) {
      _releaseLeftExact();
      _gridDragging = false;
      _dragging = false;
    } else if (_gridRightArmed) {
      // Segurou parado e soltou = direito exato na setinha.
      _tapExact(MouseButtons.right);
    }
    _gridRightArmed = false;
    final down = _gridDownPos;
    final at = _gridDownAt;
    _gridDownPos = null;
    _gridDownAt = null;
    if (down == null || at == null) return;
    final quick =
        DateTime.now().difference(at) <= const Duration(milliseconds: 350);
    final still = (event.localPosition - down).distance <= 24;
    if (quick && still && !_focused) {
      _gridLastTapUpAt = DateTime.now();
      _gridLastTapPos = event.localPosition;
    } else if (!_focused) {
      _gridLastTapUpAt = null;
      _gridLastTapPos = null;
    }
  }

  void _onGridPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _gridPointer) return;
    _gridPointer = null;
    _gridHoldTimer?.cancel();
    _gridRightTimer?.cancel();
    _gridHoldArmed = false;
    _gridRightArmed = false;
    _gridLastFingerPos = null;
    if (_gridDragging) {
      _releaseLeftExact();
      _gridDragging = false;
      _dragging = false;
    }
    // Gesto interrompido nao clica nem abre menu.
    _gridDownPos = null;
    _gridDownAt = null;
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
    _closeFullscreen();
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
      // Build 33: tela cheia LIMPA — sem mini-barra (nome, relógio
      // e ícones somem), sem borda e sem canto arredondado; só a
      // imagem grande e a barra de funções de baixo da página
      // (1/2/3 daquele cliente, grade, teclado, mouse). A
      // mini-barra fica só na grade, identificando cada cliente.
      if (focused) {
        return Container(
          color: MyTheme.hudPanel,
          child: _buildBody(true),
        );
      }
      return Container(
        decoration: BoxDecoration(
          color: MyTheme.hudPanel,
          border: Border.all(
            color: MyTheme.hudBorderCyan,
            width: 1.0,
          ),
          borderRadius: BorderRadius.circular(6),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Stack(
            children: [
              Positioned.fill(child: _buildBody(false)),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: _buildMiniBar(),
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

  /// Mini-barra SÓ da grade (build 33): identifica o cliente
  /// (nome, estado, tempo), tela cheia e desconectar. Na tela
  /// cheia ela não existe — voltar é dois toques ou o botão de
  /// grade da barra de baixo; teclado/mouse/sessão completa moram
  /// na barra de baixo e no Mais opções dela.
  Widget _buildMiniBar() {
    // Build 38: igual ao quad — sem barra solida, sem relogio;
    // nome pequeno transparente por cima da imagem inteira,
    // icones discretos sem faixa.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Row(
        children: [
          _buildStatusDot(),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _client.name,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.bold,
                shadows: [
                  Shadow(color: Colors.black87, blurRadius: 4),
                  Shadow(color: Colors.black54, blurRadius: 8),
                ],
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (widget.slot.mounted)
            _miniBarButton(
              Icons.fullscreen,
              'Tela cheia',
              _openFullscreen,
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
    // Build 34: escondido = outro cliente em tela cheia. O build
    // de cima já escuta o focusedCellId, então este valor está
    // sempre fresco quando o foco muda.
    final hidden = _hidden;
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
          // Build 39: ja houve imagem = nunca corpo de erro/
          // vermelho por cima ao voltar ao quad.
          if (_status.value == DvrCellStatus.error &&
              !_everHadImage && _lastFrame == null) {
            final err = _cellError.value;
            return _buildStateBody(
              err == null ? 'Erro de conexão' : '${err.title}\n${err.text}',
              actionLabel: 'Tentar de novo',
              onAction: () => _model.connectClient(_client),
            );
          }
          if (_status.value == DvrCellStatus.noProgress &&
              !_everHadImage && _lastFrame == null) {
            return _buildStateBody(
              'Não conectou',
              actionLabel: 'Tentar de novo',
              onAction: () => _model.connectClient(_client),
            );
          }
          return Stack(
            fit: StackFit.expand,
            children: [
              _buildImage(focused, constraints.biggest, hidden: hidden),
              // Build 34: escondido não tem cursor reconstruindo a
              // cada quadro — ele volta ao reaparecer na grade.
              if (_ffi != null && !hidden)
                Positioned.fill(
                  child: MrCursorOverlay(
                    ffi: _ffi!,
                    bodySize: _bodySize,
                    fitRect: _fitRect,
                    fitRectSize: _fitRectSize,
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
              // Build 33: "Conectando" SÓ se nunca houve imagem; com
              // último quadro clonado ele continua pintado por
              // baixo — nada de tela preta nem véu na abertura.
              // Build 34: escondido sem imagem mostra o aviso
              // parado (sem AnimatedBuilder escutando quadro);
              // com último quadro, só o quadro estático, sem véu.
              if (hidden &&
                  _lastFrame == null &&
                  !_everHadImage &&
                  _ffi?.imageModel.image == null)
                IgnorePointer(child: _buildConnectingOverlay())
              else if (!hidden && _ffi == null && _lastFrame == null && !_everHadImage)
                IgnorePointer(child: _buildConnectingOverlay())
              else if (!hidden && _ffi != null)
                AnimatedBuilder(
                  animation: _ffi!.imageModel,
                  builder: (context, _) =>
                      _ffi!.imageModel.image == null &&
                              _lastFrame == null &&
                              !_everHadImage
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

  Widget _buildImage(bool focused, Size bodySize,
      {required bool hidden}) {
    if (hidden) {
      // Build 34: quadro escondido atrás da tela cheia de outro
      // cliente pinta o último quadro PARADO — sem AnimatedBuilder
      // reconstruindo a cada quadro decodificado, sem cursor e
      // sem toque (Offstage na página). A captura forçada aqui
      // garante o clone exato do instante em que ele sumiu, mesmo
      // se o aviso de foco chegar depois da pintura; reconstruir
      // escondido é raro (só foco/status), então não pesa. Mesma
      // chave da grade: ao voltar, fronteira/camada reaproveitadas
      // e o ao vivo assume por cima.
      _captureLastFrame(force: true);
      return RepaintBoundary(
        child: CustomPaint(
          painter: _DvrImagePainter(
            image: _lastFrame ?? _ffi?.imageModel.image,
            framed: true,
          ),
          size: bodySize,
          willChange: false,
        ),
      );
    }
    final ffi = _ffi;
    if (ffi == null) {
      return CustomPaint(
        painter: _DvrImagePainter(
            image: _lastFrame, framed: !focused, fullscreen: focused, zoom: _zoom, pan: _pan),
        size: bodySize,
        willChange: true,
      );
    }
    // Build 31: fronteira de repintura própria (imagem x barra).
    // Build 33: chave da fronteira muda com o foco — ao trocar de
    // lugar nasce camada nova e a pintura é refeita no tamanho
    // novo, em vez de reaproveitar a camada do tamanho antigo
    // (área grande preta). Só a fronteira/pintor remonta; sessão,
    // estado e toque intactos. Tamanho REAL do corpo e imagem ao
    // vivo OU último quadro clonado: abrir grande mostra a imagem
    // do quadro no mesmo instante.
    final image = RepaintBoundary(
      child: AnimatedBuilder(
        animation: ffi.imageModel,
        builder: (context, _) => CustomPaint(
          painter: _DvrImagePainter(
            image: ffi.imageModel.image ?? _lastFrame,
            fallback: _lastFrame,
            framed: !focused,
            fullscreen: focused,
            zoom: _zoom,
            pan: _pan,
          ),
          size: bodySize,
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
    // Na grade (build 37): toque simples só seleciona, dois
    // toques abrem grande e ficam — igual ao quad, sem brigar
    // com o gesto. Listener bruto, sem reconhecedor disputando.
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _onGridPointerDown,
      onPointerMove: _onGridPointerMove,
      onPointerUp: _onGridPointerUp,
      onPointerCancel: _onGridPointerCancel,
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

/// Desenha a imagem remota encaixada (contain justo) no quadro.
/// Não usa o canvas da sessão única, que é dimensionado para a
/// janela inteira.
///
/// Build 32 — contain, não cover (igual à decisão do quad na
/// build 29): cover (math.max, build 27) preenchia o quadro
/// cortando as bordas da tela do cliente — barra de título, barra
/// de tarefas e laterais sumiam, justo onde o técnico clica.
/// Contain (math.min) mostra a tela inteira no maior tamanho sem
/// deformar; as faixas que sobram são o fundo HUD do quadro com a
/// moldura ciano em volta da imagem, não preto solto. O toque usa
/// o MESMO retângulo (_fitRectSize, math.min), então o ponto
/// tocado é o ponto clicado, inclusive nas bordas.
class _DvrImagePainter extends CustomPainter {
  final ui.Image? image;

  /// Build 35: último quadro clonado. Se a imagem ao vivo já foi
  /// descartada quando o pintor desenha, desenha a reserva em
  /// vez de derrubar a pintura inteira (preto puro).
  final ui.Image? fallback;

  /// Moldura ciano só na grade; na tela cheia a tela é limpa.
  final bool framed;

  /// Build 34: tela cheia reduz com medium (mipmaps, nítido);
  /// quadro da grade reduz com low (bem mais leve com vários ao
  /// mesmo tempo; a nitidez fina só importa ao abrir grande).
  /// Ampliar mantém high nos dois.
  final bool fullscreen;
  final double zoom;
  final Offset pan;

  _DvrImagePainter(
      {required this.image,
      this.fallback,
      this.framed = true,
      this.fullscreen = false, this.zoom = 1, this.pan = Offset.zero});

  @override
  void paint(Canvas canvas, Size size) {
    // Build 33: fundo HUD sempre primeiro — nunca preto puro.
    if (size.isEmpty) return;
    canvas.drawRect(Offset.zero & size, Paint()..color = MyTheme.hudPanel);
    final img = image ?? fallback;
    if (img == null) return;
    if (!_drawImage(canvas, size, img) &&
        fallback != null &&
        !identical(fallback, img)) {
      _drawImage(canvas, size, fallback!);
    }
    if (!framed) return;
    // Build 44: moldura em volta da imagem enquadrada (contain),
    // nao da celula inteira.
    final img2 = image ?? fallback;
    final Rect dst;
    if (img2 == null) {
      dst = Offset.zero & size;
    } else {
      final sc = math.min(size.width / img2.width, size.height / img2.height) * zoom;
      final w2 = img2.width * sc;
      final h2 = img2.height * sc;
      dst = Rect.fromLTWH((size.width - w2) / 2 + pan.dx,
          (size.height - h2) / 2 + pan.dy, w2, h2);
    }
    // Moldura HUD em volta da imagem enquadrada (só na grade).
    canvas.drawRRect(
      RRect.fromRectAndRadius(dst.deflate(0.75), const Radius.circular(4)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = MyTheme.hudCyan.withOpacity(0.85),
    );
  }

  /// Build 35: desenha sem derrubar a pintura. Imagem já
  /// descartada faz drawImageRect falhar; sem esta queda segura
  /// a camada inteira (fundo HUD + imagem) sumia e a tela grande
  /// ficava preta pura, mesmo com o quadrado vivo na grade.
  /// O desenho é o da sessão única (canvas escalado + drawImage),
  /// provado abrindo normal pelo ID; drawImageRect era só do quad.
  bool _drawImage(Canvas canvas, Size size, ui.Image img) {
    try {
      // Build 36: grade contain (math.min) dentro do quadrado;
      // tela grande cover (math.max) de ponta a ponta, corte
      // mínimo centrado, sem esticar. Mesmo retângulo do toque
      // e do cursor (_fitRectSize).
      // Build 37: cover sempre, igual ao _fitRectSize.
      // Build 44: contain justo (math.min), igual ao
      // _fitRectSize — desenho, toque e cursor no mesmo
      // retangulo, tela inteira sem cortar topo/base.
      final scale =
          math.min(size.width / img.width, size.height / img.height) * zoom;
      final w = img.width * scale;
      final h = img.height * scale;
      // Build 35: MESMO desenho da sessão única direta, que abre
      // normal pelo ID (remote_page ImagePaint): canvas escalado
      // + drawImage, medium ao reduzir. O quad era o único caminho
      // com drawImageRect — e o único que abria preto.
      canvas.save();
      // Build 36: no cover a imagem passa das bordas; recorta na
      // caixa da célula para não pintar por cima da barra nem
      // dos quadrados vizinhos.
      canvas.clipRect(Offset.zero & size);
      canvas.translate((size.width - w) / 2 + pan.dx, (size.height - h) / 2 + pan.dy);
      canvas.scale(scale, scale);
      canvas.drawImage(
        img,
        Offset.zero,
        Paint()
          ..filterQuality =
              scale < 1 ? FilterQuality.medium : FilterQuality.high,
      );
      canvas.restore();
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  bool shouldRepaint(_DvrImagePainter oldDelegate) =>
      oldDelegate.image != image ||
      oldDelegate.fallback != fallback ||
      oldDelegate.framed != framed ||
      oldDelegate.zoom != zoom ||
      oldDelegate.pan != pan ||
      oldDelegate.fullscreen != fullscreen;
}
