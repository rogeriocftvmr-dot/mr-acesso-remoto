// Caminho no repositório: flutter/lib/models/mr_session_pool.dart
// MR Acesso Remoto (build 28) — conexão quase instantânea.
//
// Pool de sessões irmãs aquecidas. Quando a sessão principal de um
// cliente recebe a primeira imagem, as sessões dos monitores dele
// (as mesmas que o quad vai usar) já nascem em segundo plano, em
// qualidade equilibrada e sem áudio (build 31: qualidade baixa
// envenenava o QoS global do host), herdando a autorização da principal
// pelo token de sessão irmã. Abrir o quad vira só ADOTAR sessões que
// já têm imagem — sem rendezvous, sem punch, sem login, sem esperar
// o primeiro quadro na frente do técnico.
//
// Fechar o quad devolve as sessões ao pool (reabrir é instantâneo);
// fechar a sessão principal fecha tudo daquele cliente na hora.
// Sessão aquecida que ninguém adota expira sozinha (10 min), para não
// gastar banda do relay nem ficar autorizada invisível para sempre.
// Teto: 4 por cliente (os 4 quadrados) e 8 no total.
//
// Segurança: o pool NÃO cria autorização nova. Sessão aquecida só
// nasce com o token de uma sessão já autorizada e viva do mesmo
// cliente; sem token, quem chama recebe uma sessão normal, que pede
// senha/aceite como sempre (primeira sessão intacta).
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';

import '../consts.dart';
import 'dvr_model.dart';
import 'model.dart';
import 'platform_model.dart';

/// Uma sessão (aquecida, adotada ou nascendo) de um monitor de um
/// cliente. O estado vive aqui, não no widget: a célula do quad/grade
/// só mostra e controla; fechar a célula não mata a sessão.
class MrWarmSession {
  MrWarmSession._(this.peerId, this.displayIndex);

  /// ID do cliente, só dígitos.
  final String peerId;

  /// Monitor deste cliente (0 = Monitor 1).
  final int displayIndex;

  FFI? _ffi;
  FFI? get ffi => _ffi;

  final Rx<DvrCellStatus> status = DvrCellStatus.idle.obs;
  final Rxn<MrCellError> cellError = Rxn<MrCellError>();

  /// Espera de aceite / reconexão, texto dentro do quadrado.
  final RxnString waitText = RxnString();
  bool wrongPassword = false;
  DateTime? firstImageAt;
  /// Build 39: ja houve imagem (sobrevive a reconexao): depois
  /// disso nada de Conectando nem erro por cima do ultimo quadro.
  bool everHadImage = false;
  bool audioMutedByCell = false;

  /// A célula adotante registra aqui o que fazer na primeira imagem
  /// (política de qualidade/áudio do foco). Sessão já com imagem não
  /// chama de novo: quem adota aplica a política na hora.
  void Function()? onFirstImageExtra;

  int _attempts = 0;
  bool _displayRequested = false;
  DateTime? _lastSwitchAt;
  bool _refreshRequested = false;
  bool _closed = false;
  bool get closed => _closed;
  int _adopters = 0;
  Timer? _progressTimer;
  Timer? _textureRetryTimer;
  Timer? _retryTimer;
  Timer? _refreshTimer;
  Timer? _expiryTimer;

  /// Build 31: vigia de stream ao vivo. Sessão adotada (quadrado/
  /// quadro visível) que fica sem quadro novo é revivida sozinha:
  /// primeiro quadro completo, depois reassinar a captura do
  /// monitor. Tela parada de verdade também recebe o quadro
  /// completo de tempos em tempos — é a prova de que está ao vivo,
  /// igual câmera de DVR, em vez de imagem congelada silenciosa.
  Timer? _watchdogTimer;
  DateTime? _lastFrameAt;
  DateTime? _lastReviveAt;
  int _lastFrameCount = 0;
  void Function()? _frameListener;

  /// Build 34: modo de desempenho conforme a célula mostra esta
  /// sessão. Nasce escondida (aquecida no pool, ninguém olhando).
  /// A célula manda o modo ao adotar/mudar de foco com
  /// [setPerfMode]; adotar volta para grade e liberar ao pool
  /// volta para escondida, até a célula mandar de novo.
  bool _mrPerfFocused = false;
  bool _mrPerfVisible = false;

  /// Build 34: intervalo mínimo entre decodificações desta
  /// sessão (ver ImageModel.mrMinFrameInterval). Em foco,
  /// ritmo cheio; na grade visível, 100 ms (10 quadros/s por
  /// quadrado chega para vigiar); escondida ou aquecida no
  /// pool, 500 ms (2 quadros/s só para manter a imagem fresca).
  /// Antes toda irmã decodificava resolução cheia a 24 fps
  /// mesmo escondida (Offstage), e o quad abria a tela grande
  /// preta de tanto trabalho acumulado no celular.
  Duration get _mrPerfInterval => _mrPerfFocused
      ? Duration.zero
      : _mrPerfVisible
          ? const Duration(milliseconds: 100)
          : const Duration(milliseconds: 500);

  /// Build 34: a célula avisa se esta sessão está em foco (tela
  /// grande/selecionada), só visível na grade, ou escondida.
  /// Foco implica visível. Só muda o ritmo local de
  /// decodificação: a qualidade continua equilibrada, nunca
  /// baixa — qualidade é QoS global do host (build 31, ver
  /// setQuality) e quadrado vizinho não pode derrubar o
  /// bitrate de todas as telas. O vigia também lê este modo:
  /// escondida não revive, grade e foco têm prazos próprios.
  void setPerfMode({required bool focused, required bool visible}) {
    _mrPerfFocused = focused;
    _mrPerfVisible = visible || focused;
    _ffi?.imageModel.mrMinFrameInterval = _mrPerfInterval;
  }

