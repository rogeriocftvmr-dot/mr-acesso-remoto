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
import '../widgets/mr_cursor_overlay.dart';
import '../../update/mr_build_info.dart';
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
/// isso. Build 41 (pedido dele em 23/12): o mouse anda livre pela
/// tela toda atravessando os quadrados com o dedo; segurar e
/// arrastar uma pasta de um quadrado e soltar em outro transfere
/// (escolha do item confirmada na folha, destino já marcado);
/// segurar parado numa pasta é clique direito + mandar para
/// outra tela do quad.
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

  /// Build 49 (regressao cobrada 30/12): barra de funcoes
  /// (teclado/mouse/telas/quad) SEMPRE visivel ao acessar as
  /// telas; nao recolhe sozinha (antes sumia em 5 s contados da
  /// abertura, antes de as telinhas carregarem). Recolher so na
  /// mao; a setinha solida traz de volta, acima do teclado.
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
    // Build 45: tela cheia de verdade no quad (sem barra de
    // status roubando altura); volta ao normal no dispose.
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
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
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
        overlays: SystemUiOverlay.values);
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
    // Build 49: faixa do teclado. O corpo nao encolhe no
    // automatico; so o quadrado em tela cheia reserva a faixa
    // (imagem sobe acima do teclado, linha de escrever visivel)
    // e os escondidos mantem retangulo cheio da grade — antes o
    // corpo inteiro encolhia, o monitor 3 (linha de baixo)
    // mudava de tamanho escondido e voltava preto.
    final keyboardInset = MediaQuery.of(context).viewInsets.bottom;
    return WillPopScope(
      onWillPop: _confirmClose,
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        backgroundColor: MyTheme.hudBg,
        // Build 29: sem AppBar roubando altura em deitado. O título,
        // o voltar e a águia moram na barra de funções de baixo —
        // a MESMA barra da sessão única (fechar, monitores 1/2/3,
        // quad, teclado, mouse, mais opções, recolher), presente
        // dentro do quad e agindo no quadrado selecionado.
        // Build 45: sem bottomNavigationBar roubando altura; a
        // barra entra como camada no Stack do corpo, por cima.
        body: Stack(
          children: [
            SafeArea(
              top: false,
              bottom: false,
              child: Column(
            children: [
              // Build 28: faixa do copiado (some quando não há cópia).
              const MrQuadClipboardBar(),
              Expanded(
                child: Obx(() {
                  final focused = _model.focusedIndex.value;
                  // Build 35: cada quadrado fica SEMPRE no mesmo
                  // lugar da árvore (mesmo Stack, mesma ordem);
                  // abrir grande só muda o retângulo dele e
                  // esconde os outros no lugar. Antes a célula em
                  // tela cheia mudava de lugar com GlobalKey,
                  // saindo de dentro do Offstage/TickerMode da
                  // grade para uma camada nova — e a tela grande
                  // nascia preta pura (nem o fundo HUD pintava),
                  // mesmo com o quadrado vivo na grade.
                  return LayoutBuilder(
                    builder: (context, constraints) {
                      final area = constraints.biggest;
                      return Stack(
                        children: [
                          for (var i = 0; i < 4; i++)
                            Positioned.fromRect(
                              rect: _slotRect(i, focused, area, keyboardInset),
                              child: Offstage(
                                offstage:
                                    focused != null && focused != i,
                                child: _buildSlot(i),
                              ),
                            ),
                        ],
                      );
                    },
                  );
                }),
              ),
                ],
              ),
            ),
            // Build 45: barra flutuando por cima do fundo, sem
            // encolher a imagem; nao recolhe sozinha (build 49).
            if (_showBar)
              Positioned(
                left: 0,
                right: 0,
                bottom: keyboardInset,
                child: Material(
                  color: Colors.transparent,
                  child: Opacity(
                    opacity: 0.92,
                    child: _buildFunctionBar(),
                  ),
                ),
              ),
            // Build 49: recolheu na mao, a setinha solida fica
            // visivel e recuperavel, acima do teclado aberto.
            if (!_showBar)
              Positioned(
                right: 12,
                bottom: keyboardInset + 12,
                child: FloatingActionButton(
                  mini: true,
                  backgroundColor: MyTheme.hudCyan,
                  tooltip: 'Mostrar barra de funções',
                  onPressed: () => setState(() => _showBar = true),
                  child: Icon(Icons.expand_less, color: MyTheme.hudBg),
                ),
              ),
          ],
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
      // Build 35: sem aviso e sem escolha — abre aquele quadrado.
      _model.selectedIndex.value = outro.first.key;
      _model.focusedIndex.value = outro.first.key;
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
                  // Build 50: numero da versao visivel no quad,
                  // so rotulo na barra que ja rola; grade, mouse,
                  // teclado e sessoes iguais a build 49 aprovada.
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Text(
                      'Versão ${MrBuildInfo.currentBuild}',
                      style: const TextStyle(
                        color: MyTheme.hudCyan,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  _barButton(Icons.more_vert, 'Mais opções', _showMoreSheet),
                ],
                  ),
                ),
              ),
              _barButton(Icons.expand_more, 'Recolher barra',
                  () {
                                    setState(() => _showBar = false);
                  }),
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
      isScrollControlled: true,
      backgroundColor: MyTheme.hudPanel,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(
                  actions.isMouseMode() ? Icons.touch_app : Icons.mouse,
                  color: MyTheme.hudCyan),
              title: Text(
                  actions.isMouseMode()
                      ? 'Usar toque direto (clica onde toca)'
                      : 'Usar mouse (cursor fica e o dedo movimenta)',
                  style: const TextStyle(color: Colors.white)),
              subtitle: Text(
                  actions.isMouseMode()
                      ? 'Agora: o mouse fica onde está e arrastar movimenta ele, toque clica onde o mouse está, dois toques abrem'
                      : 'Agora: o dedo clica e arrasta onde toca',
                  style: const TextStyle(color: Colors.white54)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                actions.toggleMouseMode();
              },
            ),
            ListTile(
              leading: Icon(actions.isFollowScreen() ? Icons.center_focus_strong : Icons.center_focus_weak, color: Colors.white70),
              title: Text(actions.isFollowScreen() ? 'Tela acompanha o mouse (ligado)' : 'Tela fixa (mouse anda sozinho)', style: const TextStyle(color: Colors.white)),
              subtitle: const Text('Ampliado: dois dedos deslizando passeiam a tela; pinça afasta e volta enquadrado', style: TextStyle(color: Colors.white54)),
              onTap: () { actions.toggleFollowScreen(); Navigator.of(sheetContext).pop(); },
            ),
            // Build 48 (video dele 28/12): maior e menor LADO A
            // LADO na mesma linha. Antes eram duas linhas e a
            // folha cortava embaixo do 'Mouse maior' -- o menor
            // existia mas nao aparecia ("tem que ter a parte de
            // ficar menor tambem, nao so maior; tem espaco").
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextButton.icon(
                      icon: const Icon(Icons.zoom_out, color: Colors.white70),
                      label: const Text('Mouse menor',
                          style: TextStyle(color: Colors.white)),
                      onPressed: () {
                        MrCursorPrefs.smaller();
                        showToast('Mouse menor');
                      },
                    ),
                  ),
                  Expanded(
                    child: TextButton.icon(
                      icon: const Icon(Icons.zoom_in, color: Colors.white70),
                      label: const Text('Mouse maior',
                          style: TextStyle(color: Colors.white)),
                      onPressed: () {
                        MrCursorPrefs.bigger();
                        showToast('Mouse maior');
                      },
                    ),
                  ),
                ],
              ),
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
      ),
    );
  }

  /// Mais opções do quadrado comandado (as mesmas da mini-barra).
  void _showMoreSheet() {
    final index = _barIndex;
    final focused = _model.focusedIndex.value == index;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: MyTheme.hudPanel,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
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
            // Build 39: ligacao de voz no menu; voz do tecnico SO
            // pelo botao com permissao do cliente, nunca automatica.
            ListTile(
              leading: const Icon(Icons.call, color: Colors.white70),
              title: const Text('Ligação de voz', style: TextStyle(color: Colors.white)),
              subtitle: const Text('Pede permissão ao cliente para falar',
                  style: TextStyle(color: Colors.white54)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                bind.sessionRequestVoiceCall(sessionId: gFFI.sessionId);
              },
            ),
            ListTile(
              leading: const Icon(Icons.swap_horiz, color: Colors.white70),
              title: const Text('Trocar tela',
                  style: TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _trocarTelaAutomatico(index);
              },
            ),
            ListTile(
              leading: const Icon(Icons.drive_folder_upload,
                  color: Colors.white70),
              title: const Text('Transferir pasta/arquivo',
                  style: TextStyle(color: Colors.white)),
              subtitle: const Text(
                  'Na grade: arrastar atravessa os quadrados; '
                  'segurar e arrastar a pasta para outro quadrado '
                  'e soltar transfere; segurar parado numa pasta '
                  'manda para outra tela',
                  style: TextStyle(color: Colors.white54)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                showQuadCellTransferMenu(context, index);
              },
            ),
            // Build 42: Mouse maior/menor TAMBEM no menu
            // principal (era so no menu do mouse e ele nao
            // achava). Funciona na hora e guarda no aparelho.
            // Build 48 (video dele 28/12): maior e menor LADO A
            // LADO na mesma linha. Antes eram duas linhas e a
            // folha cortava embaixo do 'Mouse maior' -- o menor
            // existia mas nao aparecia ("tem que ter a parte de
            // ficar menor tambem, nao so maior; tem espaco").
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextButton.icon(
                      icon: const Icon(Icons.zoom_out, color: Colors.white70),
                      label: const Text('Mouse menor',
                          style: TextStyle(color: Colors.white)),
                      onPressed: () {
                        MrCursorPrefs.smaller();
                        showToast('Mouse menor');
                      },
                    ),
                  ),
                  Expanded(
                    child: TextButton.icon(
                      icon: const Icon(Icons.zoom_in, color: Colors.white70),
                      label: const Text('Mouse maior',
                          style: TextStyle(color: Colors.white)),
                      onPressed: () {
                        MrCursorPrefs.bigger();
                        showToast('Mouse maior');
                      },
                    ),
                  ),
                ],
              ),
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
      ),
    );
  }

  /// Retângulo do quadrado (build 37 — correção do Rogério em
  /// 21/12 à noite: a grade centralizada da build 36 ficou
  /// pequena, com sobra preta nas laterais; o quadro tem que
  /// ficar GRANDE). A grade 2x2 ocupa a tela deitada inteira,
  /// de ponta a ponta, sem respiro e sem vão: cada quadrado é
  /// exatamente metade da largura por metade da altura, e a
  /// imagem do monitor preenche o quadrado em cover (célula).
  /// Aberto grande, o retângulo é a área toda (a célula não
  /// muda de lugar na árvore, só de tamanho — build 35).
  Rect _slotRect(int index, int? focused, Size area,
      [double keyboardInset = 0]) {
    // Build 49: tela cheia reserva a faixa do teclado (imagem
    // encolhe/sobe, base visivel); quadrado escondido mantem o
    // retangulo da grade intocado, sem mudar de tamanho atras
    // do teclado — monitor 3 nao volta preto.
    if (focused == index) {
      final h = (area.height - keyboardInset).clamp(0.0, area.height);
      return Rect.fromLTWH(0, 0, area.width, h);
    }
    final w = area.width / 2;
    final h = area.height / 2;
    final col = index % 2;
    final row = index ~/ 2;
    return Rect.fromLTWH(col * w, row * h, w, h);
  }

  Widget _buildSlot(int index) {
    final spec = _model.slots[index];
    if (spec == null) {
      return _buildEmptySlot(index);
    }
    // A chave global inclui cliente + monitor + geração: trocar o
    // quadrado remonta só ele. Abrir/voltar da tela grande NÃO
    // remonta nem muda a célula de lugar (build 35): a sessão e a
    // imagem continuam as mesmas, só o retângulo cresce.
    return QuadCell(
      key: _keyFor(index, spec),
      index: index,
      spec: spec,
      model: _model,
      startDelay: Duration.zero,
      // Build 35: trocar tela é automático, sem folha de escolha.
      onChangeSlot: () => _trocarTelaAutomatico(index),
      onActionsReady: (i, actions) {
        if (actions == null) {
          _cellActions.remove(i);
        } else {
          _cellActions[i] = actions;
        }
      },
    );
  }

  /// Build 35: "Trocar tela" sem pedir escolha — avança sozinho
  /// para o próximo monitor do mesmo cliente que ainda não está
  /// em outro quadrado. Quadrado vazio ganha a próxima tela livre
  /// automaticamente. Ele não quer escolher tela: automático.
  void _trocarTelaAutomatico(int index) {
    final atual = _model.slots[index];
    if (atual == null) {
      _adicionarAutomatico(index);
      return;
    }
    final total = atual.peerId == widget.peerId
        ? (widget.displayCount < 1 ? 1 : widget.displayCount)
        : 4;
    for (var passo = 1; passo <= total; passo++) {
      final monitor = (atual.displayIndex + passo) % total;
      final ocupado = _model.slots.asMap().entries.any((e) =>
          e.key != index &&
          e.value != null &&
          e.value!.peerId == atual.peerId &&
          e.value!.displayIndex == monitor);
      if (ocupado) continue;
      _model.setSlot(
        index,
        QuadSlotSpec(
          peerId: atual.peerId,
          peerName: atual.peerName,
          displayIndex: monitor,
        ),
      );
      return;
    }
    showToast('Todas as telas deste cliente já estão no quad.');
  }

  /// Build 35: quadrado vazio recebe a próxima tela livre sem
  /// folha de escolha: primeiro um monitor do cliente atual que
  /// ainda não está no quad; depois o primeiro cliente cadastrado
  /// que ainda não está no quad.
  Future<void> _adicionarAutomatico(int index) async {
    final total = widget.displayCount < 1 ? 1 : widget.displayCount;
    for (var monitor = 0; monitor < total; monitor++) {
      final ocupado = _model.slots.any((s) =>
          s != null &&
          s.peerId == widget.peerId &&
          s.displayIndex == monitor);
      if (ocupado) continue;
      _model.setSlot(
        index,
        QuadSlotSpec(
          peerId: widget.peerId,
          peerName: widget.peerName,
          displayIndex: monitor,
        ),
      );
      return;
    }
    final clients = await DvrClientRegistry().load();
    if (!mounted) return;
    for (final client in clients) {
      final ocupado =
          _model.slots.any((s) => s != null && s.peerId == client.id);
      if (ocupado) continue;
      _model.setSlot(
        index,
        QuadSlotSpec(peerId: client.id, peerName: client.name),
      );
      return;
    }
    showToast('Todas as telas já estão no quad.');
  }

  /// Quadrado virtual vazio: águia + botão para colocar uma tela.
  Widget _buildEmptySlot(int index) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _adicionarAutomatico(index),
      child: Container(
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
            // Build 38: sem botao azul sobre o quad; texto
            // transparente e o quadrado vazio inteiro e o toque.
            const Text(
              '+ Adicionar tela',
              style: TextStyle(color: Colors.white70, fontSize: 14),
            ),
          ],
        ),
      ),
      ),
    );
  }
}
