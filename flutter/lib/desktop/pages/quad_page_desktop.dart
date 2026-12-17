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
import '../../models/quad_model.dart';
import '../../models/quad_transfer.dart';
import '../../common/widgets/quad_transfer_sheet.dart';
import '../../update/mr_update.dart';
import '../widgets/quad_cell_desktop.dart';

class QuadPageDesktop extends StatefulWidget {
  /// Cliente da sessão de onde o quad foi aberto.
  final String peerId;
  final String peerName;

  /// Quantos monitores esse cliente tem (da sessão principal).
  final int displayCount;

  const QuadPageDesktop({
    Key? key,
    required this.peerId,
    required this.peerName,
    required this.displayCount,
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
    // Build 28: fechar o quad cancela transferências, fecha as
    // sessões auxiliares e apaga a cópia temporária deste PC.
    unawaited(MrQuadTransferHub.instance.closeAll());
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
      backgroundColor: Colors.black,
      body: Column(
        children: [
          _buildTopBar(context),
          const MrQuadClipboardBar(),
          Expanded(child: _buildGrid()),
        ],
      ),
    );
  }

  Widget _buildTopBar(BuildContext context) {
    return Container(
      color: const Color(0xFF1A1A1A),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            tooltip: 'Voltar para a sessão',
            onPressed: () {
              // Ampliado: voltar primeiro cai no quad; no quad, volta
              // para a sessão principal (que ficou viva por baixo).
              if (_model.focusedIndex.value != null) {
                _model.focusedIndex.value = null;
              } else {
                Navigator.of(context).pop();
              }
            },
          ),
          const SizedBox(width: 8),
          const Text(
            'Quad 2x2',
            style: TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '2 cliques num quadrado amplia; 2 cliques de novo volta. '
              'Quadrado vazio: clique para escolher a tela.',
              style: TextStyle(color: Colors.grey[400], fontSize: 13),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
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
                const SizedBox(width: 6),
                Expanded(child: cells[1]),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: Row(
              children: [
                Expanded(child: cells[2]),
                const SizedBox(width: 6),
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
    return QuadCellDesktop(
      key: _keyFor(index, spec),
      index: index,
      spec: spec,
      model: _model,
      onChange: () => _openChooser(index),
    );
  }

  Widget _buildEmptySlot(int index) {
    return InkWell(
      onTap: () => _openChooser(index),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.black,
          border: Border.all(color: Colors.grey.withOpacity(0.4)),
          borderRadius: BorderRadius.circular(6),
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
    final chosen = await showModalBottomSheet<QuadSlotSpec>(
      context: context,
      backgroundColor: const Color(0xFF1A1A1A),
      builder: (context) {
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const ListTile(
                title: Text(
                  'Escolher tela deste quadrado',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold),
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