  /// Última qualidade mandada ao host (não repetir: cada envio
  /// vira a "qualidade mais recente" do QoS global do host e
  /// reinicia a adaptação de bitrate de TODAS as telas).
  String? _qualitySent;
  Worker? _peerInfoWorker;
  Worker? _displaysWorker;
  String? _connToken;

  static bool get _isDesktop => !(Platform.isAndroid || Platform.isIOS);

  void _start(String? connToken) {
    if (_closed) return;
    _connToken = connToken;
    // Build 29: rastro mínimo no log (nunca o token em si). Sem isso
    // o quadrado só mostrava "Conectando/Reconectando" e o erro de
    // verdade morria dentro da reconexão automática.
    debugPrint(
        'MR pool: start $peerId monitor ${displayIndex + 1} token=${connToken != null && connToken.isNotEmpty}');
    if (!everHadImage) status.value = DvrCellStatus.connecting;
    waitText.value = null;
    firstImageAt = null;
    audioMutedByCell = false;
    _displayRequested = false;
    _lastSwitchAt = null;
    _refreshRequested = false;
    _lastFrameAt = null;
    _lastReviveAt = null;
    _lastFrameCount = 0;
    // Irmã nasce em qualidade equilibrada no login (build 31,
    // src/client.rs); sessão sem token nasce na qualidade salva.
    _qualitySent = (connToken != null && connToken.isNotEmpty)
        ? kRemoteImageQualityBalanced
        : null;
    cellError.value = null;
    wrongPassword = false;
    final ffi = FFI(Uuid().v4obj());
    _ffi = ffi;
    // Sessão de quadrado/pool: transitória. Não grava configuração do
    // cliente (qualidade, áudio, tela) por cima da sessão principal.
    ffi.mrTransient = true;
    // Build 34: já nasce no ritmo do modo atual — aquecida no
    // pool é escondida (500 ms); reconexão de sessão adotada
    // mantém o ritmo que a célula mandou. A primeira imagem
    // sempre decodifica, em qualquer ritmo.
    ffi.imageModel.mrMinFrameInterval = _mrPerfInterval;
    _frameListener = () {
      if (_closed || _ffi != ffi) return;
      final count = ffi.imageModel.frameCount;
      if (count != _lastFrameCount) {
        _lastFrameCount = count;
        _lastFrameAt = ffi.imageModel.lastFrameAt ?? DateTime.now();
        // Build 26: quadro chegou (rgba no celular, textura no
        // desktop) e o status ainda dizia conectando: o veu
        // opaco do quadrado escondia a telinha viva. Quadro e
        // prova de imagem, igual a primeira imagem.
        if (count > 0 && status.value == DvrCellStatus.connecting) {
          everHadImage = true;
          firstImageAt ??= DateTime.now();
          waitText.value = null;
          status.value = DvrCellStatus.connected;
          _attempts = 0;
          _progressTimer?.cancel();
        }
      }
    };
    ffi.imageModel.addListener(_frameListener!);
    ffi.ffiModel.mrCellMsgBoxHandler = _handleMsgBox;
    ffi.ffiModel.mrFixedDisplay = true;
    // Build 26: monitor fixo conhecido desde o nascimento, para
    // o peer_info nao deixar a irma no monitor da principal.
    ffi.ffiModel.mrFixedDisplayIndex = displayIndex;
    ffi.ffiModel.updateEventListener(ffi.sessionId, peerId);
    ffi.imageModel.addCallbackOnFirstImage((String id) {
      if (_closed || _ffi != ffi) return;
      debugPrint('MR pool: primeira imagem $peerId monitor ${displayIndex + 1}');
      _textureRetryTimer?.cancel();
      firstImageAt = DateTime.now();
      everHadImage = true;
      waitText.value = null;
      status.value = DvrCellStatus.connected;
      _attempts = 0;
      _progressExtensions = 0;
      _retryTimer?.cancel();
      _progressTimer?.cancel();
      _refreshTimer?.cancel();
      // Já autorizada: o token dela serve para a próxima irmã.
      MrSiblingTokens.remember(
        peerId,
        bind.sessionGetConnToken(sessionId: ffi.sessionId),
      );
      _requestDisplay(ffi);
      // Build 31 (integração): NADA de pedir qualidade baixa aqui.
      // A irmã já nasce equilibrada com teto de 24 fps no login
      // (src/client.rs); qualidade baixa envenenava o QoS global
      // do host e congelava todas as telas. A leveza vem do teto
      // de fps, do filtro medium e das fronteiras de repintura.
      onFirstImageExtra?.call();
    });
    _peerInfoWorker = ever<bool>(ffi.ffiModel.pi.isSet, (_) {
      if (!_closed && _ffi == ffi) _onPeerInfo(ffi);
    });
    _displaysWorker = ever<int>(ffi.ffiModel.pi.displaysCount, (_) {
      if (!_closed && _ffi == ffi) _requestDisplay(ffi);
    });
    if (ffi.ffiModel.pi.isSet.value) _onPeerInfo(ffi);
    // Build 24: nasce ja no monitor dela. Sem display, o start
    // criava textura so do monitor 0 no desktop e a irma dos
    // monitores 2/3 nunca tinha onde pintar o quadro.
    // Build 33: marca ANTES do start — o start relê a opção
    // global de textura (updateUserTextureRender) e religava o
    // pintor de textura da irmã, que nunca pousa no PC.
    if (_isDesktop) ffi.imageModel.mrNoTexture = true;
    ffi.start(peerId, connToken: connToken, display: displayIndex);
    // Build 31 (so PC): quadrado pinta igual ao celular, imagem
    // direta (rgba), sem textura. No Android o quad sobe
    // rapidinho por esse caminho; no PC a irma caia no caminho
    // de textura (plugin + registro no nucleo + tamanho exato)
    // e a primeira imagem nunca pousava em varias sessoes ao
    // mesmo tempo (builds 21-30: Conectando/Reconectando com as
    // telas vivas tela por tela). O nucleo desliga a textura so
    // desta sessao irma (src/flutter.rs, insert_session); aqui
    // o pintor acompanha. Sessao principal nao muda: continua
    // textura, enquadramento aprovado intacto.
    if (_isDesktop) ffi.imageModel.setUseTextureRender(false);
    // Build 29 (so PC): textura criada no pre-aquecimento, sem
    // quadrado montado, pode ficar pendente para sempre no
    // plugin (callback nunca volta): a 28 so recriava falha
    // explicita e ninguem chamava a garantia de novo depois da
    // adocao/montagem. Enquanto nao ha primeira imagem, garante
    // de novo a cada 7 s (textura pendente ha mais de 6 s e
    // recriada em desktop_render_texture.dart) e pede o quadro.
    // Celular nao tem textura: nada muda na build 49 aprovada.
    _textureRetryTimer?.cancel();
    if (_isDesktop) {
      _textureRetryTimer = Timer.periodic(const Duration(milliseconds: 2500), (_) {
        if (_closed || _ffi != ffi || firstImageAt != null) {
          _textureRetryTimer?.cancel();
          return;
        }
        // Build 30: igual ao gatilho do Android (quadro do
        // monitor principal dispara a troca), o PC repete a
        // assinatura da captura ate a primeira imagem. A 29
        // mandava uma vez e marcava como pedido: se o nucleo
        // descartava (antes da captura pronta), nunca mais
        // pedia e o quadrado ficava Reconectando para sempre.
        // Build 31: sem textura nao ha o que garantir/recriar:
        // repete so a assinatura da captura do monitor (igual
        // ao celular) e o pedido de quadro completo.
        _requestDisplay(ffi);
        requestRefresh();
      });
    }
    // Build 31 (integração): irmã nasce equilibrada com teto de
    // 24 fps (src/client.rs), nunca em qualidade baixa — baixa
    // envenenava o QoS global do host (ver setQuality). Nenhum
    // pedido de qualidade aqui: _qualitySent já nasce marcando
    // a equilibrada para o dedupe não reenviar à toa.
    _armProgressTimer(ffi);
  }

