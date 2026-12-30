// Caminho no repositório: flutter/lib/mobile/widgets/quad_cell.dart
// Quad dentro da sessão — MR Acesso Remoto (build 22; pool e
// transferência entre quadrados na build 28; enquadramento justo,
// mini-barra sobreposta e barra de funções na build 29; dois
// toques robustos na build 32; abrir grande instantâneo, sem tela
// preta, e tela cheia limpa sem mini-barra na build 33; leveza na
// build 34: clone do último quadro com respiro de 300 ms, modo de
// desempenho por foco/visibilidade, quadrado escondido estático e
// filtro leve na grade; build 41: mouse livre entre quadrados,
// segurar-arrastar atravessando = transferir, segurar parado =
// clique direito + mandar para outra tela).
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
/// volta" que ele pediu; voltar pelo botão de grade da barra de
/// baixo continua imediato. Build 33: tela cheia limpa, sem
/// mini-barra — só a imagem grande e a barra de baixo.
/// Build 29: ações que a barra de funções do quad (igual à da
/// sessão única) dispara no quadrado selecionado/em tela cheia.
/// A célula se registra ao montar e se desregistra ao desmontar;
/// nenhuma ação mexe em conexão, token ou pool.
class QuadCellActions {
  final VoidCallback toggleKeyboard;

  /// Build 30: troca mouse/trackpad <-> toque direto neste quadrado.
  final VoidCallback toggleMouseMode;
  final bool Function() isMouseMode;
  final VoidCallback toggleFollowScreen;
  final bool Function() isFollowScreen;
  final VoidCallback clickLeft;
  final VoidCallback clickRight;
  final VoidCallback scrollUp;
  final VoidCallback scrollDown;
  final VoidCallback closeCell;

  const QuadCellActions({
    required this.toggleKeyboard,
    required this.toggleMouseMode,
    required this.isMouseMode,
    required this.toggleFollowScreen,
    required this.isFollowScreen,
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

  /// Build 33: último quadro conhecido, clonado. O modelo de imagem
  /// descarta (dispose) o quadro anterior a cada quadro novo e pode
  /// ficar nulo no meio de uma troca de foco/monitor; sem este clone
  /// a tela cheia nascia preta esperando o próximo quadro. Com ele,
  /// abrir grande pinta NA HORA a mesma imagem que estava no
  /// quadrado (clone compartilha os pixels, não copia) e o quadro
  /// ao vivo assume por cima quando chega. Só há "Conectando" se
  /// nunca houve imagem neste quadrado.
  ui.Image? _lastFrame;
  ui.Image? _lastFrameSource;

  /// Build 37: já houve imagem alguma vez. Depois disso NUNCA
  /// mais overlay "Conectando" — voltar ao quad pinta o último
  /// quadro e a sessão viva no pool assume, sem reconectar.
  bool _everHadImage = false;

  /// Build 34: respiro do clone. Clonar a cada quadro (até 30/s em
  /// cada quadrado) era custo puro: o clone só serve de reserva
  /// para abrir/voltar sem preto. No listener ele renova no máximo
  /// a cada 300 ms; abrir, voltar e trocar o foco forçam a captura
  /// na hora (force), então a reserva nunca está velha justamente
  /// na troca de lugar. Se o fluxo parar logo depois de um clone
  /// pulado, a reserva fica no máximo 300 ms atrás do ao vivo —
  /// que continua pintado por cima de qualquer jeito.
  static const Duration _cloneThrottle = Duration(milliseconds: 300);
  DateTime? _lastCloneAt;
  void Function()? _frameListener;
  ImageModel? _frameModel;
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
  /// anterior). Troca na barra de funções (build 33: sem mini-barra na tela cheia).
  bool _mouseMode = true;

  /// Última posição remota do cursor mandada por esta célula
  /// (desenho imediato da seta, sem esperar o cliente responder).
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

  QuadModel get _model => widget.model;
  QuadSlotSpec get _spec => widget.spec;
  bool get _focused => _model.focusedIndex.value == widget.index;

  /// Build 34: outro quadrado está em tela cheia e este está
  /// escondido atrás dela (grade em Offstage na página). Escondido
  /// não reconstrói a cada quadro nem desenha cursor: pinta o
  /// último quadro parado e a sessão decodifica devagar
  /// (setPerfMode). Na grade sem ninguém em tela cheia ele está
  /// visível; em tela cheia, focado.
  bool get _hidden {
    final focused = _model.focusedIndex.value;
    return focused != null && focused != widget.index;
  }
  bool get _selected => _model.selectedIndex.value == widget.index;

  /// Build 41: quadrados vivos da grade, para o dedo atravessar
  /// de um quadrado para o outro sem ficar preso (mouse livre
  /// na tela toda, pedido dele em 23/12).
  static final Map<int, _QuadCellState> _liveCells = {};

  @override
  void initState() {
    super.initState();
    _liveCells[widget.index] = this;
    // Build 48: quad (re)montando nao herda cursor virtual da
    // abertura anterior; semeia da setinha da celula tocada.
    _gridCursorGlobalShared = null;
    _gridCursorCellSize = null;
    // Adota a sessão aquecida deste monitor (ou nasce uma agora, em
    // paralelo com os outros quadrados, sem escalonar).
    final entry = MrSessionPool.acquire(
      peerId: _spec.peerId,
      displayIndex: _spec.displayIndex,
      connToken: _siblingToken(),
    );
    _entry = entry;
    _attachFrameListener(entry);
    // Build 34: modo de desempenho já ao montar (focado, grade ou
    // escondido, conforme o estado atual do quad) — a sessão pode
    // vir aquecida do pool em outro ritmo.
    _applyPerfMode();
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
        toggleFollowScreen: () { if (mounted) setState(() => _followScreen = !_followScreen); },
        isFollowScreen: () => _followScreen,
        clickLeft: () => _tapAtCursor(MouseButtons.left),
        clickRight: () => _tapAtCursor(MouseButtons.right),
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
    // Build 33: o foco NÃO dispara nada síncrono no meio da troca
    // de lugar da célula (grade <-> tela cheia, mesma GlobalKey).
    // Antes, revive()/refresh/áudio/qualidade rodavam dentro da
    // notificação do focusedIndex, antes de a página remontar a
    // célula grande: qualquer tropeço ali (FFI, buffer marcado,
    // quadro completo a caminho) deixava a tela cheia preta, sem
    // mini-barra nem "Conectando" — nem a célula pintava. Agora a
    // troca de lugar pinta primeiro, com o último quadro clonado,
    // e a política de foco roda no fim do quadro, lendo o estado
    // final (abrir e voltar rápido não aplica política velha).
    _focusedWorker = ever<int?>(_model.focusedIndex, (index) {
      // Build 34: troca de foco força o clone (sem o respiro de
      // 300 ms) em TODOS os quadrados: quem abre, quem volta e
      // quem fica escondido guardam o quadro exato deste instante.
      // Build 39: clone forcado so em quem abre/volta (leveza).
      if (index == null || index == widget.index) {
        _captureLastFrame(force: true);
      }
      if (index != widget.index && _keyboardOpen) _closeKeyboard();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _applyFocusPolicy();
      });
    });
  }

