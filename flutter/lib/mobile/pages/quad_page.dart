// Caminho no repositório: flutter/lib/mobile/pages/quad_page.dart
// Quad dentro da sessão — MR Acesso Remoto (build 22; abertura em
// paralelo e transferência entre quadrados na build 28; deitado
// forçado + barra de funções igual à da sessão única na build 29;
// tela cheia limpa e destaque do monitor atual na build 33; grade
// escondida sem relógio de animação na build 34).
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

  /// Build 29: ações de cada quadrado para a barra de funções
  /// (teclado, mouse, esvaziar) agir no selecionado/tela cheia.
  final Map<int, QuadCellActions> _cellActions = {};

  /// Barra de funções visível por padrão, igual à sessão única;
  /// recolher é escolha do técnico (botão de seta), nunca some
  /// sozinha.
  bool _showBar = true;

  GlobalKey _keyFor(int index, QuadSlotSpec spec) {
    final id =
        'quad-$index-${spec.peerId}-${spec.displayIndex}-${_model.nonces[index]}';
    return _cellKeys.putIfAbsent(id, () => GlobalKey());
  }

  @override
  void initState() {
    super.initState();
    // Build 29: abrir o quad FORÇA o celular deitado (4 telas em pé
    // não cabem); fechar devolve a orientação livre no dispose.
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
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
    // Build 29: volta ao normal — orientação livre, como estava
    // antes de abrir o quad.
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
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
        backgroundColor: MyTheme.hudBg,
        // Build 29: sem AppBar roubando altura em deitado. O título,
        // o voltar e a águia moram na barra de funções de baixo —
        // a MESMA barra da sessão única (fechar, monitores 1/2/3,
        // quad, teclado, mouse, mais opções, recolher), presente
        // dentro do quad e agindo no quadrado selecionado.
        floatingActionButton: _showBar
            ? null
            : FloatingActionButton(
                mini: true,
                backgroundColor: MyTheme.hudCyan,
                tooltip: 'Mostrar barra de funções',
                onPressed: () => setState(() => _showBar = true),
                child: Icon(Icons.expand_less, color: MyTheme.hudBg),
              ),
        bottomNavigationBar: _showBar ? _buildFunctionBar() : null,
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
                      // Build 34: com um quadrado em tela cheia, a
                      // grade escondida fica sem relógio de animação
                      // (TickerMode desligado: o girando do
                      // "Conectando" e afins param de pedir quadro);
                      // as células escondidas também pintam paradas
                      // e decodificam devagar (ver quad_cell).
                      TickerMode(
                        enabled: focused == null,
                        child: Offstage(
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
                      ),
                      if (focused != null)
                        // Build 33: tela cheia limpa — sem o
                        // respiro de 6 da grade; o quadrado aberto
                        // grande ocupa a área toda e só a barra de
                        // baixo fica. A grade mantém o respiro.
                        Positioned.fill(
                          child: _buildSlot(focused, fullscreen: true),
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

  /// Quadrado que a barra de funções comanda: o de tela cheia, ou o
  /// selecionado no quad.
  int get _barIndex =>
      _model.focusedIndex.value ?? _model.selectedIndex.value ?? 0;

  QuadCellActions? get _barActions => _cellActions[_barIndex];

  /// Trocar tela 1/2/3 da barra: coloca o monitor escolhido do
  /// cliente do quadrado comandado (o aberto grande, ou o
  /// selecionado na grade) nesse quadrado — o quad escolhe
  /// cliente/tela e a barra navega nas telas daquele cliente
  /// (mesma regra de duplicidade da folha "Trocar tela").
  /// Build 33: antes mirava sempre o cliente de onde o quad foi
  /// aberto; se o quadrado comandado era de outro cliente
  /// (colocado pelo "Trocar tela"), apertar 1/2/3 trocava o
  /// cliente do quadrado em vez de navegar nos monitores dele.
  /// Quadrado vazio (tela virtual) continua caindo para o
  /// cliente de origem.
  void _switchMonitor(int monitor) {
    final index = _barIndex;
    final atual = _model.slots[index];
    final peerId = atual?.peerId ?? widget.peerId;
    final peerName = atual?.peerName ?? widget.peerName;
    // Build 30: nada de armadilha. Tocar no monitor que já está
    // neste quadrado não remonta a célula (antes remontava e a
    // tela cheia nascia preta reconectando); tocar num monitor que
    // já está em outro quadrado abre AQUELE quadrado em tela cheia,
    // em vez de travar com aviso.
    if (atual != null && atual.displayIndex == monitor) {
      _model.focusedIndex.value = index;
      return;
    }
    final outro = _model.slots.asMap().entries.where((e) =>
        e.key != index &&
        e.value != null &&
        e.value!.peerId == peerId &&
        e.value!.displayIndex == monitor);
    if (outro.isNotEmpty) {
      _model.selectedIndex.value = outro.first.key;
      _model.focusedIndex.value = outro.first.key;
      showToast(
          'Monitor ${monitor + 1} já estava no quadrado ${outro.first.key + 1} — abri ele em tela cheia.');
      return;
    }
    _model.setSlot(
      index,
      QuadSlotSpec(
        peerId: peerId,
        peerName: peerName,
        displayIndex: monitor,
      ),
    );
  }

  Widget _barButton(IconData icon, String tooltip, VoidCallback? onPressed,
      {bool active = false}) {
    return IconButton(
      icon: Icon(icon,
          color: active ? MyTheme.hudCyan : Colors.white, size: 22),
      tooltip: tooltip,
      onPressed: onPressed,
    );
  }

  /// Build 29: barra de funções do MR Acesso Remoto dentro do quad,
  /// espelhando a da sessão única — fechar/voltar, monitores
  /// 1/2/3, quad, teclado, mouse, águia, mais opções e recolher.
  /// Teclado/mouse/mais agem no quadrado selecionado (ou no de tela
  /// cheia). Conversa da sessão principal não entra aqui: ela é da
  /// sessão de baixo e volta ao fechar o quad. Build 33: os
  /// monitores 1/2/3 são os do cliente do quadrado comandado, com
  /// o atual destacado.
  Widget _buildFunctionBar() {
    return Container(
      decoration: const BoxDecoration(
        border: Border(
          top: BorderSide(color: MyTheme.hudCyan, width: 1.5),
        ),
      ),
      child: BottomAppBar(
        elevation: 10,
        color: MyTheme.hudPanel,
        child: Obx(() {
          final focused = _model.focusedIndex.value;
          // Build 33: os botões 1/2/3 são os monitores do cliente
          // do quadrado comandado (aberto grande ou selecionado),
          // com o monitor atual destacado — igual à barra do
          // painel DVR. Para o cliente de origem sabemos quantos
          // monitores ele tem; para outro cliente colocado pelo
          // "Trocar tela" mostramos até 4, igual à folha dele.
          final barSlot = _model.slots[_barIndex];
          final doClienteDeOrigem =
              barSlot == null || barSlot.peerId == widget.peerId;
          final monitors = doClienteDeOrigem
              ? (widget.displayCount < 1 ? 1 : widget.displayCount)
              : 4;
          final currentMonitor = barSlot?.displayIndex;
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _barButton(Icons.clear, 'Voltar à sessão', () async {
                    if (await _confirmClose() && mounted) {
                      Navigator.of(context).pop();
                    }
                  }),
                  // Monitores 1/2/3... do cliente do quadrado
                  // comandado, com o atual destacado em ciano
                  // (build 33; antes nenhum se destacava e não
                  // dava para saber qual tela estava aberta).
                  for (var i = 0; i < monitors && i < 4; i++)
                    Tooltip(
                      message: i == currentMonitor
                          ? 'Monitor ${i + 1} — aberto agora'
                          : 'Monitor ${i + 1}',
                      child: InkWell(
                        onTap: () => _switchMonitor(i),
                        child: Container(
                          width: 34,
                          height: 34,
                          margin: const EdgeInsets.symmetric(horizontal: 2),
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: i == currentMonitor
                                  ? MyTheme.hudCyan
                                  : MyTheme.hudBorderCyan,
                              width: i == currentMonitor ? 2 : 1,
                            ),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Center(
                            child: Text(
                              '${i + 1}',
                              style: TextStyle(
                                color: i == currentMonitor
                                    ? MyTheme.hudCyan
                                    : Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  _barButton(
                    Icons.grid_view,
                    focused != null ? 'Voltar ao quad' : 'Quad — 4 telas',
                    () {
                      if (focused != null) {
                        _model.focusedIndex.value = null;
                      }
                    },
                    active: focused == null,
                  ),
                  _barButton(Icons.keyboard, 'Teclado', () {
                    final actions = _barActions;
                    if (actions == null) {
                      showToast('Selecione um quadrado conectado primeiro.');
                      return;
                    }
                    actions.toggleKeyboard();
                  }),
                  _barButton(Icons.mouse, 'Mouse', _showMouseSheet),
                  // Águia oficial transparente, sem corte e sem
                  // quadrado preto (dourado só na marca).
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Image.asset(
                      'assets/icon.png',
                      width: 28,
                      height: 28,
                      fit: BoxFit.contain,
                    ),
                  ),
                  _barButton(Icons.more_vert, 'Mais opções', _showMoreSheet),
                ],
                  ),
                ),
              ),
              _barButton(Icons.expand_more, 'Recolher barra',
                  () => setState(() => _showBar = false)),
            ],
          );
        }),
      ),
    );
  }

  /// Mouse do quadrado comandado: clique e rolagem na posição atual
  /// do cursor do cliente, sem precisar abrir tela cheia.
  void _showMouseSheet() {
    final actions = _barActions;
    if (actions == null) {
      showToast('Selecione um quadrado conectado primeiro.');
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: MyTheme.hudPanel,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(
                  actions.isMouseMode() ? Icons.touch_app : Icons.mouse,
                  color: MyTheme.hudCyan),
              title: Text(
                  actions.isMouseMode()
                      ? 'Usar toque direto'
                      : 'Usar mouse (arrastar movimenta o cursor)',
                  style: const TextStyle(color: Colors.white)),
              subtitle: Text(
                  actions.isMouseMode()
                      ? 'Agora: arrastar movimenta o cursor, toque clica nele'
                      : 'Agora: o dedo clica e arrasta onde toca',
                  style: const TextStyle(color: Colors.white54)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                actions.toggleMouseMode();
              },
            ),
            ListTile(
              leading: const Icon(Icons.mouse, color: Colors.white70),
              title: const Text('Clique esquerdo',
                  style: TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                actions.clickLeft();
              },
            ),
            ListTile(
              leading: const Icon(Icons.mouse, color: Colors.white70),
              title: const Text('Clique direito',
                  style: TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                actions.clickRight();
              },
            ),
            ListTile(
              leading:
                  const Icon(Icons.keyboard_arrow_up, color: Colors.white70),
              title: const Text('Rolar para cima',
                  style: TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                actions.scrollUp();
              },
            ),
            ListTile(
              leading:
                  const Icon(Icons.keyboard_arrow_down, color: Colors.white70),
              title: const Text('Rolar para baixo',
                  style: TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                actions.scrollDown();
              },
            ),
          ],
        ),
      ),
    );
  }

  /// Mais opções do quadrado comandado (as mesmas da mini-barra).
  void _showMoreSheet() {
    final index = _barIndex;
    final focused = _model.focusedIndex.value == index;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: MyTheme.hudPanel,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(
                  focused ? Icons.grid_view : Icons.fullscreen,
                  color: Colors.white70),
              title: Text(focused ? 'Voltar ao quad' : 'Tela cheia',
                  style: const TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _model.focusedIndex.value = focused ? null : index;
              },
            ),
            ListTile(
              leading: const Icon(Icons.swap_horiz, color: Colors.white70),
              title: const Text('Trocar tela',
                  style: TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _showSlotSheet(index);
              },
            ),
            ListTile(
              leading: const Icon(Icons.drive_folder_upload,
                  color: Colors.white70),
              title: const Text('Transferir pasta/arquivo',
                  style: TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                showQuadCellTransferMenu(context, index);
              },
            ),
            ListTile(
              leading: const Icon(Icons.close, color: Colors.white70),
              title: const Text('Esvaziar quadrado',
                  style: TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _barActions?.closeCell();
              },
            ),
          ],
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
      return Container(color: MyTheme.hudBg);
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
      onActionsReady: (i, actions) {
        if (actions == null) {
          _cellActions.remove(i);
        } else {
          _cellActions[i] = actions;
        }
      },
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
                backgroundColor: MyTheme.hudCyan,
              ),
              icon: Icon(Icons.add, color: MyTheme.hudBg),
              label: const Text(
                'Adicionar tela',
                style: TextStyle(color: MyTheme.hudBg),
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
              // Build 30: tela que já está em outro quadrado não
              // trava mais — fecha a folha e abre aquele quadrado.
              final outro = _model.slots.asMap().entries.where((e) =>
                  e.key != index &&
                  e.value != null &&
                  e.value!.peerId == chosen.peerId &&
                  e.value!.displayIndex == chosen.displayIndex);
              if (outro.isNotEmpty) {
                Navigator.of(sheetContext).pop();
                _model.selectedIndex.value = outro.first.key;
                _model.focusedIndex.value = outro.first.key;
                showToast(
                    'Essa tela já estava no quadrado ${outro.first.key + 1} — abri ele em tela cheia.');
                return;
              }
              final atual = _model.slots[index];
              if (atual != null &&
                  atual.peerId == chosen.peerId &&
                  atual.displayIndex == chosen.displayIndex) {
                Navigator.of(sheetContext).pop();
                _model.focusedIndex.value = index;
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
                            backgroundColor: MyTheme.hudCyan,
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
                            style: TextStyle(color: MyTheme.hudBg),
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