  void _onPeerInfo(FFI ffi) {
    _requestDisplay(ffi);
    // Login feito mas nenhum quadro em 900 ms (tela parada no cliente
    // pode não gerar quadro novo para assinante novo): pede o quadro
    // completo já, em vez de esperar o próximo movimento da tela.
    _refreshTimer?.cancel();
    _refreshTimer = Timer(const Duration(milliseconds: 900), () {
      if (_closed || _ffi != ffi || firstImageAt != null) return;
      if (_refreshRequested) return;
      _refreshRequested = true;
      final pi = ffi.ffiModel.pi;
      // Build 29: tela virtual ainda não nasceu no cliente —
      // não refresca o último monitor físico no lugar dela
      // (quadrado mostraria a tela errada como se fosse a virtual).
      if (displayIndex >= pi.displays.length) return;
      _requestDisplay(ffi);
      unawaited(
          bind.sessionRefresh(sessionId: ffi.sessionId, display: displayIndex));
    });
  }

  /// Pede o monitor desta sessão. Só marca como pedido depois da
  /// primeira imagem (pedir antes do login pode ser descartado).
  void _requestDisplay(FFI ffi) {
    if (_displayRequested) return;
    final pi = ffi.ffiModel.pi;
    if (!pi.isSet.value || pi.displays.isEmpty) return;
    final wanted = displayIndex;
    // Build 29: monitor além dos que o cliente já anunciou =
    // tela virtual a caminho. Espera a lista crescer (o
    // _displaysWorker chama de novo) sem marcar como pedido e
    // sem cair no último físico: antes o clamp prendia a sessão
    // da virtual no Monitor 3 para sempre.
    if (wanted >= pi.displays.length) return;
    // Build 29 (so PC) — causa nova alem da 28: o monitor fixo
    // do quadrado e artificial no Dart (handlePeerInfo forca
    // pi.currentDisplay = monitor do quadrado). O pool via
    // wanted == currentDisplay e NAO mandava sessionSwitchDisplay
    // antes da primeira imagem, achando que o cliente ja estava
    // capturando aquele monitor. Nao estava: a conexao irma nasce
    // capturando o monitor principal do cliente, e refresh nao
    // assina captura nova. Sem switch/capture explicito, a
    // primeira imagem do monitor pedido nunca nasce e o quadrado
    // fica em Conectando/Reconectando (o timer de restaurar
    // monitor as vezes resgatava 1,5 s depois; no celular o
    // rgba do monitor principal chega e dispara a troca, no PC
    // a textura do monitor errado e descartada no nucleo).
    // Agora, com peer info na mao e sem primeira imagem, o PC
    // manda switch+capture do monitor do quadrado uma vez so.
    // Celular segue exatamente como a build 49 aprovada.
    if (_isDesktop) {
      if (firstImageAt != null) {
        _displayRequested = true;
        return;
      }
      // Build 30 (comparacao com o Android certo): la o pedido
      // NAO e marcado antes da primeira imagem — o quadro rgba
      // do monitor principal chega, dispara a troca e so entao
      // marca. No PC a 29 marcava no primeiro envio; envio
      // descartado pelo nucleo (captura ainda nao pronta) virava
      // Reconectando eterno, porque refresh nao assina captura.
      // Agora repete a assinatura (freio de 2 s) ate a primeira
      // imagem pousar; so ela marca o pedido como feito.
      final now = DateTime.now();
      if (_lastSwitchAt != null &&
          now.difference(_lastSwitchAt!) < const Duration(seconds: 2)) {
        return;
      }
      _lastSwitchAt = now;
      debugPrint(
          'MR pool: assinando captura $peerId monitor ${wanted + 1}');
      bind.sessionSwitchDisplay(
        isDesktop: true,
        sessionId: ffi.sessionId,
        value: Int32List.fromList([wanted]),
      );
      pi.currentDisplay = wanted;
      unawaited(ffi.ffiModel.updateCurDisplay(ffi.sessionId));
      return;
    }
    if (wanted == pi.currentDisplay && firstImageAt != null) {
      _displayRequested = true;
      return;
    }
    final target = wanted;
    if (target == pi.currentDisplay) {
      if (firstImageAt != null) _displayRequested = true;
      return;
    }
    if (firstImageAt != null) _displayRequested = true;
    // Direto no núcleo, sem passar pelo estado compartilhado de
    // monitor da sessão principal (CurrentDisplayState é por cliente:
    // a irmã trocando de monitor não pode mexer na principal).
    bind.sessionSwitchDisplay(
      isDesktop: _isDesktop,
      sessionId: ffi.sessionId,
      value: Int32List.fromList([target]),
    );
    pi.currentDisplay = target;
    unawaited(ffi.ffiModel.updateCurDisplay(ffi.sessionId));
  }

