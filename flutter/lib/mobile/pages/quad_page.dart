// Caminho no repositório: flutter/lib/mobile/pages/quad_page.dart
// Quad dentro da sessão — MR Acesso Remoto (build 22; abertura em
// paralelo e transferência entre quadrados na build 28).
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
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
import '../mr_keepalive.dart';
import '../widgets/quad_cell.dart';
import '../../update/mr_update.dart';

/// Quad de 4 telas aberto de dentro de uma sessão.
///
/// A sessão principal continua viva por baixo desta página (não é
/// fechada nem trocada): voltar fecha só os quadrados e cai de novo na
/// sessão de onde o técnico veio. Cada quadrado tem a sua própria
/// sessão, então o quad mistura livre: monitores do cliente atual,
/// monitores de outro cliente e quadrado virtual vazio para conectar
/// um cliente novo dali.
///
/// Área de transferência: ao abrir o quad ligamos a opção do núcleo
/// `allow-sync-clipboard-between-sessions`, para copiar texto numa
/// tela e colar na outra (a cópia passa pela área de transferência
/// do aparelho). Arquivo/pasta entre quadrados (build 28) é pelo
/// botão de transferência da mini-barra: copiar daqui baixa para
/// este aparelho e colar/enviar para todos sobe daqui para os
/// destinos — não existe cliente -> cliente direto, e a tela diz
/// isso. Arrastar com o dedo de um quadrado para o outro não entra:
/// o toque dentro do quadrado é o mouse do cliente.
class QuadPage extends StatefulWidget {
  /// Cliente da sessão de onde o quad foi aberto.
  final String peerId;
  final String peerName;

  /// Quantos monitores esse cliente tem (da sessão principal).
  final int displayCount;

  const QuadPage({
    Key? key,
    required this.peerId,
    required this.peerName,
    required this.displayCount,
  }) : super(key: key);

  @override
  State<QuadPage> createState() => _QuadPageState();
}

class _QuadPageState extends State<QuadPage> {
  final QuadModel _model = QuadModel();

  /// Valor anterior da sincronização de área de transferência, para
  /// devolver como estava ao fechar o quad (não fica ligada para
  /// sempre sem o técnico saber).
  String? _clipboardSyncAnterior;

  /// Chave global por quadrado: é ela que faz a célula (e a sessão
  /// dela) sobreviver à ida e volta entre quad e tela cheia, sem
  /// reconectar. Trocar cliente/monitor ou "Tentar de novo" muda a
  /// identidade e remonta só aquele quadrado.
  final Map<String, GlobalKey> _cellKeys = {};

  GlobalKey _keyFor(int index, QuadSlotSpec spec) {
    final id =
        'quad-$index-${spec.peerId}-${spec.displayIndex}-${_model.nonces[index]}';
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
    // Segundo plano + atualização automática: o quad conta como
    // sessão ativa igual à grade DVR.
    MrKeepalive.acquire(peerId: 'Quad');
    MrUpdateService.sessionStarted();
    // Copiar numa tela e colar na outra.
    _clipboardSyncAnterior =
        bind.mainGetOptionSync(key: kOptionAllowSyncClipboardBetweenSessions);
    unawaited(bind.mainSetOption(
      key: kOptionAllowSyncClipboardBetweenSessions,
      value: 'Y',
    ));
  }

