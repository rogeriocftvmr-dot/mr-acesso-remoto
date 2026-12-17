// Caminho no repositório: flutter/lib/models/mr_session_pool.dart
// MR Acesso Remoto (build 28) — conexão quase instantânea.
//
// Pool de sessões irmãs aquecidas. Quando a sessão principal de um
// cliente recebe a primeira imagem, as sessões dos monitores dele
// (as mesmas que o quad vai usar) já nascem em segundo plano, em
// qualidade baixa e sem áudio, herdando a autorização da principal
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
  bool audioMutedByCell = false;

  /// A célula adotante registra aqui o que fazer na primeira imagem
  /// (política de qualidade/áudio do foco). Sessão já com imagem não
  /// chama de novo: quem adota aplica a política na hora.
  void Function()? onFirstImageExtra;

  int _attempts = 0;
  bool _displayRequested = false;
  bool _refreshRequested = false;
  bool _closed = false;
  bool get closed => _closed;
  int _adopters = 0;
  Timer? _progressTimer;
  Timer? _retryTimer;
  Timer? _refreshTimer;
  Timer? _expiryTimer;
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
    status.value = DvrCellStatus.connecting;
    waitText.value = null;
    firstImageAt = null;
    audioMutedByCell = false;
    _displayRequested = false;
    _refreshRequested = false;
    cellError.value = null;
    wrongPassword = false;
    final ffi = FFI(Uuid().v4obj());
    _ffi = ffi;
    // Sessão de quadrado/pool: transitória. Não grava configuração do
    // cliente (qualidade, áudio, tela) por cima da sessão principal.
    ffi.mrTransient = true;
    ffi.ffiModel.mrCellMsgBoxHandler = _handleMsgBox;
    ffi.ffiModel.mrFixedDisplay = true;
    ffi.ffiModel.updateEventListener(ffi.sessionId, peerId);
    ffi.imageModel.addCallbackOnFirstImage((String id) {
      if (_closed || _ffi != ffi) return;
      debugPrint('MR pool: primeira imagem $peerId monitor ${displayIndex + 1}');
      firstImageAt = DateTime.now();
      waitText.value = null;
      status.value = DvrCellStatus.connected;
      _attempts = 0;
      _retryTimer?.cancel();
      _progressTimer?.cancel();
      _refreshTimer?.cancel();
      // Já autorizada: o token dela serve para a próxima irmã.
      MrSiblingTokens.remember(
        peerId,
        bind.sessionGetConnToken(sessionId: ffi.sessionId),
      );
      _requestDisplay(ffi);
      onFirstImageExtra?.call();
    });
    _peerInfoWorker = ever<bool>(ffi.ffiModel.pi.isSet, (_) {
      if (!_closed && _ffi == ffi) _onPeerInfo(ffi);
    });
    _displaysWorker = ever<int>(ffi.ffiModel.pi.displaysCount, (_) {
      if (!_closed && _ffi == ffi) _requestDisplay(ffi);
    });
    if (ffi.ffiModel.pi.isSet.value) _onPeerInfo(ffi);
    ffi.start(peerId, connToken: connToken);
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
      final target = displayIndex < pi.displays.length
          ? displayIndex
          : (pi.displays.isEmpty ? 0 : pi.displays.length - 1);
      unawaited(bind.sessionRefresh(sessionId: ffi.sessionId, display: target));
    });
  }

  /// Pede o monitor desta sessão. Só marca como pedido depois da
  /// primeira imagem (pedir antes do login pode ser descartado).
  void _requestDisplay(FFI ffi) {
    if (_displayRequested) return;
    final pi = ffi.ffiModel.pi;
    if (!pi.isSet.value || pi.displays.isEmpty) return;
    final wanted = displayIndex;
    if (wanted == pi.currentDisplay && firstImageAt != null) {
      _displayRequested = true;
      return;
    }
    final target =
        wanted < pi.displays.length ? wanted : pi.displays.length - 1;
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
    if (_closed || _attempts >= 6) return false;
    _attempts++;
    waitText.value = 'Reconectando sozinho… tentativa $_attempts de 6';
    status.value = DvrCellStatus.connecting;
    _progressTimer?.cancel();
    _retryTimer?.cancel();
    final esperaMs = [400, 1000, 2000, 3000, 5000, 8000][_attempts - 1];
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
  void _armProgressTimer(FFI ffi) {
    _progressTimer?.cancel();
    _progressTimer = Timer(const Duration(seconds: 15), () {
      if (_closed || _ffi != ffi) return;
      if (status.value == DvrCellStatus.connecting && !_autoRetry()) {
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
    _refreshTimer?.cancel();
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
  }

  void _release() {
    if (_adopters > 0) _adopters--;
    if (_adopters == 0 && !_closed) {
      // De volta ao pool: qualidade baixa e sem áudio enquanto espera
      // (a célula em tela cheia tinha subido os dois).
      // Build 30: se a barra de funções trocou o monitor, volta
      // para o monitor desta sessão antes de esperar no pool.
      if (currentDisplay != displayIndex) {
        switchDisplay(displayIndex);
      }
      final ffi = _ffi;
      if (ffi != null && status.value == DvrCellStatus.connected) {
        bind.sessionSetImageQuality(
          sessionId: ffi.sessionId,
          value: kRemoteImageQualityLow,
        );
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
  void requestRefresh() {
    final ffi = _ffi;
    if (ffi == null || _closed) return;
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
    bind.sessionSetImageQuality(sessionId: ffi.sessionId, value: quality);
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
  static const int maxPerPeer = 4;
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
    // Todos ao mesmo tempo, sem escalonar: cada irmã vai direto pela
    // rota que a principal já provou (relay ou direto).
    for (var display = 0; display < count; display++) {
      _ensure(peerId, display, connToken);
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