  bool _handleMsgBox(Map<String, dynamic> evt) {
    if (_closed) return false;
    final type = (evt['type'] ?? '').toString();
    final title = (evt['title'] ?? '').toString();
    final text = (evt['text'] ?? '').toString();
    if (type == 'input-password' || type == 're-input-password') {
      wrongPassword = type == 're-input-password';
      waitText.value = null;
      status.value = DvrCellStatus.needsPassword;
      _progressTimer?.cancel();
      return true;
    }
    if (type == 'wait-remote-accept-nook') {
      waitText.value = 'Aguardando aceite no computador do cliente…';
      status.value = DvrCellStatus.connecting;
      final ffi = _ffi;
      if (ffi != null) _armProgressTimer(ffi);
      return true;
    }
    if (type == 'input-2fa') {
      waitText.value =
          'Este computador pede código de verificação — abra a sessão principal dele.';
      status.value = DvrCellStatus.connecting;
      _progressTimer?.cancel();
      return true;
    }
    if (text == 'Waiting for image...' || type == 'success') {
      // Build 26: consumir o success sem mostrar dialogo tambem
      // consumia o rearme do aviso de primeira imagem no nucleo
      // (notify_render_type so avisa uma vez). Sem rearme, o
      // evento de textura nunca voltava e o quadrado desktop
      // ficava em Conectando com a imagem viva embaixo do veu.
      final ffi = _ffi;
      if (ffi != null) {
        bind.sessionOnWaitingForImageDialogShow(sessionId: ffi.sessionId);
      }
      return true;
    }
    if (type.contains('error') ||
        title == 'Connection Error' ||
        type == 'restarting' ||
        type == 'restarting-show') {
      debugPrint(
          'MR pool: erro $peerId monitor ${displayIndex + 1} type=$type title=$title text=$text');
      _progressTimer?.cancel();
      if (_isPermanentError(text)) {
        _showError(title, text);
        return true;
      }
      if (_autoRetry()) return true;
      _showError(title, text);
      return true;
    }
    return false;
  }

  /// Erro que tentar de novo não resolve: mostra na hora, sem gastar
  /// as tentativas automáticas girando.
  bool _isPermanentError(String text) {
    return text.contains('ID does not exist') ||
        text.contains('Key mismatch') ||
        text.contains('Key overuse') ||
        text.contains('Your ip is blocked') ||
        text.contains('Your ID is blocked');
  }

  void _showError(String title, String text) {
    cellError.value = MrCellError(
      _translateError(title),
      _translateError(text),
    );
    waitText.value = null;
    status.value = DvrCellStatus.error;
    // Sessão morta no pool não fica ocupando lugar: expira rápido
    // para a próxima abertura tentar do zero.
    if (_adopters == 0) _armExpiry(const Duration(seconds: 60));
  }

  String _translateError(String s) {
    switch (s) {
      case 'Connection Error':
        return 'Erro de conexão';
      case 'ID does not exist':
        return 'ID não existe. Confira o ID cadastrado (sem zero na frente).';
      case 'Failed to connect to rendezvous server':
        return 'Não conseguiu falar com o servidor. Confira a internet.';
      case 'Remote desktop is offline':
        return 'Computador do cliente desligado ou sem internet.';
      case 'Timeout':
        return 'Demorou demais para conectar.';
      default:
        if (s.contains('connection abort') || s.contains('os error 103')) {
          return 'A conexão caiu no caminho. Tentando de novo sozinho.';
        }
        return s;
    }
  }

