// Caminho no repositório: flutter/lib/desktop/pages/quad_page_desktop.dart
// Quad 2x2 do PC — MR Acesso Remoto (preparado em 16/12/2026, sem publicar).
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
//
// Quad FIXO de 4 (2x2) aberto de dentro da sessão do PC, igual ao quad do
// celular: a sessão principal continua viva por baixo (esta página é
// empurrada sobre ela na mesma janela); voltar fecha só os quadrados.
// Preenchimento inicial: monitores do cliente atual primeiro; quadrado
// que sobrar fica virtual e o clique nele abre a folha de escolha
// (monitores do cliente atual + clientes cadastrados do Painel DVR).
//
// 2 cliques num quadrado amplia para a janela toda; 2 cliques de novo
// volta ao 2x2 — sem reconectar nada: os quadrados escondidos continuam
// montados em Offstage e a GlobalKey de cada quadrado preserva a sessão
// na troca de lugar (mesmo truque do Painel DVR, dvr_panel_page.dart).
//
// Copiar numa tela e colar na outra: ao abrir, liga
// allow-sync-clipboard-between-sessions e devolve o valor anterior ao
// fechar (igual ao quad do celular). Pasta/arquivo entre quadrados
// (build 28) é pelo botão de transferência, pela alça de arrastar da
// mini-barra ou arrastando do Explorador: baixa para este PC e daqui
// sobe para os destinos — não existe cliente -> cliente direto, e a
// tela diz isso.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/dvr_client_registry.dart';
import '../../models/platform_model.dart';
import '../../models/mr_session_pool.dart';
import '../../models/quad_model.dart';
import '../../models/quad_transfer.dart';
import '../../common/widgets/quad_transfer_sheet.dart';
import '../../update/mr_update.dart';
import '../widgets/quad_cell_desktop.dart';
import 'remote_page.dart' as desktop_remote;

class QuadPageDesktop extends StatefulWidget {
  /// Cliente da sessão de onde o quad foi aberto.
  final String peerId;
  final String peerName;

  /// Quantos monitores esse cliente tem (da sessão principal).
  final int displayCount;

  /// Build 23: token da sessao principal, repassado aos quadrados
  /// para a irma nascer autorizada sem adivinhar pelo global.
  final String? connToken;

  const QuadPageDesktop({
    Key? key,
    required this.peerId,
    required this.peerName,
    required this.displayCount,
    this.connToken,
  }) : super(key: key);

  @override
  State<QuadPageDesktop> createState() => _QuadPageDesktopState();
}

class _QuadPageDesktopState extends State<QuadPageDesktop> {
  final QuadModel _model = QuadModel();
  final DvrClientRegistry _registry = DvrClientRegistry();
  List<DvrClient> _registered = [];

  /// Valor anterior da sincronização de área de transferência, para
  /// devolver como estava ao fechar o quad.
  String? _clipboardSyncAnterior;

  /// Chave global por quadrado+identidade: trocar cliente/monitor ou
  /// "Tentar de novo" muda a identidade e remonta só aquele quadrado;
  /// ampliar/voltar mantém a mesma chave e a sessão não reconecta.
  final Map<String, GlobalKey> _cellKeys = {};

  // Build 27: folha de escolha nunca empilha. Clique duplo no
  // quadrado vazio/trocar abria folha sobre folha: cada voltar
  // fechava so uma e parecia que o quad nao fechava.
  bool _chooserOpen = false;

  /// Fecha o quad de verdade, sempre, da barra de cima.
  void _closeQuad() {
    Navigator.of(context, rootNavigator: true).pop();
  }

  GlobalKey _keyFor(int index, QuadSlotSpec spec) {
    final id =
        'quad-pc-$index-${spec.peerId}-${spec.displayIndex}-${_model.nonces[index]}';
    return _cellKeys.putIfAbsent(id, () => GlobalKey());
  }

