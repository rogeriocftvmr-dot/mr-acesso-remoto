// Caminho no repositório: flutter/lib/desktop/widgets/quad_cell_desktop.dart
// Quad 2x2 do PC — MR Acesso Remoto (preparado em 16/12/2026, sem publicar).
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
//
// Um quadrado do quad fixo 2x2 do PC. É o irmão desktop do quad do
// celular (mobile/widgets/quad_cell.dart) e reaproveita a receita do
// quadro da grade DVR (desktop/widgets/dvr_cell.dart): RemotePage
// embutido com sessão própria, mini-barra, som segue o mouse, 2 cliques
// amplia/volta sem reconectar (quem preserva a sessão é a GlobalKey na
// página + Offstage nos quadrados escondidos, igual ao Painel DVR).
//
// Diferenças para o DvrCell (por isso arquivo novo, e não reuso direto):
// - o quadrado é um QuadSlotSpec (cliente + MONITOR), não um cliente do
//   cadastro: o mesmo cliente pode ocupar 2-3 quadrados, um por monitor.
//   No DvrModel a chave do quadro é o ID do cliente — monitores do mesmo
//   cliente colidiriam. Aqui a chave é o índice do quadrado.
// - a sessão nasce já no monitor do quadrado (RemotePage(display: ...))
//   e com mrFixedDisplay ligado: nunca segue cursor/janela do cliente
//   para outro monitor (mesma trava da build 25 no celular; o DvrCell
//   do PC ainda não liga essa trava — ver patch-09).
// - imagem contain sem esticar: o estilo "adaptive" do núcleo escala
//   mantendo a proporção (letterbox). Quadrado não força estilo novo;
//   se o técnico tiver "original" gravado para aquele cliente, o teste
//   no PC real decide se força adaptive aqui (ver patch-09).
// - mouse preso no quadrado: eventos fora do quadrado não chegam a esta
//   sessão (Listener do próprio RemotePage); durante arrasto com botão
//   apertado, a posição é presa na borda do monitor pelo clamp do
//   patch-09 (input_model.dart, sessões mrFixedDisplay).
import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/dvr_model.dart';
import '../../models/model.dart';
import '../../models/mr_session_pool.dart';
import '../../models/platform_model.dart';
import '../../models/quad_model.dart';
import '../../models/quad_transfer.dart';
import '../../common/widgets/quad_transfer_sheet.dart';
import 'package:flutter_hbb/desktop/pages/remote_page.dart'
    as desktop_remote;
import '../widgets/remote_toolbar.dart';

class QuadCellDesktop extends StatefulWidget {
  final int index;
  final QuadSlotSpec spec;
  final QuadModel model;

  /// Toque no botão "trocar" da mini-barra (abre a folha de escolha).
  final VoidCallback onChange;

  /// Build 23: token fresco da sessao principal que abriu o quad.
  /// Antes o quadrado tentava adivinhar pelo gFFI global (que no
  /// desktop pode ser outra sessao/aba) e caia sem token: irma
  /// nascia pedindo aceite/senha sozinha e ficava em Conectando
  /// com o PC ligado. Quem abre o quad passa o token direto.
  final String? connToken;

  const QuadCellDesktop({
    Key? key,
    required this.index,
    required this.spec,
    required this.model,
    required this.onChange,
    this.connToken,
  }) : super(key: key);

  @override
  State<QuadCellDesktop> createState() => _QuadCellDesktopState();
}

class _QuadCellDesktopState extends State<QuadCellDesktop> {
  /// Build 23: uma GlobalKey por sessao do pool. A chave unica
  /// antiga prendia o RemotePage ao FFI da primeira tentativa:
  /// quando o pool reconectava e trocava o FFI, a pagina continuava
  /// mostrando a sessao morta e o quadrado ficava em Conectando
  /// para sempre, mesmo com a sessao nova ja com imagem.
  final Map<String, GlobalKey> _pageKeys = {};
  FFI? _ffi;
  Timer? _progressTimer;
  Worker? _selectedWorker;
  Worker? _focusedWorker;
  Worker? _entryWorker;
  final Rx<DvrCellStatus> _status = DvrCellStatus.connecting.obs;
  bool _audioMutedByQuad = false;
  bool _everHadImage = false;
  MrWarmSession? _entry;
  Timer? _refreshTimer;

