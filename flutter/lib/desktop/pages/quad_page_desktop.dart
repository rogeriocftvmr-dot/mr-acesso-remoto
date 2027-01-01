// Caminho no repositório: flutter/lib/desktop/pages/quad_page_desktop.dart
// Quad 2x2 do PC — MR Acesso Remoto (preparado em 16/12/2026, sem publicar).
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
//
// Quad do PC aberto de dentro da sessão, igual ao quad do celular:
// a sessão principal continua viva por baixo (esta página é empurrada
// sobre ela na mesma janela); voltar fecha só os quadrados.
// Build 29: grade até 8 — "Quad" é o 2x2 aprovado (4 quadrados,
// geometria intacta) e "Quad 2x" abre 8 quadrados (4x2). Quadrado
// livre em qualquer posição dos 8 aceita monitor do cliente, tela
// VIRTUAL remota além dos físicos (criada no cliente ao escolher,
// até 4) ou tela LOCAL deste PC. Preenchimento inicial: monitores
// físicos do cliente atual primeiro; o resto fica livre esperando
// escolha na folha (físicos + virtuais + local + clientes DVR).
//
// 2 cliques num quadrado amplia para a janela toda; 2 cliques de novo
// volta ao 2x2 — sem reconectar nada: os quadrados escondidos continuam
// montados em Offstage e a GlobalKey de cada quadrado preserva a sessão
// na troca de lugar (mesmo truque do Painel DVR, dvr_panel_page.dart).
//
// Build 34: fluxo igual ao Painel DVR, um de cada vez por
// quadrado. Quadrado vazio dá duas opções claras: "Escolher
// cliente" (lista de clientes cadastrados do técnico, muitos,
// com busca e "Cadastrar cliente novo" nome+ID no mesmo
// cadastro do DVR, sem duplicar; senha pedida uma vez dentro do
// quadrado e guardada pelo mecanismo de senha lembrada, depois
// entra direto) ou "Abrir tela local" (Tela 1/2/3, build 33).
// Outro quadrado escolhe outro cliente ou outra tela local.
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
import '../../common/widgets/toolbar.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../models/mr_session_pool.dart';
import '../../models/quad_model.dart';
import '../../models/quad_transfer.dart';
import '../../common/widgets/quad_transfer_sheet.dart';
import '../../update/mr_build_info.dart';
import '../../update/mr_update.dart';
import '../widgets/quad_cell_desktop.dart';
import '../widgets/quad_local_cell_desktop.dart';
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
  // Build 29: PC tem 8 quadrados (celular segue 4 no modelo).
  final QuadModel _model = QuadModel(capacity: 8);

  // Build 29: false = Quad 2x2 aprovado; true = Quad 2x (8).
  bool _grade8 = false;

  // Telas virtuais que ESTE quad ligou no cliente (não estavam
  // ligadas antes): desligam ao fechar o quad, sem apagar tela
  // virtual que já existia antes de abrir.
  final Set<int> _virtualTurnedOnByQuad = {};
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

  // Build 29: quadrados com a tela LOCAL aberta (opcional, escura:
  // Area de Trabalho/pastas deste PC, sem espelho do proprio
  // quad). Qualquer quadrado livre dos 8 vira local, mais de um
  // ao mesmo tempo; escolher tela remota ou fechar devolve o
  // quadrado ao vazio/remoto.
  // Build 33: quadrado -> tela física local escolhida (0=Tela 1).
  // Cada quadrado uma tela; outro quadrado escolhe outra.
  final Map<int, int> _localSlots = {};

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
    // Build 29: tela virtual criada por este quad desliga junto;
    // a que já estava ligada antes continua como estava.
    for (final v in _virtualTurnedOnByQuad) {
      _toggleVirtual(v, false);
    }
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
            Text(
              // Build 29: versao visivel tambem dentro do quad,
              // para ele conferir na foto qual build esta usando.
              _grade8
                  ? 'Quad 2x · 8 telas · Versão ${MrBuildInfo.currentBuild}'
                  : 'Quad 2x2 · Versão ${MrBuildInfo.currentBuild}',
              style: TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(width: 16),
            // Telas uma por uma, igual a sessao normal. Fisicas
            // primeiro; virtuais ligadas neste quad entram depois
            // com o nome proprio, sem sair do quad.
            for (var m = 0;
                m < widget.displayCount + _virtualTurnedOnByQuad.length;
                m++)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  avatar: const Icon(Icons.monitor, size: 16),
                  label: Text(m < widget.displayCount
                      ? 'Tela ${m + 1}'
                      : 'Virtual ${m - widget.displayCount + 1}'),
                  selected: focusedDisplay == m,
                  onSelected: (_) => _showDisplay(m),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                avatar: const Icon(Icons.grid_view, size: 16),
                label: const Text('Quad'),
                selected: focused == null && !_grade8,
                onSelected: (_) => setState(() {
                  _grade8 = false;
                  _model.focusedIndex.value = null;
                }),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                avatar: const Icon(Icons.grid_view, size: 16),
                label: const Text('Quad 2x'),
                selected: focused == null && _grade8,
                onSelected: (_) => setState(() {
                  _grade8 = true;
                  _model.focusedIndex.value = null;
                }),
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
                  value: 'grade8',
                  child: Text('Quad / Quad 2x (até 8 telas)'),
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
    for (var i = 0; i < _model.capacity; i++) {
      final spec = _model.slots[i];
      if (spec != null &&
          spec.peerId == widget.peerId &&
          spec.displayIndex == display) {
        _model.selectedIndex.value = i;
        _model.focusedIndex.value = i;
        return;
      }
    }
    // Quadrado livre primeiro (local conta como livre aqui: a
    // tela pedida na barra tem prioridade sobre a local aberta).
    var target = _model.slots.indexWhere((s) => s == null);
    if (target < 0) target = _model.selectedIndex.value ?? 0;
    if (target >= 4 && !_grade8) {
      // Caiu num quadrado da segunda metade: abre a grade 8
      // para a tela pedida aparecer, sem esconder ninguem.
      setState(() => _grade8 = true);
    }
    _localSlots.remove(target);
    _model.setSlot(
      target,
      QuadSlotSpec(
        peerId: widget.peerId,
        peerName: widget.peerName,
        displayIndex: display,
        virtualIndex: display >= widget.displayCount
            ? display - widget.displayCount + 1
            : null,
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
      case 'grade8':
        setState(() {
          _grade8 = !_grade8;
          _model.focusedIndex.value = null;
        });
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
      for (var i = 0; i < _model.capacity; i++) {
        cells.add(_buildSlot(i));
      }
      if (focused != null) {
        return Stack(
          children: [
            Positioned.fill(child: cells[focused]),
            // Escondidos continuam montados (sessão ao vivo), sem ocupar
            // espaço: a volta à grade é instantânea, sem reconectar.
            for (var i = 0; i < _model.capacity; i++)
              if (i != focused) Offstage(child: cells[i]),
          ],
        );
      }
      if (!_grade8) {
        // Quad 2x2 aprovado, geometria intacta. Os quadrados
        // 5-8 continuam montados escondidos (sessão ao vivo):
        // voltar ao Quad 2x é instantâneo, sem reconectar.
        return Stack(
          children: [
            Column(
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
            ),
            for (var i = 4; i < _model.capacity; i++)
              Offstage(child: cells[i]),
          ],
        );
      }
      // Quad 2x: 8 quadrados, 4 por linha em 2 linhas. Quadrado
      // livre continua visível esperando escolha (remoto, tela
      // virtual ou tela local), sem encolher a grade.
      return Column(
        children: [
          for (var linha = 0; linha < 2; linha++)
            Expanded(
              child: Row(
                children: [
                  for (var col = 0; col < 4; col++)
                    Expanded(child: cells[linha * 4 + col]),
                ],
              ),
            ),
        ],
      );
    });
  }

  Widget _buildSlot(int index) {
    final spec = _model.slots[index];
    if (spec == null && _localSlots.containsKey(index)) {
      return QuadLocalCellDesktop(
        key: ValueKey('quad-local-$index-${_localSlots[index]}'),
        index: index,
        localDisplayIndex: _localSlots[index] ?? 0,
        model: _model,
        onClose: () {
          setState(() => _localSlots.remove(index));
          if (_model.focusedIndex.value == index) {
            _model.focusedIndex.value = null;
          }
        },
        onChange: () => _openChooser(index),
      );
    }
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
                  width: _grade8 ? 48 : 96,
                  height: _grade8 ? 48 : 96,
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
                'Escolha um cliente ou a tela local',
                style: TextStyle(color: Colors.grey[400], fontSize: 13),
              ),
              const SizedBox(height: 12),
              // Build 34: duas opcoes claras, um de cada vez.
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: MyTheme.accent,
                      foregroundColor: Colors.black,
                    ),
                    icon: const Icon(Icons.store, size: 18),
                    label: const Text('Escolher cliente'),
                    onPressed: () => _openChooser(index),
                  ),
              // Build 29: quarta tela local opcional. Escura, com
              // a Area de Trabalho/pastas deste PC; nunca a
              // propria tela/quad em espelho infinito.
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1A1A1A),
                  foregroundColor: Colors.white,
                  side: BorderSide(
                      color: Colors.grey.withOpacity(0.6)),
                ),
                icon: const Icon(Icons.folder_open, size: 18),
                label: const Text('Abrir tela local'),
                onPressed: () => _openLocalChooser(index),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Cliente cadastrado entra direto · tela local é deste computador',
                style: TextStyle(color: Colors.grey[500], fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// A sessão principal é deste cliente e o cliente aceita tela
  /// virtual (Windows instalado com o driver de tela virtual)?
  bool get _canVirtualDisplay =>
      !gFFI.closed &&
      gFFI.id.replaceAll(' ', '') == widget.peerId.replaceAll(' ', '') &&
      showVirtualDisplayMenu(gFFI);

  /// Liga/desliga a tela virtual [v] (1..4) no cliente, pela
  /// sessão principal. Devolve se ela já estava ligada antes.
  bool _toggleVirtual(int v, bool on) {
    if (!_canVirtualDisplay) return false;
    final pi = gFFI.ffiModel.pi;
    final jaLigada = pi.isAmyuniIdd
        ? pi.amyuniVirtualDisplayCount >= v
        : pi.RustDeskVirtualDisplays.contains(v);
    bind.sessionToggleVirtualDisplay(
      sessionId: gFFI.sessionId,
      // Amyuni conta quantidade (index 0 soma/tira uma); o outro
      // driver liga pelo número da tela virtual.
      index: pi.isAmyuniIdd ? 0 : v,
      on: on,
    );
    return jaLigada;
  }

  /// Build 33: apertar "Abrir tela local" mostra as telas
  /// físicas deste PC (Tela 1, 2, 3...); ele escolhe qual entra
  /// neste quadrado. Uma tela só abre direto.
  Future<void> _openLocalChooser(int index) async {
    final telas = mrLocalDisplays();
    int? escolhida;
    if (telas.length == 1) {
      escolhida = telas.first.index;
    } else {
      escolhida = await showModalBottomSheet<int>(
        context: context,
        backgroundColor: const Color(0xFF1A1A1A),
        isDismissible: true,
        enableDrag: true,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: ListView(shrinkWrap: true, children: [
            const ListTile(
              title: Text('Qual tela deste computador?',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold)),
              subtitle: Text(
                  'Cada quadrado mostra uma tela. Outro quadrado pode abrir outra.',
                  style: TextStyle(color: Colors.grey)),
            ),
            for (final tela in telas)
              ListTile(
                leading: const Icon(Icons.monitor, color: Colors.white70),
                title: Text(tela.label,
                    style: const TextStyle(color: Colors.white)),
                onTap: () => Navigator.of(context).pop(tela.index),
              ),
          ]),
        ),
      );
    }
    if (escolhida == null || !mounted) return;
    setState(() {
      _localSlots[index] = escolhida!;
      _model.selectedIndex.value = index;
      if (_model.focusedIndex.value == index) {
        _model.focusedIndex.value = null;
      }
    });
  }

  /// Folha "Escolher tela": monitores físicos e telas virtuais do
  /// cliente atual + tela local deste PC + clientes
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
    // Lista sempre fresca do cadastro do DVR (mesmo cadastro,
    // sem duplicar): cliente cadastrado no Painel DVR ou aqui
    // aparece na hora, para o tecnico com muitos clientes.
    await _loadRegistered();
    if (!mounted) return;
    var busca = '';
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
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final termo = busca.trim().toLowerCase();
            final clientes = _registered
                .where((c) =>
                    termo.isEmpty ||
                    c.name.toLowerCase().contains(termo) ||
                    c.id.contains(termo.replaceAll(' ', '')) ||
                    c.note.toLowerCase().contains(termo))
                .toList();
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
              const ListTile(
                title: Text(
                  'Clientes cadastrados',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  'Escolha quem entra neste quadrado. Outro quadrado, outro cliente.',
                  style: TextStyle(color: Colors.grey),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    hintText: 'Buscar cliente pelo nome ou ID',
                    hintStyle: TextStyle(color: Colors.grey),
                    prefixIcon: Icon(Icons.search, color: Colors.grey),
                  ),
                  onChanged: (v) => setSheetState(() => busca = v),
                ),
              ),
              for (final client in clientes)
                ListTile(
                  leading: const Icon(Icons.store, color: Colors.white70),
                  title: Text(
                    client.name,
                    style: const TextStyle(color: Colors.white),
                  ),
                  subtitle: Text(
                    '${client.displayId} · entra direto, senha guardada',
                    style: const TextStyle(color: Colors.grey),
                  ),
                  onTap: () => Navigator.of(context).pop(QuadSlotSpec(
                    peerId: client.id,
                    peerName: client.name,
                  )),
                ),
              if (clientes.isEmpty)
                ListTile(
                  title: Text(
                    _registered.isEmpty
                        ? 'Nenhum cliente cadastrado ainda. Cadastre o primeiro abaixo.'
                        : 'Nenhum cliente com esse nome ou ID.',
                    style: const TextStyle(color: Colors.grey),
                  ),
                ),
              ListTile(
                leading: const Icon(Icons.person_add, color: Colors.white70),
                title: const Text(
                  'Cadastrar cliente novo',
                  style: TextStyle(color: Colors.white),
                ),
                subtitle: const Text(
                  'Nome e ID. A senha é pedida uma vez ao abrir e fica guardada.',
                  style: TextStyle(color: Colors.grey),
                ),
                // peerId especial: cadastra e ja coloca neste quadrado.
                onTap: () => Navigator.of(context).pop(const QuadSlotSpec(
                  peerId: '__cadastrar__',
                  peerName: '',
                )),
              ),
              const ListTile(
                title: Text(
                  'Cliente da sessão atual',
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
              const ListTile(
                title: Text(
                  'Telas virtuais deste cliente',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  'Além dos monitores físicos: cria a tela no cliente ao escolher',
                  style: TextStyle(color: Colors.grey),
                ),
              ),
              if (_canVirtualDisplay)
                for (var v = 1; v <= kMaxVirtualDisplayCount; v++)
                  ListTile(
                    leading: const Icon(Icons.monitor_outlined,
                        color: Colors.white70),
                    title: Text(
                      '${widget.peerName} · Tela virtual $v',
                      style: const TextStyle(color: Colors.white),
                    ),
                    subtitle: const Text(
                      'Tela nova no cliente, sem monitor físico',
                      style: TextStyle(color: Colors.grey),
                    ),
                    onTap: () =>
                        Navigator.of(context).pop(QuadSlotSpec(
                      peerId: widget.peerId,
                      peerName: widget.peerName,
                      // Físicos primeiro, virtuais depois na lista
                      // de telas do cliente.
                      displayIndex: widget.displayCount + v - 1,
                      virtualIndex: v,
                    )),
                  )
              else
                const ListTile(
                  leading:
                      Icon(Icons.monitor_outlined, color: Colors.grey),
                  title: Text(
                    'Tela virtual não liberada neste cliente',
                    style: TextStyle(color: Colors.grey),
                  ),
                  subtitle: Text(
                    'Precisa do programa instalado no cliente Windows com a tela virtual',
                    style: TextStyle(color: Colors.grey),
                  ),
                ),
              const ListTile(
                title: Text(
                  'Este computador',
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold),
                ),
              ),
              // Build 33: uma linha por tela física deste PC.
              for (final tela in mrLocalDisplays())
                ListTile(
                  leading:
                      const Icon(Icons.folder_open, color: Colors.white70),
                  title: Text(
                    'Este computador · ${tela.label}',
                    style: const TextStyle(color: Colors.white),
                  ),
                  subtitle: const Text(
                    'Área de Trabalho real desta tela, neste quadrado',
                    style: TextStyle(color: Colors.grey),
                  ),
                  // peerId vazio = tela local; displayIndex = tela.
                  onTap: () => Navigator.of(context).pop(QuadSlotSpec(
                    peerId: '',
                    peerName: 'Este computador',
                    displayIndex: tela.index,
                  )),
                ),
            ],
          ),
            );
          },
        );
      },
    );
    if (chosen != null && mounted) {
      if (chosen.peerId == '__cadastrar__') {
        final novo = await _registerClientDialog();
        if (novo == null || !mounted) return;
        // Sem duplicar: ID ja cadastrado usa o cadastro que existe.
        final existente =
            _registered.where((c) => c.id == novo.id).toList();
        final cliente = existente.isNotEmpty ? existente.first : novo;
        if (existente.isEmpty) {
          final lista = await _registry.add(novo);
          if (mounted) setState(() => _registered = lista);
        }
        _localSlots.remove(index);
        // Ja entra neste quadrado; a senha e pedida uma vez
        // dentro dele e guardada, depois entra direto.
        _model.setSlot(
          index,
          QuadSlotSpec(peerId: cliente.id, peerName: cliente.name),
        );
        return;
      }
      if (chosen.peerId.isEmpty) {
        // Tela local em qualquer quadrado livre dos 8.
        _model.setSlot(index, null);
        setState(() {
          _localSlots[index] = chosen.displayIndex;
          _model.selectedIndex.value = index;
        });
        return;
      }
      _localSlots.remove(index);
      if (chosen.isVirtualDisplay) {
        // Cria a tela virtual no cliente ANTES da sessão do
        // quadrado nascer: ela espera a lista de telas crescer
        // e pousa na virtual, sem cair no último físico (pool).
        final jaLigada = _toggleVirtual(chosen.virtualIndex!, true);
        if (!jaLigada) {
          _virtualTurnedOnByQuad.add(chosen.virtualIndex!);
        }
      }
      _model.setSlot(index, chosen);
    }
  }

  /// Build 34: cadastrar cliente sem sair do quad, no MESMO
  /// cadastro do Painel DVR (nome + ID). A senha nunca fica em
  /// texto no cadastro: e pedida uma vez dentro do quadrado ao
  /// conectar e guardada pelo mecanismo de senha lembrada;
  /// depois o cliente entra direto, sem pedir de novo.
  Future<DvrClient?> _registerClientDialog() async {
    final nomeCtrl = TextEditingController();
    final idCtrl = TextEditingController();
    String? erro;
    final cliente = await showDialog<DvrClient>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF1A1A1A),
          title: const Text('Cadastrar cliente',
              style: TextStyle(color: Colors.white)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nomeCtrl,
                autofocus: true,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(
                  labelText: 'Nome do cliente',
                  hintText: 'Loja 1 — Centro',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: idCtrl,
                style: const TextStyle(color: Colors.white),
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'ID do cliente',
                  hintText: '36 569 852',
                  helperText:
                      'A senha é pedida uma vez ao abrir neste quadrado e fica guardada. Depois entra direto.',
                ),
              ),
              if (erro != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(erro!,
                      style: const TextStyle(color: Colors.redAccent)),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancelar'),
            ),
            ElevatedButton(
              onPressed: () {
                final nome = nomeCtrl.text.trim();
                final id = DvrClientRegistry.normalizeId(idCtrl.text);
                if (nome.isEmpty) {
                  setDialogState(() => erro = 'Escreva o nome do cliente.');
                  return;
                }
                if (!DvrClientRegistry.isValidId(id)) {
                  setDialogState(
                      () => erro = 'Confira o ID do cliente (só números).');
                  return;
                }
                Navigator.of(context)
                    .pop(DvrClient(id: id, name: nome, selected: true));
              },
              child: const Text('Cadastrar e abrir'),
            ),
          ],
        ),
      ),
    );
    nomeCtrl.dispose();
    idCtrl.dispose();
    return cliente;
  }
}