  @override
  void dispose() {
    // Build 28: fechar o quad cancela transferências, fecha as
    // sessões auxiliares e apaga a cópia temporária deste aparelho.
    // As sessões de tela voltam ao pool (reabrir continua instantâneo).
    unawaited(MrQuadTransferHub.instance.closeAll());
    MrKeepalive.release();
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

  Future<bool> _confirmClose() async {
    if (_model.focusedIndex.value != null) {
      _model.focusedIndex.value = null;
      return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return WillPopScope(
      onWillPop: _confirmClose,
      child: Scaffold(
        backgroundColor: MyTheme.hudBg, // build 27
        appBar: AppBar(
          toolbarHeight: MediaQuery.of(context).orientation == Orientation.landscape ? 40 : 56, // build 27: deitado compacto
          backgroundColor: MyTheme.hudPanel,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            tooltip: 'Voltar à sessão',
            onPressed: () async {
              if (await _confirmClose() && mounted) {
                Navigator.of(context).pop();
              }
            },
          ),
          title: const Text(
            'Quad — 4 telas',
            style: TextStyle(color: Colors.white, fontSize: 17),
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              // Build 27: águia oficial transparente, sem quadrado preto.
              child: Image.asset(
                'assets/icon.png',
                width: 34,
                height: 34,
                fit: BoxFit.contain,
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              // Build 28: faixa do copiado (some quando não há cópia).
              const MrQuadClipboardBar(),
              Expanded(
                child: Obx(() {
                  final focused = _model.focusedIndex.value;
                  return Stack(
                    children: [
                      // Grade 2x2. Quadrado em tela cheia continua
                      // montado aqui escondido, para voltar ao quad
                      // sem reconectar.
                      Offstage(
                        offstage: focused != null,
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Column(
                            children: [
                              Expanded(child: _buildRow(0, 1)),
                              const SizedBox(height: 6),
                              Expanded(child: _buildRow(2, 3)),
                            ],
                          ),
                        ),
                      ),
                      if (focused != null)
                        Positioned.fill(
                          child: Padding(
                            padding: const EdgeInsets.all(6),
                            child: _buildSlot(focused, fullscreen: true),
                          ),
                        ),
                    ],
                  );
                }),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRow(int a, int b) {
    return Row(
      children: [
        Expanded(child: _buildSlot(a)),
        const SizedBox(width: 6),
        Expanded(child: _buildSlot(b)),
      ],
    );
  }

  Widget _buildSlot(int index, {bool fullscreen = false}) {
    // O quadrado em tela cheia sai da grade (a célula dele está na
    // camada de cima, com a mesma chave global). Nunca a mesma chave
    // em dois lugares ao mesmo tempo.
    if (!fullscreen && _model.focusedIndex.value == index) {
      return Container(color: Colors.black);
    }
    final spec = _model.slots[index];
    if (spec == null) {
      return _buildEmptySlot(index);
    }
    // A chave global inclui cliente + monitor + geração: trocar o
    // quadrado remonta só ele. Na tela cheia é a MESMA célula (mesma
    // chave global), só muda de lugar na árvore — a sessão não
    // reconecta ao abrir/fechar a tela cheia.
    return QuadCell(
      key: _keyFor(index, spec),
      index: index,
      spec: spec,
      model: _model,
      // Build 28: todos ao mesmo tempo, sem escalonar. Quem já está
      // aquecido no pool aparece com imagem na hora.
      startDelay: Duration.zero,
      onChangeSlot: () => _showSlotSheet(index),
    );
  }

  /// Quadrado virtual vazio: águia + botão para colocar uma tela.
  Widget _buildEmptySlot(int index) {
    return Container(
      decoration: BoxDecoration(
        color: MyTheme.hudPanel, // build 27
        border: Border.all(color: MyTheme.hudBorderCyan, width: 1.0),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Opacity(
              opacity: 0.25,
              child: Image(
                image: AssetImage('assets/icon.png'),
                width: 72,
                height: 72,
                fit: BoxFit.contain,
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'Tela virtual',
              style: TextStyle(color: Colors.white70, fontSize: 14),
            ),
            const SizedBox(height: 10),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: MyTheme.accent,
              ),
              icon: const Icon(Icons.add, color: Colors.black),
              label: const Text(
                'Adicionar tela',
                style: TextStyle(color: Colors.black),
              ),
              onPressed: () => _showSlotSheet(index),
            ),
          ],
        ),
      ),
    );
  }

  /// Folha para escolher o que entra no quadrado: monitor do cliente
  /// atual, cliente cadastrado na grade DVR ou ID digitado, sempre com
  /// o monitor escolhido (Monitor 1 a 4).
  Future<void> _showSlotSheet(int index) async {
    final clients = await DvrClientRegistry().load();
    if (!mounted) return;
    var monitor = 0;
    final idController = TextEditingController();
    final nameController = TextEditingController();

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: MyTheme.hudPanel,
      isScrollControlled: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            void choose(QuadSlotSpec spec) {
              final chosen = spec.copyWith(displayIndex: monitor);
              final duplicado = _model.slots.asMap().entries.any((e) =>
                  e.key != index &&
                  e.value != null &&
                  e.value!.peerId == chosen.peerId &&
                  e.value!.displayIndex == chosen.displayIndex);
              if (duplicado) {
                showToast(
                    'Essa tela já está em outro quadrado. Escolha outro monitor ou outro cliente.');
                return;
              }
              _model.setSlot(index, chosen);
              Navigator.of(sheetContext).pop();
            }

            return SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  top: 16,
                  bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 16,
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Qual tela entra neste quadrado?',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Monitor',
                        style: TextStyle(color: Colors.white70, fontSize: 13),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (var i = 0; i < 4; i++)
                            ChoiceChip(
                              label: Text('Monitor ${i + 1}'),
                              selected: monitor == i,
                              onSelected: (_) =>
                                  setSheetState(() => monitor = i),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      ListTile(
                        leading: const Icon(Icons.tv, color: Colors.white70),
                        title: Text(
                          widget.peerName,
                          style: const TextStyle(color: Colors.white),
                        ),
                        subtitle: const Text(
                          'Cliente da sessão atual',
                          style: TextStyle(color: Colors.white54),
                        ),
                        onTap: () => choose(QuadSlotSpec(
                          peerId: widget.peerId,
                          peerName: widget.peerName,
                        )),
                      ),
                      if (clients.isNotEmpty) ...[
                        const Divider(color: Colors.white24),
                        const Text(
                          'Clientes cadastrados',
                          style:
                              TextStyle(color: Colors.white70, fontSize: 13),
                        ),
                        for (final client in clients)
                          ListTile(
                            leading: const Icon(Icons.computer,
                                color: Colors.white70),
                            title: Text(
                              client.name,
                              style: const TextStyle(color: Colors.white),
                            ),
                            subtitle: Text(
                              client.displayId,
                              style: const TextStyle(color: Colors.white54),
                            ),
                            onTap: () => choose(QuadSlotSpec(
                              peerId: client.id,
                              peerName: client.name,
                            )),
                          ),
                      ],
                      const Divider(color: Colors.white24),
                      const Text(
                        'Outro cliente pelo ID',
                        style: TextStyle(color: Colors.white70, fontSize: 13),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: idController,
                        keyboardType: TextInputType.number,
                        style: const TextStyle(color: Colors.white),
                        decoration: const InputDecoration(
                          labelText: 'ID do cliente',
                          labelStyle: TextStyle(color: Colors.white54),
                        ),
                      ),
                      TextField(
                        controller: nameController,
                        style: const TextStyle(color: Colors.white),
                        decoration: const InputDecoration(
                          labelText: 'Nome (opcional)',
                          labelStyle: TextStyle(color: Colors.white54),
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: MyTheme.accent,
                          ),
                          onPressed: () {
                            final id = idController.text
                                .replaceAll(RegExp(r'\D'), '');
                            if (!DvrClientRegistry.isValidId(id)) {
                              showToast(
                                  'Confira o ID: só números, sem zero na frente (ex.: 36 569 852).');
                              return;
                            }
                            final name = nameController.text.trim();
                            choose(QuadSlotSpec(
                              peerId: id,
                              peerName: name.isEmpty
                                  ? DvrClientRegistry.formatId(id)
                                  : name,
                            ));
                          },
                          child: const Text(
                            'Conectar neste quadrado',
                            style: TextStyle(color: Colors.black),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
    idController.dispose();
    nameController.dispose();
  }
}