  QuadModel get _model => widget.model;
  QuadSlotSpec get _spec => widget.spec;
  bool get _isSelected => _model.selectedIndex.value == widget.index;
  bool get _isFocused => _model.focusedIndex.value == widget.index;

  @override
  void initState() {
    super.initState();
    // Build 28: quadrado registrado no coordenador de transferência
    // (copiar daqui / colar aqui / enviar para todos / arrastar).
    MrQuadTransferHub.instance.registerCell(MrQuadCellRef(
      index: widget.index,
      label: _spec.label,
      peerId: _spec.peerId,
      ffi: () => _ffi,
      connected: () => _status.value == DvrCellStatus.connected,
    ));
    // Build 22: adota sessao aquecida do pool (pre-aquecida ao
    // abrir a sessao principal). Sem aquecida, nasce agora pelo
    // mesmo caminho, com token irmao — nunca pede aceite de novo.
    // Build 25: adquirir a sessao nunca derruba o quad inteiro.
    // Se o pool/nucleo falhar num quadrado, a pagina do quad abre
    // mesmo assim (barra Tela 1/2/3 Quad Configuracoes visivel) e
    // este quadrado tenta de novo sozinho.
    try {
      _entry = MrSessionPool.acquire(
        peerId: _spec.peerId,
        displayIndex: _spec.displayIndex,
        connToken: _siblingToken(),
      );
    } catch (e, st) {
      debugPrint('MR quad: acquire falhou no quadrado ${widget.index}: $e\n$st');
      _entry = null;
      _status.value = DvrCellStatus.connecting;
      _refreshTimer = Timer(const Duration(seconds: 2), () {
        if (!mounted || _entry != null) return;
        try {
          _entry = MrSessionPool.acquire(
            peerId: _spec.peerId,
            displayIndex: _spec.displayIndex,
            connToken: _siblingToken(),
          );
          _status.value = _entry!.status.value;
          _entryWorker = ever<DvrCellStatus>(_entry!.status, (st) {
            if (!mounted) return;
            if (_entry!.everHadImage) _everHadImage = true;
            _status.value = st;
            WidgetsBinding.instance.addPostFrameCallback((_) => _bindFfi());
            setState(() {});
          });
          setState(() {});
        } catch (e) {
          debugPrint('MR quad: acquire de novo falhou: $e');
        }
      });
      return;
    }
    // Estado real da sessao adotada ja na abertura: com imagem
    // entra conectado, sem passar por Conectando.
    _status.value = _entry!.status.value;
    if (_entry!.everHadImage ||
        _entry!.status.value == DvrCellStatus.connected) {
      _everHadImage = true;
      _status.value = DvrCellStatus.connected;
    }
    // Reconexao do pool troca o FFI: remonta a pagina com o novo.
    _entryWorker = ever<DvrCellStatus>(_entry!.status, (st) {
      if (!mounted) return;
      if (_entry!.everHadImage) _everHadImage = true;
      _status.value = st;
      if (st == DvrCellStatus.connected) _progressTimer?.cancel();
      // Pool trocou o FFI (reconexao): religar neste quadrado ja.
      WidgetsBinding.instance.addPostFrameCallback((_) => _bindFfi());
      setState(() {});
    });
    _startProgressWatch();
    // O som segue o quadrado selecionado (mouse em cima), igual à grade
    // DVR: quem ficou para trás cala, o selecionado volta a falar.
    _selectedWorker = ever<int?>(_model.selectedIndex, (selected) {
      final ffi = _ffi;
      if (ffi == null || !mounted) return;
      if (_status.value != DvrCellStatus.connected) return;
      if (selected == widget.index) {
        _unmuteAudio(ffi);
      } else {
        _muteAudio(ffi);
      }
    });
    // Build 27: ritmo segue o foco de verdade. Antes setPerfMode
    // so era chamado no bind: quadrado escondido em Offstage
    // decodificava visivel para sempre e o ampliado nao ganhava
    // ritmo cheio — pesado. Escondido = ritmo de pool.
    _focusedWorker = ever<int?>(_model.focusedIndex, (focused) {
      _entry?.setPerfMode(
        focused: focused == widget.index,
        visible: focused == null || focused == widget.index,
      );
    });
  }

  @override
  void dispose() {
    MrQuadTransferHub.instance.unregisterCell(widget.index);
    _progressTimer?.cancel();
    _selectedWorker?.dispose();
    _focusedWorker?.dispose();
    _entryWorker?.dispose();
    _refreshTimer?.cancel();
    // Devolve viva ao pool: reabrir o quad adota a mesma.
    MrSessionPool.release(_entry);
    super.dispose();
  }