  /// Reconexão automática rápida (build 27, espera encurtada na 28):
  /// a primeira tentativa volta em 400 ms; o caminho rápido do núcleo
  /// (rota conhecida da principal) faz o resto.
  bool _autoRetry() {
    // Build 24: sessao adotada (quadrado na frente dele, sessao
    // principal viva) nunca desiste nem vira aviso manual:
    // continua tentando sozinha com espera limitada. Sem
    // adotante mantem o teto de 6 e expira, sem gastar relay.
    if (_closed || (_attempts >= 6 && _adopters == 0)) return false;
    _attempts++;
    waitText.value = 'Reconectando sozinho…';
    status.value = DvrCellStatus.connecting;
    _progressTimer?.cancel();
    _retryTimer?.cancel();
    final esperaMs =
        [400, 1000, 2000, 3000, 5000, 8000][(_attempts - 1).clamp(0, 5)];
    _retryTimer = Timer(Duration(milliseconds: esperaMs), () {
      if (_closed) return;
      _stopFfi();
      // Token fresco da sessão viva (a rota pode ter mudado).
      _start(MrSiblingTokens.forPeer(peerId) ?? _connToken);
    });
    return true;
  }

  /// Vigia curto: 15 s sem imagem é sessão morta no caminho novo
  /// (rendezvous + punch/relay + login cabem em poucos segundos).
  /// Senha e código de verificação desligam o vigia (esperam gente).
  int _progressExtensions = 0;

  void _armProgressTimer(FFI ffi) {
    _progressTimer?.cancel();
    // Build 24: 7 s no desktop (build 23) matava a tentativa
    // antes da imagem: so o orcamento de relay do nucleo e 7 s,
    // fora rendezvous, login e primeiro quadro. A sessao era
    // fechada e reaberta 6 vezes sem nunca pousar — quadrado
    // preto com o PC ligado, enquanto o celular (15 s) funciona.
    // Volta a 15 s nos dois, e quem ja passou do login (peer
    // info chegou) nao e morto: pede quadro completo e ganha
    // mais tempo, porque a sessao esta autorizada e viva.
    _progressTimer = Timer(const Duration(seconds: 15), () {
      if (_closed || _ffi != ffi) return;
      if (status.value != DvrCellStatus.connecting) return;
      if (ffi.ffiModel.pi.isSet.value && _progressExtensions < 2) {
        _progressExtensions++;
        debugPrint(
            'MR pool: login feito sem imagem, estendendo $peerId monitor ${displayIndex + 1}');
        requestRefresh();
        _armProgressTimer(ffi);
        return;
      }
      if (!_autoRetry()) {
        status.value = DvrCellStatus.noProgress;
        if (_adopters == 0) _armExpiry(const Duration(seconds: 60));
      }
    });
  }

  void submitPassword(String password) {
    final ffi = _ffi;
    if (ffi == null || password.isEmpty || _closed) return;
    waitText.value = null;
    status.value = DvrCellStatus.connecting;
    ffi.login('', '', ffi.sessionId, password, true);
    _armProgressTimer(ffi);
  }

  void _stopFfi() {
    final ffi = _ffi;
    _ffi = null;
    _progressTimer?.cancel();
    _textureRetryTimer?.cancel();
    _refreshTimer?.cancel();
    final listener = _frameListener;
    _frameListener = null;
    if (listener != null) ffi?.imageModel.removeListener(listener);
    _peerInfoWorker?.dispose();
    _peerInfoWorker = null;
    _displaysWorker?.dispose();
    _displaysWorker = null;
    if (ffi != null) {
      unawaited(bind.sessionClose(sessionId: ffi.sessionId));
      unawaited(ffi.close(closeSession: false));
    }
  }

  void _armExpiry(Duration ttl) {
    _expiryTimer?.cancel();
    _expiryTimer = Timer(ttl, () {
      if (_adopters == 0) MrSessionPool._expire(this);
    });
  }

  void _adopt() {
    _adopters++;
    _expiryTimer?.cancel();
    // Build 26 (desktop): adotar garante textura viva do monitor
    // deste quadrado, tamanho registrado no nucleo (quadro com
    // tamanho diferente e descartado la) e quadro completo ja.
    // No celular nao ha textura e nada muda.
    final ffiAdotada = _ffi;
    if (_isDesktop && ffiAdotada != null && !_closed) {
      // Build 31: adotar so assina a captura e pede quadro
      // completo, igual ao celular. Textura fora do quadrado.
      _requestDisplay(ffiAdotada);
      requestRefresh();
    }
    // Build 34: adotada volta para o ritmo de grade (100 ms)
    // até a célula mandar o modo dela com setPerfMode — quem
    // abre em tela grande/foco avisa e ganha ritmo cheio.
    setPerfMode(focused: false, visible: true);
    _startWatchdog();
    // Adotar sessão aquecida com imagem velha: quadro completo já,
    // sem esperar o vigia. Abrir o quad não pode mostrar foto
    // antiga como se fosse ao vivo.
    if (status.value == DvrCellStatus.connected) {
      final last = _lastFrameAt ?? firstImageAt;
      if (last == null ||
          DateTime.now().difference(last) >
              const Duration(milliseconds: 1500)) {
        revive();
      }
    }
  }