  @override
  void dispose() {
    if (_liveCells[widget.index] == this) {
      _liveCells.remove(widget.index);
    }
    _gridRightTimer?.cancel();
    widget.onActionsReady?.call(widget.index, null);
    // Desregistra antes de devolver a sessão ao pool: some dos
    // destinos de transferência e, se nenhum outro quadrado usa este
    // cliente, a sessão auxiliar de transferência dele fecha aqui.
    MrQuadTransferHub.instance.unregisterCell(widget.index);
    _clockTimer?.cancel();
    _longPressTimer?.cancel();
    _singleTapTimer?.cancel();
    _holdArmTimer?.cancel();
    _focusedWorker?.dispose();
    _cursorRemotePos.dispose();
    _textController.dispose();
    _keyboardFocusNode.dispose();
    _passwordController.dispose();
    // Devolve ao pool: fechar o quad não mata as sessões; reabrir
    // adota as mesmas, com imagem pronta. Quem fecha de verdade é o
    // botão de esvaziar, o "Tentar de novo" e fechar a principal.
    _entry?.onFirstImageExtra = null;
    _detachFrameListener();
    _lastFrame?.dispose();
    _lastFrame = null;
    _lastFrameSource = null;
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

  /// Build 33: guarda o clone do quadro atual. Build 34: no
  /// listener (quadro novo) só renova a cada 300 ms; com
  /// [force] captura na hora — abrir grande, voltar ao quad,
  /// trocar o foco e montar. Quadro nulo ou já descartado nunca
  /// apaga o clone bom: é ele que garante imagem na tela grande
  /// no mesmo instante.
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
      // Clone falhou (quadro descartado no meio): mantém o clone
      // anterior, que continua válido. Nunca quebra a pintura.
      debugPrint('MR quad: clone do último quadro falhou: $e');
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

  /// Build 33: abre grande reusando sessão e imagem do quadrado —
  /// sem reconectar, sem refresh, sem esperar quadro novo. O clone
  /// é capturado ANTES de mudar o foco, para o primeiro quadro da
  /// tela cheia já nascer com a imagem do quadrado.
  void _openFullscreen() {
    _captureLastFrame(force: true);
    // Build 35: ritmo cheio já no toque, ANTES de mudar o foco.
    // Antes o setPerfMode(focused) só rodava no post-frame da
    // política de foco: a tela grande nascia ainda no ritmo da
    // grade/escondida e, com a área de trabalho parada, nenhum
    // quadro novo chegava para repintar o lugar novo.
    _entry?.setPerfMode(focused: true, visible: true);
    _model.selectedIndex.value = widget.index;
    _model.focusedIndex.value = widget.index;
  }


  /// Build 34: ritmo de decodificação conforme o lugar do
  /// quadrado (contrato com o pool): em tela cheia, sem freio;
  /// na grade visível, respiro curto; escondido atrás da tela
  /// cheia de outro quadrado, respiro longo. Chamado ao montar e
  /// na política de foco (fim do quadro, lendo o estado final).
  /// Nunca derruba a pintura: erro aqui só registra.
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
      debugPrint('MR quad: modo de desempenho falhou: $e');
    }
  }

  /// Política de foco, só depois de a célula pintar no lugar novo
  /// (build 33). Tela que estava ao vivo no quadrado NÃO recebe
  /// revive/refresh ao abrir: pedir quadro completo à toa era o
  /// que segurava/apagava a imagem na abertura. Revive só se o
  /// último quadro está velho de verdade (stream travado), igual
  /// ao vigia do pool. Qualidade: só o foco pede equilibrada
  /// (build 31: vizinho nunca pede baixa — QoS global do host).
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
      // Foco nunca pode derrubar a pintura: registra e segue com a
      // imagem que já está na tela.
      debugPrint('MR quad: política de foco falhou: $e');
    }
  }

  void _applyCellPolicy() {
    final entry = _entry;
    if (entry == null) return;
    // Build 31: só o foco pede qualidade; fora de foco só cala o
    // áudio (qualidade baixa de quadrado vizinho envenenava o
    // QoS global do host — ver mr_session_pool.setQuality).
    if (_focused) {
      entry.setQuality(kRemoteImageQualityBalanced);
      // Build 33: primeira imagem acabou de chegar — revive só se
      // o quadro já nasceu velho (ver _applyFocusPolicy).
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

  /// Build 43: cursor deslocado do dedo (acima/esquerda, num
  /// canto visivel), nunca embaixo do dedo. Arrastar move o
  /// cursor deslocado mantendo a distancia; toque/dois toques
  /// clicam no cursor visivel, onde ele esta vendo o mouse.
  Offset _cursorLocalFor(Offset finger) =>
      MrCursorPrefs.cursorLocalFor(finger, _bodySize);
  void _moveCursorToFinger(Offset finger) =>
      _moveTo(_cursorLocalFor(finger));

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

  /// Clique onde o cursor está (modo mouse), sem mover para o dedo.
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
    // Build 48: na grade o apertar e SEMPRE onde a setinha
    // esta, mesmo se a tela grande ficou em toque direto.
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

  // Build 41 (pedido dele em 23/12): o mouse anda ate a tela
  // toda, atravessando os quadrados com o dedo, sem ficar preso
  // num quadrado; segurar e arrastar uma pasta de um quadrado e
  // soltar em outro transfere; segurar parado (botao direito)
  // numa pasta oferece mandar para outra tela do quad.
  int _gridHoverIndex = -1; // quadrado onde o CURSOR esta agora
  bool _gridHeldDrag = false; // esquerdo apertado na origem
  int _gridSourceIndex = -1; // quadrado de onde a pasta saiu
  // Build 47: quanto ja arrastou DENTRO da origem com o
  // esquerdo apertado. Atravessar a fronteira so vira
  // transferencia se ele ja vinha arrastando a pasta (>= 40 px
  // de caminho, build 48: caminho andado, nao distancia reta);
  // so movimentando o mouse (pausa de 450 ms + atravessar) nao
  // dispara aviso nem abre transferencia.
  double _gridHeldTravel = 0;
  bool _gridCarrying = false; // atravessou carregando: soltar transfere
  bool _gridRightDone = false;
  Timer? _gridRightTimer;
  Timer? _gridHoldTimer; // build 42: arma segurar-arrastar
  bool _gridHoldArmed = false;
  // Build 44: segurar a pasta e puxar para outra tela arma em
  // 450 ms na grade (650 parecia nao pegar); pausa natural de
  // ~400 ms continua sem selecionar e o direito segue 1000 ms.
  static const Duration _gridHoldDragDelay =
      Duration(milliseconds: 450);

  // Build 48 (video dele 28/12, quad: "solto/aperta o dedo o
  // mouse sai do lugar, toda vez que aperta volta para outro
  // canto, tem que continuar no mesmo canto"): a grade era o
  // unico lugar ainda ABSOLUTO — encostar chamava
  // _moveCursorToFinger e arrastar reposicionava o cursor no
  // dedo deslocado. Agora a grade e trackpad igual a tela
  // grande/sessao unica: encostar/apertar NAO move o cursor,
  // ele continua no mesmo canto e arrastar anda pelo
  // DESLOCAMENTO do dedo. O cursor da grade e um so, virtual,
  // nas coordenadas da grade inteira (2x2): atravessar para o
  // quadrado vizinho e o cursor cruzando a fronteira, sem
  // nascer onde o dedo esta. Geometria da grade (quadrados,
  // contain, dois toques abre) intocada.
  static Offset? _gridCursorGlobalShared;
  static Size? _gridCursorCellSize;
  Offset? _gridLastFingerGlobal;

  /// Posicao do dedo na grade inteira (2x2, quadrados iguais):
  /// local da celula de origem + deslocamento dela na grade.
  Offset _gridGlobal(Offset local) {
    final w = _bodySize.width;
    final h = _bodySize.height;
    return Offset((widget.index % 2) * w + local.dx,
        (widget.index ~/ 2) * h + local.dy);
  }

  /// Onde a setinha desta celula esta, em coordenada local da
  /// celula (inverso de _toRemote, mesmo retangulo do desenho).
  Offset _cursorLocalPos() {
    final remote = _remoteSize();
    final fit = remote == null ? null : _fitRectSize(_bodySize, remote);
    final pos = _exactCursorPos();
    if (remote == null || fit == null || pos == null) {
      return Offset(_bodySize.width / 2, _bodySize.height / 2);
    }
    final rect = _ffi?.ffiModel.rect;
    final originX = rect?.left ?? 0;
    final originY = rect?.top ?? 0;
    final remoteW = rect?.width ?? remote.width;
    final remoteH = rect?.height ?? remote.height;
    return Offset(
      fit.left + (pos.dx - originX) / remoteW * fit.width,
      fit.top + (pos.dy - originY) / remoteH * fit.height,
    );
  }

  /// Cursor virtual da grade, semeado da setinha visivel da
  /// celula tocada so na primeira vez (ou se a grade mudou de
  /// tamanho). Semear nao manda movimento nenhum: o cursor
  /// continua onde ja estava desenhado.
  Offset _seedGridCursor() {
    final w = _bodySize.width;
    final h = _bodySize.height;
    var cursor = _gridCursorGlobalShared;
    // Grade nova/tamanho novo: semeia da setinha visivel, sem
    // reaproveitar posicao virtual de outra abertura do quad.
    if (cursor == null ||
        _gridCursorCellSize != _bodySize ||
        cursor.dx < 0 ||
        cursor.dy < 0 ||
        cursor.dx > w * 2 ||
        cursor.dy > h * 2) {
      cursor = _gridGlobal(_cursorLocalPos());
      _gridCursorGlobalShared = cursor;
      _gridCursorCellSize = _bodySize;
    }
    return cursor;
  }

  int _gridCellOf(Offset global) {
    final w = _bodySize.width;
    final h = _bodySize.height;
    if (w <= 0 || h <= 0) return widget.index;
    final col = (global.dx / w).floor().clamp(0, 1);
    final row = (global.dy / h).floor().clamp(0, 1);
    return row * 2 + col;
  }

  void _onGridPointerDown(PointerDownEvent event) {
    _model.selectedIndex.value = widget.index;
    _gridPointer = event.pointer;
    _gridDownPos = event.localPosition;
    _gridDownAt = DateTime.now();
    _gridHeldDrag = false;
    _gridSourceIndex = -1;
    _gridHeldTravel = 0;
    _gridHoldArmed = false;
    _gridHoldTimer?.cancel();
    _gridHoldTimer = Timer(_gridHoldDragDelay, () {
      // Build 42: so arma com o dedo parado na grade; arrastar
      // direto nunca aperta botao nem seleciona.
      if (mounted && _gridPointer != null && !_gridHeldDrag) {
        _gridHoldArmed = true;
      }
    });
    _gridCarrying = false;
    _gridRightDone = false;
    // Build 48: encostar NAO pula o cursor para o dedo. So
    // registra onde o dedo encostou, para o arrasto ser
    // relativo a partir dai, e onde o cursor ja estava.
    _gridLastFingerGlobal = _gridGlobal(event.localPosition);
    _gridHoverIndex = _gridCellOf(_seedGridCursor());
    // Build 41+48: segurar parado na grade = clique direito
    // EXATO onde a setinha esta (na celula do cursor, nao na
    // do dedo) + folha para copiar/mandar UMA pasta/arquivo.
    // Mexeu, cancela (arrastar seleciona/arrasta a pasta).
    _gridRightTimer?.cancel();
    _gridRightTimer = Timer(_rightClickHold, () {
      if (!mounted ||
          _gridPointer == null ||
          _gridHeldDrag ||
          _gridCarrying) {
        return;
      }
      final cursorCell = _liveCells[_gridHoverIndex];
      if (cursorCell == null || !cursorCell.mounted) return;
      _gridRightDone = true;
      _gridLastTapUpAt = null;
      _gridLastTapPos = null;
      cursorCell._tapExact(MouseButtons.right);
      cursorCell._showGridRightSheet();
    });
    // Build 32: segundo toque encostando dentro da janela de
    // 600 ms e perto do primeiro abre grande na hora, no encostar
    // (rapidez aprovada); longe dele e selecao/mouse, nao abre.
    final last = _gridLastTapUpAt;
    final lastPos = _gridLastTapPos;
    if (last != null &&
        lastPos != null &&
        DateTime.now().difference(last) <= _gridDoubleTapWindow &&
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
    final at = _gridDownAt;
    final lastFinger = _gridLastFingerGlobal;
    if (down == null || at == null || lastFinger == null) return;
    final fingerGlobal = _gridGlobal(event.localPosition);
    final delta = fingerGlobal - lastFinger;
    _gridLastFingerGlobal = fingerGlobal;
    final moved = (event.localPosition - down).distance > _tapSlop;
    if (moved) {
      _gridRightTimer?.cancel();
      if (!_gridHoldArmed) _gridHoldTimer?.cancel();
    }
    if (_gridRightDone) return;
    // Dentro da folga do toque o mouse nao deriva (build 47).
    if (!moved && !_gridHeldDrag && !_gridCarrying) return;
    final cursor = _seedGridCursor();
    final cursorIndex = _gridCellOf(cursor);
    // Segurar parado 450 ms e arrastar = esquerdo apertado
    // exato na setinha (pega a pasta especifica que esta sob
    // ela, ou comeca a caixa de selecao ali). Arrastar direto
    // so movimenta o mouse, nunca aperta nem seleciona.
    if (!_gridHeldDrag &&
        !_gridCarrying &&
        moved &&
        _gridHoldArmed) {
      final sourceCell = _liveCells[cursorIndex];
      if (sourceCell != null && sourceCell.mounted) {
        sourceCell._pressLeftExact(down, atCursor: true);
        _gridHeldDrag = true;
        _gridSourceIndex = cursorIndex;
        _gridHeldTravel = 0;
        // Cursor congelado ate o apertar sair (build 47): a
        // caixa/pasta nasce onde a setinha esta.
        return;
      }
    }
    if (_liveCells[_gridSourceIndex]?._pressPending ?? false) {
      return;
    }
    // Relativo: com o esquerdo apertado (pasta/caixa) ganho
    // 1:1 exato; sem botao, rapido igual a tela grande.
    final speed = delta.distance;
    final gain = (_gridHeldDrag || _gridCarrying)
        ? 1.0
        : 2.4 + (speed > 18 ? 1.2 : (speed > 8 ? 0.6 : 0.0));
    final w = _bodySize.width;
    final h = _bodySize.height;
    if (w <= 0 || h <= 0) return;
    final next = Offset(
      (cursor.dx + delta.dx * gain).clamp(0.0, w * 2 - 0.5).toDouble(),
      (cursor.dy + delta.dy * gain).clamp(0.0, h * 2 - 0.5).toDouble(),
    );
    _gridCursorGlobalShared = next;
    final target = _gridCellOf(next);
    if (_gridHeldDrag && target == _gridSourceIndex) {
      _gridHeldTravel += (next - cursor).distance;
    }
    if (target != _gridHoverIndex) {
      if (_gridHeldDrag) {
        // Carregando a pasta: solta o botao na origem (o item
        // fica la) e vira transferencia — soltar o dedo no
        // outro quadrado confirma o destino. SEM aviso ao
        // atravessar (build 47) e so vira transferencia se ja
        // vinha arrastando a pasta na origem (>= 40 px de
        // caminho). Sem arrasto intencional, e so o mouse
        // atravessando, sem aviso e sem folha.
        _liveCells[_gridSourceIndex]?._releaseLeftExact();
        _gridHeldDrag = false;
        _gridCarrying = _gridHeldTravel >= 40;
      }
      _gridHoverIndex = target;
      _model.selectedIndex.value = target;
      _gridLastTapUpAt = null;
      _gridLastTapPos = null;
    }
    // Quem recebe o movimento e a celula do CURSOR, no ponto
    // exato dele dentro dela (chega embaixo/topo/cantos: a
    // borda da grade limita em w*2-0,5 e o _toRemote limita
    // na base da imagem, barra de tarefas incluida).
    final cursorCell = _liveCells[target];
    if (cursorCell != null && cursorCell.mounted) {
      cursorCell._moveTo(Offset(
          next.dx - (target % 2) * w,
          next.dy - (target ~/ 2) * h));
    }
  }

  void _onGridPointerUp(PointerEvent event) {
    if (event.pointer != _gridPointer) return;
    _gridPointer = null;
    _gridRightTimer?.cancel();
    _gridHoldTimer?.cancel();
    _gridHoldArmed = false;
    _gridLastFingerGlobal = null;
    final down = _gridDownPos;
    final at = _gridDownAt;
    final hover = _gridHoverIndex;
    final carrying = _gridCarrying;
    final source = _gridSourceIndex;
    if (_gridHeldDrag) {
      _liveCells[source]?._releaseLeftExact();
      _gridHeldDrag = false;
    }
    _gridCarrying = false;
    _gridSourceIndex = -1;
    _gridDownPos = null;
    _gridDownAt = null;
    if (down == null || at == null) return;
    // Build 48: soltou a pasta especifica em outro quadrado =
    // transferir SO ela. Ja havia copiado uma (direito ->
    // copiar) = cola ali automatico. Nao havia = folha de
    // item UNICO na origem ja com este destino: confirmar
    // transfere direto, sem segunda folha e sem marcar todas.
    if (carrying && source >= 0 && hover != source) {
      final dest = MrQuadTransferHub.instance.cells[hover];
      if (dest == null || !dest.connected()) {
        showToast('Solte sobre uma tela conectada para transferir.');
      } else if (MrQuadTransferHub.instance.pasteArmed &&
          MrQuadTransferHub.instance.clipboardIsSingle &&
          MrQuadTransferHub.instance.clipboard.value?.sourceIndex !=
              hover) {
        unawaited(showQuadAutoPasteFlow(context, hover));
      } else {
        unawaited(showQuadSingleCopyFlow(context, source,
            presetDestinationIndex: hover));
      }
      return;
    }
    if (_gridRightDone) {
      _gridRightDone = false;
      return;
    }
    final quick =
        DateTime.now().difference(at) <= _gridTapMaxDuration;
    final still = (event.localPosition - down).distance <= _gridTapSlop;
    // Build 48: esquerdo colar em outra tela. Com uma pasta/
    // arquivo copiado pelo direito (colagem armada), o toque
    // esquerdo nesta tela cola ali sozinho. Sem colagem
    // armada, toque segue so selecionando o quadrado.
    if (quick && still &&
        MrQuadTransferHub.instance.pasteArmed &&
        MrQuadTransferHub.instance.clipboardIsSingle &&
        MrQuadTransferHub.instance.clipboard.value?.sourceIndex !=
            widget.index) {
      _gridLastTapUpAt = null;
      _gridLastTapPos = null;
      unawaited(showQuadAutoPasteFlow(context, widget.index));
      return;
    }
    if (quick && still && _model.focusedIndex.value != widget.index) {
      _gridLastTapUpAt = DateTime.now();
      _gridLastTapPos = event.localPosition;
    } else if (_model.focusedIndex.value != widget.index) {
      _gridLastTapUpAt = null;
      _gridLastTapPos = null;
    }
  }

  void _onGridPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _gridPointer) return;
    _gridPointer = null;
    _gridRightTimer?.cancel();
    _gridHoldTimer?.cancel();
    _gridHoldArmed = false;
    _gridLastFingerGlobal = null;
    if (_gridHeldDrag) {
      _liveCells[_gridSourceIndex]?._releaseLeftExact();
      _gridHeldDrag = false;
    }
    // Gesto interrompido nao clica nem transfere nada.
    _gridCarrying = false;
    _gridSourceIndex = -1;
    _gridRightDone = false;
    _gridDownPos = null;
    _gridDownAt = null;
  }

  /// Build 41: folha do clique direito na grade — mandar a
  /// pasta/arquivo desta tela para outra tela do quad, em
  /// portugues, sem sair do quad.
  void _showGridRightSheet() {
    final hub = MrQuadTransferHub.instance;
    // Build 48: destino explicito enxerga tambem o outro
    // monitor do mesmo computador (mandar daqui para aquela
    // tela), nao so um por computador.
    final destinations = hub.destinationsFrom(widget.index,
        excludeSourcePeer: false, onePerPeer: false);
    final clip = hub.clipboard.value;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: MyTheme.hudPanel,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Text(
                  'Clique direito em ${_spec.label}',
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.bold),
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  'O menu do cliente abriu onde a setinha esta. '
                  'Para colocar UMA pasta ou arquivo em outra '
                  'tela do quad, escolha o destino e confirme '
                  'so aquele item. O arquivo passa por este '
                  'aparelho, com barra de progresso no quadrado.',
                  style: TextStyle(color: Colors.white60, fontSize: 13),
                ),
              ),
              for (final dest in destinations)
                ListTile(
                  leading: const Icon(Icons.drive_folder_upload,
                      color: Colors.white70),
                  title: Text(
                      'Mandar uma pasta/arquivo daqui para ${dest.label}…',
                      style: const TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(showQuadSingleCopyFlow(
                        context, widget.index,
                        presetDestinationIndex: dest.index));
                  },
                ),
              if (destinations.isEmpty)
                const ListTile(
                  title: Text(
                      'Nenhuma outra tela conectada agora para receber.',
                      style: TextStyle(color: Colors.white54)),
                ),
              if (clip != null)
                ListTile(
                  leading: const Icon(Icons.paste, color: Colors.white70),
                  title: Text('Colar aqui agora: ${clip.summary}',
                      style: const TextStyle(color: Colors.white)),
                  subtitle: Text('De ${clip.sourceLabel}',
                      style: const TextStyle(color: Colors.white54)),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    // Build 48: item unico copiado pelo direito
                    // cola automatico; copia do menu (varios)
                    // segue escolhendo a pasta na folha.
                    if (hub.clipboardIsSingle) {
                      hub.armPaste();
                      unawaited(
                          showQuadAutoPasteFlow(context, widget.index));
                    } else {
                      unawaited(
                          showQuadPasteFlow(context, widget.index));
                    }
                  },
                ),
              ListTile(
                leading: const Icon(Icons.copy, color: Colors.white70),
                title: const Text('Copiar uma pasta/arquivo daqui…',
                    style: TextStyle(color: Colors.white)),
                subtitle: const Text(
                    'Depois toque com o esquerdo em outra tela '
                    'para colar ali',
                    style: TextStyle(color: Colors.white54)),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  unawaited(
                      showQuadSingleCopyFlow(context, widget.index));
                },
              ),
              ListTile(
                leading: const Icon(Icons.close, color: Colors.white70),
                title: const Text('Fechar',
                    style: TextStyle(color: Colors.white)),
                onTap: () => Navigator.of(sheetContext).pop(),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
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
        !_doubleConsumed &&
        MrQuadTransferHub.instance.pasteArmed &&
        MrQuadTransferHub.instance.clipboardIsSingle &&
        MrQuadTransferHub.instance.clipboard.value?.sourceIndex !=
            widget.index) {
      // Build 48: esquerdo colar nesta tela grande = colagem
      // automatica do item unico copiado pelo direito em
      // outra tela, em vez do clique esquerdo comum.
      unawaited(showQuadAutoPasteFlow(context, widget.index));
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

  // ------------------------------------------------------------------
  // Teclado da tela cheia (mesmo truque da grade)
  // ------------------------------------------------------------------

  /// Teclado pela barra de funções: se este quadrado não está em
  /// tela cheia, abre em tela cheia primeiro (teclado em quadrado
  /// pequeno não serve) e então mostra o teclado.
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
      // Build 33: tela cheia LIMPA — sem mini-barra (nome, relógio
      // e ícones somem), sem borda e sem canto arredondado; só a
      // imagem grande e a barra de funções de baixo da página
      // (1/2/3, grade, teclado, mouse). A mini-barra fica só na
      // grade, identificando qual cliente/tela é cada quadrado.
      if (focused) {
        return Container(
          color: MyTheme.hudPanel,
          child: _buildBody(true),
        );
      }
      return Container(
        decoration: BoxDecoration(
          // Build 29: fundo HUD, não preto — as faixas laterais do
          // contain justo viram moldura do painel.
          color: MyTheme.hudPanel,
          border: Border.all(
            color: selected ? MyTheme.hudCyan : MyTheme.hudBorderCyan,
            width: selected ? 2.0 : 1.0,
          ),
          borderRadius: BorderRadius.circular(6),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Stack(
            children: [
              // Build 29: a imagem ocupa o quadrado inteiro; a
              // mini-barra flutua por cima em vez de roubar ~40 px
              // de altura de cada linha do quad — em deitado isso
              // era quase 1/3 da altura da tela.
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

  /// Mini-barra SÓ da grade (build 33): identifica o quadrado
  /// (cliente/monitor, estado, tempo) e guarda trocar tela, tela
  /// cheia, transferir e esvaziar. Na tela cheia ela não existe —
  /// voltar é dois toques ou o botão de grade da barra de baixo;
  /// teclado/mouse/transferir moram na barra de baixo.
  Widget _buildMiniBar() {
    // Build 38 (pedido dele em 21/12): SEM barra solida em cima
    // do quadrado e sem relogio de sessao — a imagem ocupa o
    // quadrado inteiro. Nome so como texto pequeno transparente
    // por cima, com sombra leve para ler; icones discretos, sem
    // faixa, so no quadrado selecionado.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Row(
        children: [
          _buildStatusDot(),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _spec.label,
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
          if (_selected) ...[
            _miniBarButton(
              Icons.swap_horiz,
              'Trocar tela',
              widget.onChangeSlot,
            ),
            _miniBarButton(
              Icons.fullscreen,
              'Tela cheia',
              _openFullscreen,
            ),
            _miniBarButton(
              Icons.drive_folder_upload,
              'Transferir pasta/arquivo',
              () => showQuadCellTransferMenu(context, widget.index),
            ),
            _miniBarButton(
              Icons.close,
              'Esvaziar quadrado',
              () {
                MrSessionPool.close(_entry);
                _model.setSlot(widget.index, null);
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBody(bool focused) {
    // Build 34: escondido = outro quadrado em tela cheia. O build
    // de cima já escuta o focusedIndex, então este valor está
    // sempre fresco quando o foco muda.
    final hidden = _hidden;
    return LayoutBuilder(
      builder: (context, constraints) {
        _bodySize = constraints.biggest;
        return Obx(() {
          if (_status.value == DvrCellStatus.needsPassword) {
            return _buildPasswordBody(_spec.label);
          }
          // Build 39: ja houve imagem = nunca corpo de erro/
          // vermelho por cima ao voltar ao quad.
          if (_status.value == DvrCellStatus.error &&
              !_everHadImage && _lastFrame == null) {
            final err = _cellError.value;
            return _buildStateBody(
              err == null ? 'Erro de conexão' : '${err.title}\n${err.text}',
              actionLabel: 'Tentar de novo',
              onAction: _retry,
            );
          }
          if (_status.value == DvrCellStatus.noProgress &&
              !_everHadImage && _lastFrame == null) {
            return _buildStateBody(
              'Não conectou',
              actionLabel: 'Tentar de novo',
              onAction: _retry,
            );
          }
          return Stack(
            fit: StackFit.expand,
            children: [
              _buildImage(focused, constraints.biggest, hidden: hidden),
              // Build 30: cursor do cliente sempre visível.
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
              // imagem (visual: sem véu sobre imagem viva — antes o
              // Obx do status não reconstruía quando o quadro
              // chegava pelo ChangeNotifier e o véu fosco ficava
              // por cima, parecendo seleção) e nunca bloqueando o
              // toque (stream: IgnorePointer dentro do
              // AnimatedBuilder que escuta a chegada da imagem).
              // Build 33: "Conectando" SÓ se nunca houve imagem.
              // Se o quadro ao vivo sumir no meio da troca de foco,
              // o último quadro clonado continua pintado por baixo
              // (ver _buildImage) — nada de tela preta nem véu.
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

  Widget _buildImage(bool focused, Size bodySize,
      {required bool hidden}) {
    if (hidden) {
      // Build 34: quadrado escondido atrás da tela cheia de outro
      // pinta o último quadro PARADO — sem AnimatedBuilder
      // reconstruindo a cada quadro decodificado, sem cursor e
      // sem toque (a grade está em Offstage na página). A captura
      // forçada aqui garante o clone exato do instante em que ele
      // sumiu, mesmo se o aviso de foco chegar depois da pintura;
      // reconstruir escondido é raro (só foco/status), então o
      // clone aqui não pesa. Mesma chave da grade: ao voltar, a
      // fronteira e a camada são reaproveitadas e o ao vivo assume.
      _captureLastFrame(force: true);
      return RepaintBoundary(
        child: CustomPaint(
          painter: _QuadImagePainter(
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
      // Sem sessão mas com último quadro: pinta o clone, nunca preto.
      return CustomPaint(
        painter: _QuadImagePainter(
            image: _lastFrame, framed: !focused, fullscreen: focused, zoom: _zoom, pan: _pan),
        size: bodySize,
        willChange: true,
      );
    }
    // Build 31: fronteira de repintura própria — o quadro novo da
    // imagem não repinta mini-barra/relógio/status, e vice-versa.
    // Build 33: a chave da fronteira muda com o foco. Ao trocar de
    // lugar (quadrado <-> tela cheia) nasce camada nova e a pintura
    // é refeita no tamanho novo, em vez de reaproveitar a camada do
    // tamanho antigo (que deixava a área grande preta). Remonta só
    // a fronteira/pintor — sessão, estado e toque não são tocados.
    // O pintor recebe o tamanho REAL do corpo (não Size.infinite) e
    // a imagem ao vivo OU o último quadro clonado: abrir grande
    // mostra a imagem do quadrado no mesmo instante.
    final image = RepaintBoundary(
      child: AnimatedBuilder(
        animation: ffi.imageModel,
        builder: (context, _) => CustomPaint(
          painter: _QuadImagePainter(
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
      onPointerCancel: _onGridPointerCancel,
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

  /// Build 35: último quadro clonado. Se a imagem ao vivo já foi
  /// descartada quando o pintor desenha, desenha a reserva em
  /// vez de derrubar a pintura inteira (preto puro).
  final ui.Image? fallback;

  /// Moldura ciano só na grade; na tela cheia a tela é limpa.
  final bool framed;

  /// Build 34: tela cheia reduz com medium (mipmaps, nítido);
  /// quadrado da grade reduz com low (bem mais leve em 4 telas ao
  /// mesmo tempo; o quadrado é pequeno e a nitidez fina só importa
  /// ao abrir grande). Ampliar mantém high nos dois.
  final bool fullscreen;
  final double zoom;
  final Offset pan;

  _QuadImagePainter(
      {required this.image,
      this.fallback,
      this.framed = true,
      this.fullscreen = false, this.zoom = 1, this.pan = Offset.zero});

  @override
  void paint(Canvas canvas, Size size) {
    // Build 33: fundo HUD sempre pintado primeiro — este pintor
    // nunca entrega preto puro, nem sem imagem nem com tamanho
    // estranho na troca de lugar.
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
  bool shouldRepaint(_QuadImagePainter oldDelegate) =>
      oldDelegate.image != image ||
      oldDelegate.fallback != fallback ||
      oldDelegate.framed != framed ||
      oldDelegate.zoom != zoom ||
      oldDelegate.pan != pan ||
      oldDelegate.fullscreen != fullscreen;
}