  void _startProgressWatch() {
    // Build 24: sem prazo manual no quadrado. Quem vigia e o
    // pool, que reconecta sozinho enquanto o quadrado estiver
    // aberto; o aviso de cliente desligado com Tentar de novo
    // aparecia com o PC ligado e as 3 telas vivas.
    _progressTimer?.cancel();
  }

  /// Pega o FFI do RemotePage depois do primeiro quadro e aplica a
  /// política do quadrado: monitor fixo, mouse relativo desligado,
  /// qualidade baixa fora do quadrado ampliado e som só no selecionado.
  void _bindFfi() {
    final ffi = _entry?.ffi;
    if (ffi == null || !mounted) return;
    // Build 23: religar quando o pool troca o FFI. Antes
    // "if (_ffi != null) return" prendia o quadrado na sessao
    // morta da primeira tentativa.
    if (_ffi == ffi) return;
    _refreshTimer?.cancel();
    _ffi = ffi;
    // Build 26: quadro ja chegou (textura desktop conta) =
    // imagem viva, veu sai mesmo se o status atrasou.
    if (ffi.imageModel.frameCount > 0) {
      _everHadImage = true;
      _status.value = DvrCellStatus.connected;
    }
    if (_entry!.everHadImage ||
        _entry!.status.value == DvrCellStatus.connected) {
      _everHadImage = true;
      _status.value = DvrCellStatus.connected;
      _progressTimer?.cancel();
    }
    // Quadrado fixo: nunca segue cursor/janela do cliente para outro
    // monitor. Também é a marca que o clamp do mouse lê (patch-09).
    ffi.ffiModel.mrFixedDisplay = true;
    _entry?.setPerfMode(focused: _isFocused, visible: true);
    if (_entry?.everHadImage ?? false) {
      _everHadImage = true;
      _status.value = DvrCellStatus.connected;
      _progressTimer?.cancel();
    }
    // Build 21: politica ANTES da primeira imagem. Antes qualidade
    // equilibrada + refresh so eram aplicados depois que a imagem
    // chegava (_applyCellPolicy no callback) — o quadrado nascia
    // com o padrao herdado e ficava preto/demorado no notebook.
    bind.sessionSetImageQuality(
        sessionId: ffi.sessionId, value: kRemoteImageQualityBalanced);
    // Build 27: textura/tamanho/rearme ja foram garantidos ao
    // adotar (pool) e ao montar a pagina. Repetir aqui + refresh
    // a cada 2 s por 15 vezes em 3 quadrados era tempestade de
    // keyframe: pesado, demorado, host engasgado. Um quadro
    // completo pelo pool (com freio de repeticao) e, se a
    // primeira imagem nao veio, so mais dois pedidos espacados.
    _entry?.requestRefresh();
    var tentativas = 0;
    _refreshTimer = Timer.periodic(const Duration(seconds: 6), (t) {
      tentativas++;
      if (_ffi != ffi) {
        t.cancel();
        return;
      }
      if (_everHadImage || !mounted || tentativas > 2) {
        t.cancel();
        return;
      }
      _entry?.requestRefresh();
    });
    ffi.imageModel.addCallbackOnFirstImage((String peerId) {
      MrSiblingTokens.remember(
          _spec.peerId, bind.sessionGetConnToken(sessionId: ffi.sessionId));
      _everHadImage = true;
      _refreshTimer?.cancel();
      if (!mounted) return;
      _status.value = DvrCellStatus.connected;
      _progressTimer?.cancel();
      _applyCellPolicy(ffi);
    });
  }