  void _startWatchdog() {
    _watchdogTimer?.cancel();
    _watchdogTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_closed || _adopters == 0) return;
      if (status.value != DvrCellStatus.connected) return;
      // Build 34: sessão escondida não revive. Antes o vigia
      // forçava quadro completo/keyframe a cada ~3 s por sessão,
      // inclusive nas escondidas (Offstage) — trabalho e banda
      // para ninguém ver, e a tela grande abria preta. Quem
      // voltar a ficar visível é adotado/muda de modo e o
      // revive da adoção cobre a imagem velha.
      if (!_mrPerfVisible && !_mrPerfFocused) return;
      final last = _lastFrameAt ?? firstImageAt;
      if (last == null) return;
      final age = DateTime.now().difference(last);
      // Build 34: prazos por modo. Foco (tela grande) revive
      // com 4 s sem quadro e forte com 10 s; grade visível só
      // com 12 s e forte com 30 s — quadrado de vigia não
      // precisa de keyframe a cada poucos segundos, e tela
      // parada de verdade continua ganhando a prova de vida,
      // só mais espaçada. O revive leve segue no-op com quadro
      // recente (< 1,2 s, ver revive).
      final reviveAge = _mrPerfFocused
          ? const Duration(seconds: 4)
          : const Duration(seconds: 12);
      final hardAge = _mrPerfFocused
          ? const Duration(seconds: 10)
          : const Duration(seconds: 30);
      if (age < reviveAge) return;
      final sinceRevive = _lastReviveAt == null
          ? const Duration(days: 1)
          : DateTime.now().difference(_lastReviveAt!);
      if (sinceRevive < const Duration(milliseconds: 2500)) return;
      // Sem quadro mesmo depois do quadro completo, até o prazo
      // forte: o problema não é tela parada, é assinatura/fluxo
      // travado — reassina a captura do monitor.
      revive(hard: age >= hardAge);
    });
  }

  /// Build 31: destrava o stream sem reconectar.
  ///
  /// 1. `nextRgba` limpa a marca "buffer válido não buscado" do
  ///    núcleo — com ela presa, todo quadro novo era descartado e
  ///    a tela congelava na última imagem.
  /// 2. Quadro completo (refresh) força keyframe do monitor.
  /// 3. No modo forte, reassina a captura do mesmo monitor
  ///    (switch + capture no núcleo, refresh no host), para o
  ///    caso de a assinatura ter caído na troca de monitor/foco.
  void revive({bool hard = false}) {
    final ffi = _ffi;
    if (ffi == null || _closed) return;
    if (status.value != DvrCellStatus.connected) return;
    // Build 33: revive leve NÃO mexe em stream vivo. Abrir em tela
    // cheia chamava revive() incondicional numa tela que estava ao
    // vivo no quadrado: releaseNextFrame + quadro completo no meio
    // da troca de lugar seguravam/apagavam a imagem e a tela grande
    // ficava preta "carregando". Quadro recente (< 1,2 s) é prova
    // de stream vivo — abrir grande é só mostrar maior, sem tocar
    // na sessão. Quem chama por travamento (vigia >= 3 s, adoção
    // > 1,5 s) continua revivendo; o modo forte sempre revive.
    if (!hard) {
      final last = _lastFrameAt ?? ffi.imageModel.lastFrameAt ?? firstImageAt;
      if (last != null &&
          DateTime.now().difference(last) <
              const Duration(milliseconds: 1200)) {
        return;
      }
    }
    _lastReviveAt = DateTime.now();
    debugPrint(
        'MR pool: revivendo stream $peerId monitor ${displayIndex + 1} hard=$hard');
    ffi.imageModel.releaseNextFrame(currentDisplay);
    if (hard) {
      bind.sessionSwitchDisplay(
        isDesktop: _isDesktop,
        sessionId: ffi.sessionId,
        value: Int32List.fromList([currentDisplay]),
      );
    }
    requestRefresh();
  }

  void _release() {
    if (_adopters > 0) _adopters--;
    if (_adopters == 0) _watchdogTimer?.cancel();
    if (_adopters == 0 && !_closed) {
      // Build 34: de volta ao pool sem adotante é sessão
      // escondida: ritmo de 500 ms até ser adotada de novo
      // (adotar volta para grade, a célula manda o foco).
      setPerfMode(focused: false, visible: false);
      // De volta ao pool: sem áudio enquanto espera (a qualidade
      // NÃO baixa — build 31, ver abaixo).
      // Build 30: se a barra de funções trocou o monitor, volta
      // para o monitor desta sessão antes de esperar no pool.
      if (currentDisplay != displayIndex) {
        switchDisplay(displayIndex);
      }
      final ffi = _ffi;
      if (ffi != null && status.value == DvrCellStatus.connected) {
        // Build 31: NÃO baixar para qualidade baixa ao devolver.
        // O QoS de vídeo do host é global e segue a qualidade mais
        // recente de qualquer conexão: a irmã devolvida em "baixa"
        // derrubava o bitrate da sessão principal e de todas as
        // telas (imagem parada). Só o áudio cala no pool.
        muteAudio();
      }
      _armExpiry(MrSessionPool.ttl);
    }
  }

  /// Quantos monitores o cliente tem (0 = ainda não sabe).
  int get displayCount => _ffi?.ffiModel.pi.displays.length ?? 0;

  /// Monitor que esta sessão está mostrando agora (pode ser outro
  /// que o [displayIndex] depois de trocar pela barra de funções).
  int get currentDisplay => _ffi?.ffiModel.pi.currentDisplay ?? displayIndex;

  /// Build 30: trocar de monitor pela barra de funções do Painel
  /// DVR (1/2/3), igual à sessão única. Direto no núcleo, sem mexer
  /// no estado compartilhado de monitor. Ao devolver ao pool a
  /// sessão volta sozinha para o monitor dela ([_release]), para o
  /// quad/grade reabrirem cada quadrado no seu monitor.
  void switchDisplay(int target) {
    final ffi = _ffi;
    if (ffi == null || _closed) return;
    final pi = ffi.ffiModel.pi;
    if (target < 0 || target >= pi.displays.length) return;
    if (target == pi.currentDisplay) {
      requestRefresh();
      return;
    }
    bind.sessionSwitchDisplay(
      isDesktop: _isDesktop,
      sessionId: ffi.sessionId,
      value: Int32List.fromList([target]),
    );
    pi.currentDisplay = target;
    unawaited(ffi.ffiModel.updateCurDisplay(ffi.sessionId));
    requestRefresh();
  }

  /// Build 30: pede o quadro completo agora. Abrir em tela cheia
  /// mudava a qualidade e a tela ficava preta esperando o próximo
  /// movimento no cliente; com o pedido, a imagem volta na hora.
  DateTime? _lastRefreshAt;

  void requestRefresh() {
    final ffi = _ffi;
    if (ffi == null || _closed) return;
    // Build 27: um quadro completo por vez. Abrir o quad pedia
    // refresh no pool, na pagina, no quadrado e no bind — 4
    // keyframes de monitor inteiro por quadrado ao mesmo tempo:
    // pesado e demorado. Pedido repetido em menos de 1,2 s e o
    // mesmo quadro, nao pede de novo.
    final now = DateTime.now();
    if (_lastRefreshAt != null &&
        now.difference(_lastRefreshAt!) <
            const Duration(milliseconds: 1200)) {
      return;
    }
    _lastRefreshAt = now;
    final pi = ffi.ffiModel.pi;
    final target = pi.currentDisplay >= 0 &&
            pi.currentDisplay < pi.displays.length
        ? pi.currentDisplay
        : displayIndex;
    unawaited(bind.sessionRefresh(sessionId: ffi.sessionId, display: target));
  }

  void setQuality(String quality) {
    final ffi = _ffi;
    if (ffi == null) return;
    // Build 31: irmã nunca pede qualidade baixa. O QoS do host é
    // um só para todas as conexões/monitores e vale a qualidade
    // mais recente: cada quadrado fora de foco pedindo "baixa"
    // (depois do quadrado em foco pedir "equilibrada") derrubava
    // o bitrate de tudo e a tela virava foto. Quem adapta o
    // bitrate à rede é o ABR do host, não o quadrado vizinho.
    // Sessão sem token (primeira do cliente na grade DVR) mantém
    // a política dela.
    var effective = quality;
    if (effective == kRemoteImageQualityLow &&
        _connToken != null &&
        _connToken!.isNotEmpty) {
      effective = kRemoteImageQualityBalanced;
    }
    if (_qualitySent == effective) return;
    _qualitySent = effective;
    bind.sessionSetImageQuality(sessionId: ffi.sessionId, value: effective);
  }

  void muteAudio() {
    final ffi = _ffi;
    if (ffi == null) return;
    final muted = bind.sessionGetToggleOptionSync(
      sessionId: ffi.sessionId,
      arg: 'disable-audio',
    );
    if (!muted) {
      bind.sessionToggleOption(
        sessionId: ffi.sessionId,
        value: 'disable-audio',
      );
      audioMutedByCell = true;
    }
  }

  void unmuteAudio() {
    final ffi = _ffi;
    // A irmã já nasce muda no login (build 28), mesmo sem a célula
    // ter mutado: quem decide é o estado real, não a bandeira.
    if (ffi == null) return;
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
    audioMutedByCell = false;
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    _expiryTimer?.cancel();
    _retryTimer?.cancel();
    _watchdogTimer?.cancel();
    _stopFfi();
    status.value = DvrCellStatus.idle;
    debugPrint('MR pool: sessão fechada $peerId monitor ${displayIndex + 1}');
  }
}