  @override
  void initState() {
    super.initState();
    _model.fillFromCurrentPeer(
      peerId: widget.peerId,
      peerName: widget.peerName,
      displayCount: widget.displayCount,
    );
    // Quad aberto = sessão ativa: a atualização automática espera.
    MrUpdateService.sessionStarted();
    _clipboardSyncAnterior =
        bind.mainGetOptionSync(key: kOptionAllowSyncClipboardBetweenSessions);
    unawaited(bind.mainSetOption(
      key: kOptionAllowSyncClipboardBetweenSessions,
      value: 'Y',
    ));
    unawaited(_loadRegistered());
  }

  Future<void> _loadRegistered() async {
    final clients = await _registry.load();
    if (mounted) setState(() => _registered = clients);
  }

  @override
  void dispose() {
    // Fechar o quad cancela transferências, fecha as
    // sessões auxiliares e apaga a cópia temporária deste PC.
    unawaited(MrQuadTransferHub.instance.closeAll());
    // Build 28: teclado volta para a sessao principal ao fechar
    // o quad (pos-frame: quadrados ja desmontaram/soltaram).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      desktop_remote.RemotePage.mrRestoreMainFocus();
    });
    MrUpdateService.sessionEnded();
    final anterior = _clipboardSyncAnterior;
    if (anterior != null && anterior != 'Y') {
      unawaited(bind.mainSetOption(
        key: kOptionAllowSyncClipboardBetweenSessions,
        value: anterior,
      ));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: MyTheme.hudBg,
      body: Column(
        children: [
          _buildTopBar(context),
          const MrQuadClipboardBar(),
          Expanded(child: _buildGrid()),
        ],
      ),
    );
  }

  /// Build 23: a barra de telas da sessao normal DENTRO do quad.
  /// Antes ela sumia ao abrir o quad e so restava a setinha de
  /// voltar: para escolher tela uma por uma ou mexer nas
  /// configuracoes tinha que sair do quad. Agora monitores
  /// 1/2/3, Quad, Configuracoes e Voltar ficam aqui em cima,
  /// sem sair do sistema das telas.
  Widget _buildTopBar(BuildContext context) {
    return Container(
      color: const Color(0xFF1A1A1A),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Obx(() {
        final focused = _model.focusedIndex.value;
        int? focusedDisplay;
        if (focused != null) {
          final spec = _model.slots[focused];
          if (spec != null && spec.peerId == widget.peerId) {
            focusedDisplay = spec.displayIndex;
          }
        }
        return Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back, color: Colors.white),
              tooltip: 'Voltar para a sessão',
              onPressed: () {
                if (_model.focusedIndex.value != null) {
                  _model.focusedIndex.value = null;
                } else {
                  _closeQuad();
                }
              },
            ),
            const SizedBox(width: 4),
            const Text(
              'Quad 2x2',
              style: TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(width: 16),
            // Telas uma por uma, igual a sessao normal.
            for (var m = 0; m < widget.displayCount; m++)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  avatar: const Icon(Icons.monitor, size: 16),
                  label: Text('Tela ${m + 1}'),
                  selected: focusedDisplay == m,
                  onSelected: (_) => _showDisplay(m),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                avatar: const Icon(Icons.grid_view, size: 16),
                label: const Text('Quad'),
                selected: focused == null,
                onSelected: (_) => _model.focusedIndex.value = null,
              ),
            ),
            PopupMenuButton<String>(
              icon: const Icon(Icons.settings, color: Colors.white),
              tooltip: 'Configurações do quad',
              onSelected: (v) => _quadSetting(context, v),
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'atualizar',
                  child: Text('Atualizar imagens agora'),
                ),
                PopupMenuItem(
                  value: 'trocar',
                  child: Text('Trocar tela do quadrado selecionado'),
                ),
                PopupMenuItem(
                  value: 'ampliar',
                  child: Text('Ampliar / voltar ao quad'),
                ),
                PopupMenuItem(
                  value: 'voltar',
                  child: Text('Voltar para a sessão'),
                ),
              ],
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '2 cliques num quadrado amplia; 2 cliques de novo volta.',
                style: TextStyle(color: Colors.grey[400], fontSize: 13),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            // Build 27: fechar visivel, com texto, no canto. Antes
            // so a setinha pequena e o item escondido nas
            // Configuracoes: ele relatou que nao fecha o quadro.
            TextButton.icon(
              onPressed: _closeQuad,
              icon: const Icon(Icons.close, color: Colors.white),
              label: const Text('Fechar quad',
                  style: TextStyle(color: Colors.white)),
            ),
          ],
        );
      }),
    );
  }

  /// Mostra a tela [display] grande, sem sair do quad: amplia o
  /// quadrado que ja tem esse monitor; se nenhum tem, coloca no
  /// quadrado vazio (ou no selecionado) e amplia.
  void _showDisplay(int display) {
    for (var i = 0; i < QuadModel.slotCount; i++) {
      final spec = _model.slots[i];
      if (spec != null &&
          spec.peerId == widget.peerId &&
          spec.displayIndex == display) {
        _model.selectedIndex.value = i;
        _model.focusedIndex.value = i;
        return;
      }
    }
    var target = _model.slots.indexWhere((s) => s == null);
    if (target < 0) target = _model.selectedIndex.value ?? 0;
    _model.setSlot(
      target,
      QuadSlotSpec(
        peerId: widget.peerId,
        peerName: widget.peerName,
        displayIndex: display,
      ),
    );
    _model.selectedIndex.value = target;
    _model.focusedIndex.value = target;
  }

  void _quadSetting(BuildContext context, String value) {
    switch (value) {
      case 'atualizar':
        // Quadro completo ja em todas as telas deste cliente.
        MrSessionPool.refreshPeer(widget.peerId);
        break;
      case 'trocar':
        _openChooser(_model.selectedIndex.value ?? 0);
        break;
      case 'ampliar':
        final focused = _model.focusedIndex.value;
        _model.focusedIndex.value =
            focused != null ? null : (_model.selectedIndex.value ?? 0);
        break;
      case 'voltar':
        _closeQuad();
        break;
    }
  }

  Widget _buildGrid() {
    return Obx(() {
      final focused = _model.focusedIndex.value;
      final cells = <Widget>[];
      for (var i = 0; i < QuadModel.slotCount; i++) {
        cells.add(_buildSlot(i));
      }
      if (focused != null) {
        return Stack(
          children: [
            Positioned.fill(child: cells[focused]),
            // Escondidos continuam montados (sessão ao vivo), sem ocupar
            // espaço: a volta ao 2x2 é instantânea, sem reconectar.
            for (var i = 0; i < QuadModel.slotCount; i++)
              if (i != focused) Offstage(child: cells[i]),
          ],
        );
      }
      // 2x2 fixo, sempre: quadrado vazio continua visível esperando
      // escolha (não encolhe a grade como no Painel DVR).
      return Column(
        children: [
          Expanded(
            child: Row(
              children: [
                Expanded(child: cells[0]),
                Expanded(child: cells[1]),
              ],
            ),
          ),
          Expanded(
            child: Row(
              children: [
                Expanded(child: cells[2]),
                Expanded(child: cells[3]),
              ],
            ),
          ),
        ],
      );
    });
  }

  Widget _buildSlot(int index) {
    final spec = _model.slots[index];
    if (spec == null) return _buildEmptySlot(index);
    // Build 25: um quadrado que falhar ao montar nao derruba a
    // pagina do quad nem a barra de telas.
    try {
      return _buildCell(index, spec);
    } catch (e, st) {
      debugPrint('MR quad: quadrado $index falhou ao montar: $e\n$st');
      return _buildEmptySlot(index);
    }
  }

  Widget _buildCell(int index, QuadSlotSpec spec) {
    return QuadCellDesktop(
      key: _keyFor(index, spec),
      index: index,
      spec: spec,
      model: _model,
      onChange: () => _openChooser(index),
      connToken: widget.connToken,
    );
  }

  Widget _buildEmptySlot(int index) {
    return InkWell(
      onTap: () => _openChooser(index),
      child: Container(
        decoration: BoxDecoration(
          color: MyTheme.hudPanel,
          border: Border.all(color: Colors.grey.withOpacity(0.4)),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Opacity(
                opacity: 0.15,
                child: Image.asset(
                  'assets/icon.png',
                  width: 96,
                  height: 96,
                  fit: BoxFit.contain,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Quadrado vazio',
                style: TextStyle(color: Colors.white, fontSize: 15),
              ),
              const SizedBox(height: 4),
              Text(
                'Clique para escolher a tela',
                style: TextStyle(color: Colors.grey[400], fontSize: 13),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Folha "Escolher tela": monitores do cliente atual + clientes
  /// cadastrados (mesmo cadastro do Painel DVR). Escolher remonta só
  /// este quadrado; os outros não são tocados.
  Future<void> _openChooser(int index) async {
    if (_chooserOpen) return;
    _chooserOpen = true;
    try {
      await _openChooserInner(index);
    } finally {
      _chooserOpen = false;
    }
  }

  Future<void> _openChooserInner(int index) async {
    final chosen = await showModalBottomSheet<QuadSlotSpec>(
      context: context,
      backgroundColor: const Color(0xFF1A1A1A),
      // Build 27: folha fecha arrastando, tocando fora ou no
      // Fechar dela; nunca cobre o quad inteiro (print dele:
      // metade da tela coberta, sem botao de fechar).
      isDismissible: true,
      enableDrag: true,
      showDragHandle: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.6,
      ),
      builder: (context) {
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                title: const Text(
                  'Escolher tela deste quadrado',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold),
                ),
                trailing: TextButton.icon(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close, color: Colors.white),
                  label: const Text('Fechar',
                      style: TextStyle(color: Colors.white)),
                ),
              ),
              for (var m = 0; m < widget.displayCount; m++)
                ListTile(
                  leading:
                      const Icon(Icons.monitor, color: Colors.white70),
                  title: Text(
                    '${widget.peerName} · Monitor ${m + 1}',
                    style: const TextStyle(color: Colors.white),
                  ),
                  subtitle: const Text(
                    'Cliente da sessão atual',
                    style: TextStyle(color: Colors.grey),
                  ),
                  onTap: () => Navigator.of(context).pop(QuadSlotSpec(
                    peerId: widget.peerId,
                    peerName: widget.peerName,
                    displayIndex: m,
                  )),
                ),
              if (_registered.isNotEmpty)
                const ListTile(
                  title: Text(
                    'Clientes cadastrados',
                    style: TextStyle(
                        color: Colors.white, fontWeight: FontWeight.bold),
                  ),
                ),
              for (final client in _registered)
                ListTile(
                  leading: const Icon(Icons.store, color: Colors.white70),
                  title: Text(
                    client.name,
                    style: const TextStyle(color: Colors.white),
                  ),
                  subtitle: Text(
                    client.displayId,
                    style: const TextStyle(color: Colors.grey),
                  ),
                  onTap: () => Navigator.of(context).pop(QuadSlotSpec(
                    peerId: client.id,
                    peerName: client.name,
                  )),
                ),
              if (_registered.isEmpty)
                const ListTile(
                  title: Text(
                    'Nenhum cliente cadastrado no Painel DVR ainda.',
                    style: TextStyle(color: Colors.grey),
                  ),
                ),
            ],
          ),
        );
      },
    );
    if (chosen != null && mounted) {
      _model.setSlot(index, chosen);
    }
  }
}
