// Caminho no repositório: flutter/lib/desktop/widgets/dvr_cell.dart
// Painel DVR do MR Acesso Remoto — fase 1.
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/dvr_client_registry.dart';
import '../../models/dvr_model.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../pages/remote_page.dart';
import '../widgets/remote_toolbar.dart';

/// Um quadro da grade do painel DVR.
///
/// Embute um [RemotePage] completo (a mesma tela de sessão que já existe),
/// com a sua própria sessão, e uma mini-barra em cima (nome da loja, ID,
/// estado, botões de tela cheia / som / arquivos / desconectar).
///
/// O mouse livre funciona assim: o [RemotePage] já ativa a entrada quando
/// o mouse entra na imagem (enterView) e a desliga quando o foco muda de
/// quadro. Este quadro só marca qual é o quadro ativo no [DvrModel]
/// (borda dourada) e deixa o [RemotePage] fazer o resto. Quando o mouse
/// sai da grade toda, o último quadro fica com o foco até outro quadro o
/// tomar — o teclado nunca fica sem dono no meio da grade.
///
/// O toque ativa o quadro como o hover do mouse (tocar no quadro). Tocar,
/// segurar e arrastar para mover arquivos é a fase 2 e não entra aqui.
///
/// A senha nunca aparece neste quadro: quando a senha guardada falha, o
/// próprio [RemotePage] mostra o diálogo de senha dentro do quadro. O
/// estado "Pedindo senha" não tem um sinal próprio para observar na fase 1
/// (ver PLANO-FASE1.md) — o quadro mostra "Conectando…" até a imagem
/// chegar, e o diálogo de senha aparece por cima dele.
class DvrCell extends StatefulWidget {
  final DvrClient client;
  final DvrSlot slot;
  final DvrModel model;

  const DvrCell({
    Key? key,
    required this.client,
    required this.slot,
    required this.model,
  }) : super(key: key);

  @override
  State<DvrCell> createState() => _DvrCellState();
}

class _DvrCellState extends State<DvrCell> {
  GlobalKey _remotePageKey = GlobalKey();
  FFI? _ffi;
  Timer? _clockTimer;
  Timer? _progressTimer;
  Worker? _activeWorker;
  final Rx<DvrCellStatus> _status = DvrCellStatus.idle.obs;
  final RxString _sessionTime = ''.obs;
  DateTime? _firstImageAt;
  bool _qualityApplied = false;
  bool _audioMutedByDvr = false;

  DvrModel get _model => widget.model;
  DvrClient get _client => widget.client;