  void _applyCellPolicy(FFI ffi) {
    if (ffi.inputModel.relativeMouseMode.value) {
      ffi.inputModel.setRelativeMouseMode(false);
    }
    // Build 39: NUNCA qualidade baixa (envenena QoS global do
    // host, quadrados pretos no PC — causa da build 31 no celular).
    bind.sessionSetImageQuality(
        sessionId: ffi.sessionId, value: kRemoteImageQualityBalanced);
    bind.sessionRefresh(sessionId: ffi.sessionId, display: _spec.displayIndex);
    if (!_isSelected) _muteAudio(ffi);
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
      _audioMutedByQuad = true;
    }
  }

  void _unmuteAudio(FFI ffi) {
    if (!_audioMutedByQuad) return;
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
    _audioMutedByQuad = false;
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final selected = _isSelected;
      return MouseRegion(
        onEnter: (_) {
          // Build 27: so muda se mudou (cada mudanca remonta os
          // 4 quadrados) e o teclado vai para ESTE quadrado:
          // mouse em cima = escrever aqui, igual mouse normal.
          if (_model.selectedIndex.value != widget.index) {
            _model.selectedIndex.value = widget.index;
          }
          final ffi = _ffi;
          if (ffi != null) {
            desktop_remote.RemotePage.mrFocusSession(ffi.sessionId);
          }
        },
        child: Container(
            decoration: BoxDecoration(
              color: MyTheme.hudPanel,
              border: Border.all(
                color: selected
                    ? MyTheme.accent
                    : Colors.grey.withOpacity(0.4),
                width: selected ? 2.0 : 1.0,
              ),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Column(
              children: [
                // Build 27: 2 cliques so no corpo. Na mini-barra,
                // clique duplo em trocar/fechar tambem ampliava e
                // abria folha empilhada — parecia que nao fechava.
                _buildMiniBar(),
                Expanded(
                  child: GestureDetector(
                    onDoubleTap: () {
                      _model.focusedIndex.value =
                          _isFocused ? null : widget.index;
                    },
                    onTapDown: (_) {
                      final ffi = _ffi;
                      if (ffi != null) {
                        desktop_remote.RemotePage.mrFocusSession(
                            ffi.sessionId);
                      }
                    },
                    child: _buildBody(),
                  ),
                ),
              ],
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

  Widget _buildMiniBar() {
    return Container(
      color: const Color(0xFF1A1A1A),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Row(
        children: [
          Obx(() {
            final Color color;
            switch (_status.value) {
              case DvrCellStatus.connected:
                color = const Color.fromARGB(255, 50, 190, 166);
                break;
              case DvrCellStatus.connecting:
                color = Colors.amber;
                break;
              default:
                color = const Color.fromARGB(255, 224, 79, 95);
            }
            return Container(
              width: 10,
              height: 10,
              decoration:
                  BoxDecoration(color: color, shape: BoxShape.circle),
            );
          }),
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
          _miniBarButton(
            _isFocused ? Icons.fullscreen_exit : Icons.fullscreen,
            _isFocused ? 'Voltar ao quad' : 'Ampliar',
            () => _model.focusedIndex.value =
                _isFocused ? null : widget.index,
          ),
          _miniBarButton(
            Icons.drive_folder_upload,
            'Transferir pasta/arquivo',
            () => showQuadCellTransferMenu(context, widget.index),
          ),
          // Build 28: alça para arrastar deste quadrado para outro.
          // Soltar no destino abre a cópia daqui já com ele marcado.
          // (Arrastar a tela remota em si não existe: o mouse dentro
          // do quadrado é do cliente.)
          Tooltip(
            message: 'Arraste para outro quadrado para copiar daqui '
                'para lá',
            child: Draggable<MrQuadDragPayload>(
              data: MrQuadDragPayload(widget.index),
              feedback: Material(
                color: Colors.transparent,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: MyTheme.hudPanel2,
                    border: Border.all(color: MyTheme.accent),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'Copiar de ${_spec.label}',
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
              ),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 4),
                child: Icon(Icons.drag_indicator,
                    size: 18, color: Colors.white70),
              ),
            ),
          ),
          _miniBarButton(Icons.swap_horiz, 'Trocar tela', widget.onChange),
          _miniBarButton(
            Icons.close,
            'Esvaziar quadrado',
            () => _model.setSlot(widget.index, null),
          ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    return Obx(() {
      // A sessão fica montada sempre; o aviso de demora é uma faixa por
      // cima e some sozinho quando a imagem chega (nunca desmontar o
      // RemotePage: desmontar fecha a sessão e mata o diálogo de senha).
      return Stack(
        children: [
          Positioned.fill(
            child: DragTarget<MrQuadDragPayload>(
              onWillAcceptWithDetails: (details) =>
                  details.data.localPaths.isNotEmpty ||
                  details.data.sourceIndex != widget.index,
              onAcceptWithDetails: (details) {
                // MR build 29: soltou pasta/arquivo da tela local
                // aqui: envia direto para a pasta da Area de
                // Trabalho deste cliente, com aviso ao terminar.
                if (details.data.localPaths.isNotEmpty) {
                  unawaited(showQuadLocalPathsToCellFlow(
                    context,
                    details.data.localPaths,
                    widget.index,
                  ));
                  return;
                }
                // Soltou a alça de outro quadrado aqui: copiar de lá
                // já com este quadrado como destino marcado.
                unawaited(showQuadCopyFlow(
                  context,
                  details.data.sourceIndex,
                  presetDestinationIndex: widget.index,
                ));
              },
              builder: (context, candidateData, rejectedData) {
                return DropTarget(
                  // Arrastar arquivo/pasta do Explorador do Windows
                  // para cima do quadrado: MR build 29, envia
                  // direto para a pasta da Area de Trabalho deste
                  // cliente e avisa ao terminar (sem folha).
                  onDragDone: (detail) async {
                    final paths =
                        detail.files.map((f) => f.path).toList();
                    if (paths.isEmpty || !mounted) return;
                    unawaited(showQuadLocalPathsToCellFlow(
                        context, paths, widget.index));
                  },
                  child: Stack(
                    children: [
                      Positioned.fill(child: _buildRemotePage()),
                      if (candidateData.isNotEmpty)
                        Positioned.fill(
                          child: Container(
                            decoration: BoxDecoration(
                              border: Border.all(
                                  color: MyTheme.accent, width: 3),
                              color: MyTheme.accent.withOpacity(0.12),
                            ),
                            child: Center(
                              child: Text(
                                candidateData.any((d) =>
                                        d?.localPaths.isNotEmpty ?? false)
                                    ? 'Solte para enviar para a Área de '
                                        'Trabalho daqui'
                                    : 'Solte para copiar para cá',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
          // Build 28: progresso/erro dentro do próprio quadrado.
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: MrQuadTransferOverlay(cellIndex: widget.index),
          ),
          if ((_status.value == DvrCellStatus.connecting ||
                  _status.value == DvrCellStatus.noProgress) &&
              !_everHadImage &&
              (_entry?.ffi?.imageModel.frameCount ?? 0) == 0)
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(
                  // Build 26: veu translucido, nunca opaco — se a
                  // imagem ja esta viva embaixo, ela aparece.
                  color: MyTheme.hudPanel.withOpacity(0.55),
                  child: Center(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const CircularProgressIndicator(color: MyTheme.hudCyan),
                      const SizedBox(height: 10),
                      Text(_entry?.waitText.value ?? 'Conectando…',
                          style: const TextStyle(color: Colors.white)),
                    ]),
                  ),
                ),
              ),
            ),
          // Build 24: sem faixa manual. Reconexao e automatica
          // no pool; o veu Conectando/Reconectando cobre a espera.
        ],
      );
    });
  }

  // Token da sessão já autorizada deste cliente: a principal (viva por
  // baixo do quad) ou a primeira célula dele que já conectou.
  String? _siblingToken() {
    // Build 23: token direto de quem abriu o quad primeiro.
    final direto = widget.connToken;
    if (direto != null && direto.isNotEmpty) return direto;
    final peerId = _spec.peerId.replaceAll(' ', '');
    if (!gFFI.closed && gFFI.id.replaceAll(' ', '') == peerId) {
      final token = bind.sessionGetConnToken(sessionId: gFFI.sessionId);
      if (token != null && token.isNotEmpty) return token;
    }
    return MrSiblingTokens.forPeer(_spec.peerId);
  }

  Widget _buildRemotePage() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _bindFfi());
    final entryFfi = _entry?.ffi;
    if (entryFfi == null) {
      // Build 25: sem sessao ainda, quadrado mostra espera — a
      // pagina do quad e a barra continuam abertas.
      return const ColoredBox(
        color: MyTheme.hudPanel,
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            CircularProgressIndicator(color: MyTheme.hudCyan),
            SizedBox(height: 10),
            Text('Conectando…', style: TextStyle(color: Colors.white)),
          ]),
        ),
      );
    }
    return desktop_remote.RemotePage(
      // Chave por sessao: FFI novo do pool remonta a pagina com a
      // sessao viva; mesmo FFI preserva estado ao ampliar/voltar.
      key: _pageKeys.putIfAbsent(
          entryFfi.sessionId.toString(), () => GlobalKey()),
      id: _spec.peerId,
      // Nasce já no monitor deste quadrado.
      display: _spec.displayIndex,
      toolbarState: ToolbarState(),
      embedded: true,
      connToken: _siblingToken(),
      existingFfi: entryFfi,
    );
  }
}