/// O pool em si: mapa cliente+monitor -> sessão.
class MrSessionPool {
  MrSessionPool._();

  /// Quanto tempo uma sessão aquecida espera adoção antes de fechar
  /// sozinha. Longo o bastante para abrir o quad com calma depois da
  /// principal; curto o bastante para não gastar relay à toa.
  static const Duration ttl = Duration(minutes: 10);
  // Build 29 (PC): grade até 8 — um cliente pode ocupar os 8
  // quadrados (físicos + virtuais). Celular segue 4 quadrados,
  // teto maior só não fecha irmã à toa.
  static const int maxPerPeer = 8;
  static const int maxTotal = 8;

  static final Map<String, MrWarmSession> _sessions = {};

  static String _key(String peerId, int displayIndex) =>
      '${peerId.replaceAll(' ', '')}#$displayIndex';

  /// Aquece os monitores de um cliente cuja sessão principal já está
  /// autorizada e viva. [connToken] é o token da principal (prova de
  /// irmã + rota conhecida). Sem token não aquece nada: pré-conexão
  /// nunca pode virar pedido de senha/aceite escondido no cliente.
  static void prewarm({
    required String peerId,
    required int displayCount,
    required String? connToken,
  }) {
    if (connToken == null || connToken.isEmpty) return;
    // Build 29: guarda o token fresco da principal. A reconexão de
    // uma irmã lê daqui primeiro; sem isto ela reusava o token da
    // abertura anterior (rota velha) ou o token com que nasceu.
    MrSiblingTokens.remember(peerId, connToken);
    final count = displayCount < 1
        ? 1
        : (displayCount > maxPerPeer ? maxPerPeer : displayCount);
    // Build 27 (desktop): escalona as irmas 700 ms uma da outra.
    // Tres logins + tres keyframes de monitor inteiro no mesmo
    // instante da primeira imagem da principal deixavam o
    // programa pesado e a sessao normal lenta de escrever.
    // Celular igual a antes (grade viva aprovada, sem mexer).
    for (var display = 0; display < count; display++) {
      if (MrWarmSession._isDesktop && display > 0) {
        final d = display;
        Timer(Duration(milliseconds: 700 * d), () {
          _ensure(peerId, d, connToken);
        });
      } else {
        _ensure(peerId, display, connToken);
      }
    }
  }