  @override
  void initState() {
    super.initState();
    if (widget.slot.mounted) {
      _status.value = DvrCellStatus.connecting;
      _startProgressWatch();
    }
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_firstImageAt != null && mounted) {
        final elapsed = DateTime.now().difference(_firstImageAt!);
        _sessionTime.value = _formatDuration(elapsed);
      }
    });
    // O som segue o quadro ativo: quando o mouse muda de quadro, o quadro
    // que ficou para trás cala e o quadro ativo volta a falar.
    _activeWorker = ever<String?>(_model.activeCellId, (id) {
      final ffi = _ffi;
      if (ffi == null || !mounted) return;
      if (_status.value != DvrCellStatus.connected) return;
      if (id == _client.id) {
        _unmuteAudio(ffi);
      } else {
        _muteAudio(ffi);
      }
    });
  }

  @override
  void didUpdateWidget(DvrCell oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasMounted = oldWidget.slot.mounted;
    final isMounted = widget.slot.mounted;
    final nonceChanged =
        widget.slot.sessionNonce != oldWidget.slot.sessionNonce;
    if (!isMounted && wasMounted) {
      // Sessão desmontada: volta ao estado parado.
      _status.value = DvrCellStatus.idle;
      _progressTimer?.cancel();
      _progressTimer = null;
      _ffi = null;
      _firstImageAt = null;
      _sessionTime.value = '';
      _model.setCellConnected(_client.id, false);
    } else if (isMounted && (!wasMounted || nonceChanged)) {
      // Sessão montada ou reiniciada ("Tentar de novo").
      if (nonceChanged) {
        _remotePageKey = GlobalKey();
        _ffi = null;
      }
      _firstImageAt = null;
      _sessionTime.value = '';
      _qualityApplied = false;
      _audioMutedByDvr = false;
      _status.value = DvrCellStatus.connecting;
      _startProgressWatch();
    }
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _progressTimer?.cancel();
    _activeWorker?.dispose();
    super.dispose();
  }

  void _startProgressWatch() {
    _progressTimer?.cancel();
    _progressTimer = Timer(const Duration(seconds: 60), () {
      if (!mounted) return;
      if (_status.value == DvrCellStatus.connecting) {
        _status.value = DvrCellStatus.noProgress;
      }
    });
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

  /// Pega o FFI do RemotePage depois do primeiro quadro e aplica a
  /// política do painel: qualidade baixa quando há muitos quadros ao vivo,
  /// áudio desligado nos quadros que não estão ativos e modo de mouse
  /// relativo sempre desligado na grade.
  void _bindFfi() {
    if (_ffi != null) return;
    final pageWidget = _remotePageKey.currentWidget;
    if (pageWidget is! RemotePage) return;
    final ffi = pageWidget.ffi;
    _ffi = ffi;
    // Quadrado da grade: monitor fixo, nunca segue cursor/janela do
    // cliente (mesma trava do quad e do celular, build 25).
    ffi.ffiModel.mrFixedDisplay = true;
    ffi.imageModel.addCallbackOnFirstImage((String peerId) {
      MrSiblingTokens.remember(
          _client.id, bind.sessionGetConnToken(sessionId: ffi.sessionId));
      if (!mounted) return;
      _firstImageAt = DateTime.now();
      _status.value = DvrCellStatus.connected;
      _progressTimer?.cancel();
      _model.setCellConnected(_client.id, true);
      _applyCellPolicy(ffi);
    });
  }

  void _applyCellPolicy(FFI ffi) {
    // Mouse relativo travado não existe na grade (só na tela cheia).
    if (ffi.inputModel.relativeMouseMode.value) {
      ffi.inputModel.setRelativeMouseMode(false);
    }
    // Com muitos quadros ao vivo, a imagem nasce em qualidade baixa para
    // o notebook aguentar. O técnico pode subir a qualidade depois.
    if (!_qualityApplied && _model.connectedCount > 4) {
      _qualityApplied = true;
      bind.sessionSetImageQuality(
        sessionId: ffi.sessionId,
        value: kRemoteImageQualityLow,
      );
    }
    // Áudio desligado por padrão: 8 sons ao mesmo tempo não dão para ouvir.
    if (_model.activeCellId.value != _client.id) {
      _muteAudio(ffi);
    }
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

  Future<void> _onFilesButton() async {
    await connect(context, _client.id, isFileTransfer: true);
  }

  void _onSoundButton() {
    final ffi = _ffi;
    if (ffi == null) return;
    final muted = bind.sessionGetToggleOptionSync(
      sessionId: ffi.sessionId,
      arg: 'disable-audio',
    );
    bind.sessionToggleOption(
      sessionId: ffi.sessionId,
      value: 'disable-audio',
    );
    // Quem manda no som agora é o técnico, não o painel.
    _audioMutedByDvr = false;
    showToast(muted ? 'Som ligado' : 'Som desligado');
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final active = _model.activeCellId.value == _client.id;
      final borderColor = active
          ? MyTheme.accent
          : Colors.grey.withOpacity(0.4);
      final borderWidth = active ? 2.0 : 1.0;
      return MouseRegion(
        onEnter: (_) {
          _model.setActiveCell(_client.id);
          final ffi = _ffi;
          if (ffi != null) _unmuteAudio(ffi);
        },
        onExit: (_) {
          // Não desliga aqui: o próximo quadro liga-se ao entrar. Se o
          // mouse sair da grade toda, o foco fica no último quadro.
        },
        child: Listener(
          onPointerDown: (event) {
            // Toque: tocar ativa o quadro como o hover do mouse.
            if (event.kind == ui.PointerDeviceKind.touch) {
              _model.setActiveCell(_client.id);
            }
          },
          child: GestureDetector(
            onDoubleTap: () => _model.toggleFocusedCell(_client.id),
            child: Container(
              decoration: BoxDecoration(
                color: Colors.black,
                border: Border.all(color: borderColor, width: borderWidth),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Column(
                children: [
                  _buildMiniBar(context),
                  Expanded(child: _buildBody(context)),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }

  Widget _miniBarButton(
    IconData icon,
    String tooltip,
    VoidCallback onPressed,
  ) {
    return IconButton(
      icon: Icon(icon, size: 18, color: Colors.white70),
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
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
        case DvrCellStatus.needsPassword:
          color = const Color.fromARGB(255, 224, 79, 95);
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

  Widget _buildMiniBar(BuildContext context) {
    return Container(
      color: const Color(0xFF1A1A1A),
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
                fontSize: 13,
                fontWeight: FontWeight.bold,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Text(
            _client.displayId,
            style: TextStyle(color: Colors.grey[400], fontSize: 12),
          ),
          Obx(() => _sessionTime.value.isEmpty
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(
                    _sessionTime.value,
                    style: TextStyle(color: Colors.grey[400], fontSize: 12),
                  ),
                )),
          const SizedBox(width: 4),
          _miniBarButton(
            Icons.fullscreen,
            'Tela cheia',
            () => _model.toggleFocusedCell(_client.id),
          ),
          _miniBarButton(Icons.volume_up, 'Som', _onSoundButton),
          _miniBarButton(Icons.folder_open, 'Arquivos', _onFilesButton),
          _miniBarButton(
            Icons.close,
            'Desconectar',
            () => _model.disconnectClient(_client.id),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    return Obx(() {
            // A sessão vive no RemotePage: ele tem de estar montado desde que o
      // quadro está na grade, senão a primeira imagem nunca chega e o estado
      // nunca sai de "Conectando…". O estado só decide o que fica por cima.
      if (widget.slot.mounted) {
        // Sessão continua montada mesmo demorando: desmontar o
        // RemotePage fecharia a sessão (e o diálogo de senha dentro
        // do quadro). O aviso é uma faixa por cima e some sozinho
        // quando a imagem chega.
        return Stack(
          children: [
            Positioned.fill(child: _buildRemotePage()),
            if (_status.value == DvrCellStatus.noProgress)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  color: Colors.black.withOpacity(0.85),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 8),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Demorando para conectar… confira se o '
                          'computador do cliente está ligado.',
                          style:
                              TextStyle(color: Colors.white, fontSize: 13),
                        ),
                      ),
                      TextButton(
                        onPressed: () => _model.connectClient(_client),
                        child: const Text('Tentar de novo'),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      }
      switch (_status.value) {
        case DvrCellStatus.connected:
          if (!widget.slot.mounted) return _buildIdleBody();
          return _buildRemotePage();
        case DvrCellStatus.connecting:
          return _buildStateBody(
            'Conectando a ${_client.name}…',
            showProgress: true,
          );
        case DvrCellStatus.noProgress:
        case DvrCellStatus.error:
        case DvrCellStatus.needsPassword:
          return _buildStateBody(
            'Não conectou',
            actionLabel: 'Tentar de novo',
            onAction: () => _model.connectClient(_client),
          );
        case DvrCellStatus.idle:
          return _buildIdleBody();
      }
    });
  }

  Widget _buildRemotePage() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _bindFfi());
    return RemotePage(
      key: _remotePageKey,
      id: _client.id,
      toolbarState: ToolbarState(),
      embedded: true,
      connToken: MrSiblingTokens.forPeer(_client.id),
    );
  }

  Widget _buildStateBody(
    String text, {
    bool showProgress = false,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    return Container(
      color: Colors.black,
      child: Stack(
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
                ),
                const SizedBox(height: 4),
                Text(
                  text,
                  style: TextStyle(color: Colors.grey[400], fontSize: 13),
                ),
                if (showProgress) ...[
                  const SizedBox(height: 12),
                  const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: MyTheme.accent,
                    ),
                  ),
                ],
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
        ],
      ),
    );
  }

  Widget _buildIdleBody() {
    return _buildStateBody(
      'Desconectado',
      actionLabel: 'Conectar',
      onAction: () => _model.connectClient(_client),
    );
  }
}