  /// Pega a sessão daquele monitor: a aquecida, se existir (imagem
  /// pronta ou a caminho), ou uma nova nascendo agora. Quem pega
  /// adota e deve devolver com [release] ao fechar a célula.
  static MrWarmSession acquire({
    required String peerId,
    required int displayIndex,
    String? connToken,
  }) {
    final session =
        _ensure(peerId, displayIndex, connToken, freshIfFailed: true);
    session._adopt();
    return session;
  }

  static MrWarmSession _ensure(
    String peerId,
    int displayIndex,
    String? connToken, {
    bool freshIfFailed = false,
  }) {
    final key = _key(peerId, displayIndex);
    final existing = _sessions[key];
    final hasToken = connToken != null && connToken.isNotEmpty;
    final existingFailed = existing != null &&
        (existing.status.value == DvrCellStatus.error ||
            existing.status.value == DvrCellStatus.noProgress);
    // Build 29: sessão que nasceu SEM token (grade DVR aberta antes
    // da principal, por exemplo) e ainda não conectou não pode ser
    // adotada pelo quad/pré-aquecimento como se fosse irmã: ela está
    // esperando senha/aceite por conta própria. Com token fresco na
    // mão e ninguém adotando, troca por uma irmã de verdade. Sessão
    // já conectada fica (imagem pronta, autorização já passou).
    final existingWithoutToken = existing != null &&
        hasToken &&
        existing.status.value != DvrCellStatus.connected &&
        (existing._connToken == null || existing._connToken!.isEmpty);
    if (existing != null &&
        !existing.closed &&
        existing._adopters == 0 &&
        ((freshIfFailed && existingFailed) ||
            (hasToken && existingFailed) ||
            existingWithoutToken)) {
      // Aquecida que morreu no caminho (ou nasceu sem token): quem
      // abre o quad agora ganha uma tentativa nova na hora, não a
      // tela de erro/espera da aquecida.
      _sessions.remove(key);
      existing._close();
    } else if (existing != null && !existing.closed) {
      // Já viva/aquecendo: não reinicia. Só renova a espera se ainda
      // ninguém adotou (pré-aquecimento repetido não derruba nada).
      if (existing._adopters == 0 &&
          existing.status.value != DvrCellStatus.error &&
          existing.status.value != DvrCellStatus.noProgress) {
        existing._armExpiry(ttl);
      }
      return existing;
    }
    _makeRoom(peerId);
    final session = MrWarmSession._(peerId.replaceAll(' ', ''), displayIndex);
    _sessions[key] = session;
    session._armExpiry(ttl);
    session._start(connToken ?? MrSiblingTokens.forPeer(peerId));
    return session;
  }

  /// Teto do pool: fecha a sessão não adotada mais antiga (de outro
  /// cliente primeiro) para caber a nova. Adotada nunca é fechada.
  static void _makeRoom(String peerId) {
    final clean = peerId.replaceAll(' ', '');
    bool overPerPeer() =>
        _sessions.values.where((s) => s.peerId == clean).length >= maxPerPeer;
    bool overTotal() => _sessions.length >= maxTotal;
    while (overPerPeer() || overTotal()) {
      final candidates = _sessions.values
          .where((s) => s._adopters == 0)
          .toList()
        ..sort((a, b) {
          // Outro cliente sai antes do cliente atual.
          final aOther = a.peerId != clean ? 0 : 1;
          final bOther = b.peerId != clean ? 0 : 1;
          return aOther.compareTo(bOther);
        });
      if (candidates.isEmpty) return; // tudo adotado: teto é brando
      final victim = candidates.first;
      _sessions.remove(_key(victim.peerId, victim.displayIndex));
      victim._close();
    }
  }

  /// Devolve a sessão ao pool (fechar quad/grade). Ela continua viva
  /// e pronta até o TTL; reabrir adota a mesma.
  static void release(MrWarmSession? session) {
    session?._release();
  }

  /// Fecha de verdade (esvaziar quadrado, desconectar quadro,
  /// "Tentar de novo"): não volta ao pool.
  static void close(MrWarmSession? session) {
    if (session == null) return;
    _sessions.remove(_key(session.peerId, session.displayIndex));
    session._close();
  }

  /// Sessão principal fechou: fecha todas as irmãs daquele cliente na
  /// hora (autorização herdada não sobrevive à principal).
  static void closePeer(String peerId) {
    final clean = peerId.replaceAll(' ', '');
    final mine =
        _sessions.values.where((s) => s.peerId == clean).toList();
    for (final session in mine) {
      _sessions.remove(_key(session.peerId, session.displayIndex));
      session._close();
    }
    MrSiblingTokens.forget(peerId);
  }

  /// Build 23: quadro completo ja em todas as sessoes vivas
  /// deste cliente (botao Configuracoes do quad desktop).
  static void refreshPeer(String peerId) {
    final clean = peerId.replaceAll(' ', '');
    for (final session in _sessions.values) {
      if (session.peerId == clean && !session.closed) {
        session.revive(hard: true);
        session.requestRefresh();
      }
    }
  }

  static void closeAll() {
    final all = _sessions.values.toList();
    _sessions.clear();
    for (final session in all) {
      session._close();
    }
  }

  static void _expire(MrWarmSession session) {
    _sessions.remove(_key(session.peerId, session.displayIndex));
    session._close();
  }
}
