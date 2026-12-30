// Caminho no repositório: flutter/lib/mobile/pages/dvr_mobile_page.dart
// Painel DVR do MR Acesso Remoto — grade no celular (build 21;
// botão quad abrindo os monitores do cliente na build 32; tela
// limpa sem cabeçalho na build 33; quadros escondidos sem relógio
// de animação na build 34).
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../models/dvr_model.dart';
import '../../models/mr_session_pool.dart';
import '../../update/mr_update.dart';
import '../mr_keepalive.dart';
import '../widgets/dvr_clients_sheet.dart';
import '../widgets/mr_cursor_overlay.dart';
import '../widgets/dvr_mobile_cell.dart';
import 'quad_page.dart';

/// Painel DVR no celular: grade 2x2 com até 4 clientes ao vivo.
///
/// Tocar num quadro abre ele em tela cheia sem reconectar (os outros
/// continuam montados escondidos, sessão viva); voltar retorna à grade.
/// O botão de grade (grid_view) da barra abre o quad 2x2 com os
/// monitores do cliente comandado pela barra (build 32) — a grade
/// deste painel é de CLIENTES (1 cliente = 1 quadro); quem mostra os
/// monitores de um cliente lado a lado é o quad. Voltar do quad cai
/// neste painel, no mesmo estado (grade ou tela cheia), sem
/// desconectar ninguém.
/// O cadastro de clientes fica neste aparelho. Fechar o painel
/// desconecta as sessões da grade.
class DvrMobilePage extends StatefulWidget {
  const DvrMobilePage({Key? key}) : super(key: key);

  @override
  State<DvrMobilePage> createState() => _DvrMobilePageState();
}

class _DvrMobilePageState extends State<DvrMobilePage> {
  late final DvrModel _model;
  final Map<String, GlobalKey> _cellKeys = {};
  bool _loggingIn = false;
  bool _loginPendente = false;

  /// Build 30: ações de cada quadro para a barra de funções.
  final Map<String, DvrCellActions> _cellActions = {};
  bool _showBar = true;
  Timer? _reabrirTimer;

  /// Build 32: quad aberto por cima deste painel (impede abrir dois
  /// com toque duplo no botão) e reafirmação da orientação ao voltar.
  bool _quadAberto = false;
  Timer? _orientacaoTimer;

  @override
  void initState() {
    super.initState();
    _model = DvrModel();
    // Build 30: painel DVR deitado, igual ao quad (grade 2x2 em pé
    // espreme as telas); sair devolve a orientação livre.
    _forcarDeitado();
    // Abriu o painel, a grade entra COMPLETA sozinha (build 30):
    // até 4 clientes cadastrados, marcados primeiro. Reentrar
    // depois de voltar adota as sessões que ficaram no pool.
    _model.loadClients().then((_) {
      if (!mounted) return;
      _logarTodos();
      // Reforço: quem não montou na primeira passada (cadastro
      // lendo, teto contando quadro velho) entra na segunda.
      _reabrirTimer = Timer(const Duration(milliseconds: 1600), () {
        if (mounted) _logarTodos();
      });
    });
    // Grade aberta segura o serviço de segundo plano (contagem de
    // referência: fechar um quadro não mata o serviço dos outros) e
    // avisa a atualização automática para não abrir o instalador no
    // meio das sessões.
    MrKeepalive.acquire(peerId: 'Painel DVR');
    MrUpdateService.sessionStarted();
  }

  @override
  void dispose() {
    _reabrirTimer?.cancel();
    _orientacaoTimer?.cancel();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    // Build 30: sair do painel NÃO desconecta ninguém. As células
    // devolvem as sessões ao pool ao desmontar; reabrir o painel
    // adota as mesmas, com imagem pronta. Desconectar de verdade é
    // só pelo botão explícito (quadro, "Desconectar todos" ou
    // "Fechar painel e desconectar" no Mais opções).
    MrKeepalive.release();
    MrUpdateService.sessionEnded();
    super.dispose();
  }

  /// "Logar todos" em paralelo (build 28): monta todos os quadros ao
  /// mesmo tempo. Senha e erro ficam dentro de cada quadro (build 24),
  /// não empilham mais diálogo; sessão já aquecida no pool adota com
  /// imagem pronta. Quem já está ao vivo não reinicia. No celular são
  /// no máximo 4 ao vivo; o resto espera um quadro liberar.
  Future<void> _logarTodos() async {
    if (_loggingIn) {
      // Pedido durante um login em andamento (ex.: cadastrou cliente
      // com a grade abrindo): roda de novo ao terminar, sem perder o
      // pedido.
      _loginPendente = true;
      return;
    }
    _loggingIn = true;
    try {
      // Grade completa: marcados primeiro; se sobrar lugar no teto
      // de 4, completa com os demais cadastrados. Antes, cliente
      // desmarcado (ou marcação perdida) fazia reentrar sem as 4
      // telas e ninguém entendia por quê.
      final marcados = _model.clients.where((c) => c.selected).toList();
      final resto = _model.clients.where((c) => !c.selected).toList();
      final targets = [...marcados, ...resto]
          .take(DvrModel.maxLiveCellsMobile)
          .where((c) => _model.cellConnected[c.id] != true)
          .toList();
      var live = _model.slots.where((s) => s.mounted).length;
      var ficouDeFora = false;
      for (final client in targets) {
        if (!mounted) return;
        final jaMontado =
            _model.slots.any((s) => s.client.id == client.id && s.mounted);
        if (!jaMontado && live >= DvrModel.maxLiveCellsMobile) {
          ficouDeFora = true;
          continue;
        }
        if (jaMontado) {
          // Já montado e ainda conectando: NÃO reinicia (antes o
          // "Logar todos" derrubava quem estava no meio da conexão).
          // Só tenta de novo quem passou de 60 s sem imagem, igual ao
          // botão "Tentar de novo" do quadro.
          final slot =
              _model.slots.firstWhere((s) => s.client.id == client.id);
          final startedAt = slot.startedAt;
          final travado = startedAt != null &&
              DateTime.now().difference(startedAt) >
                  const Duration(seconds: 25);
          if (!travado) continue;
        }
        _model.connectClient(client);
        if (!jaMontado) live++;
        // Sem espera entre quadros: paralelo de verdade.
      }
      if (ficouDeFora && mounted) {
        showToast(
            'No celular são ${DvrModel.maxLiveCellsMobile} clientes ao vivo por vez. Desconecte um para abrir outro.');
      }
    } finally {
      _loggingIn = false;
      if (_loginPendente && mounted) {
        _loginPendente = false;
        _logarTodos();
      }
    }
  }

  /// Fechar DE VERDADE (só pelo Mais opções): desconecta todos e
  /// sai. Voltar/X nunca passa por aqui (build 30).
  Future<void> _confirmCloseAndDisconnect() async {
    var close = true;
    if (_model.connectedCount > 0) {
      close = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('Fechar e desconectar'),
              content: const Text(
                'Isso desconecta os clientes que estão ao vivo. '
                'Para só voltar sem desconectar, use o botão de voltar. '
                'Desconectar mesmo?',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: const Text('Cancelar'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(true),
                  child: const Text('Fechar'),
                ),
              ],
            ),
          ) ??
          false;
    }
    if (!close || !mounted) return;
    MrSessionPool.closeAll();
    _model.disconnectAll();
    Navigator.of(context).pop();
  }

  /// Voltar é só voltar: tela cheia -> grade -> sai do painel,
  /// sem diálogo e sem desconectar ninguém.
  void _voltar() {
    if (_model.focusedCellId.value != null) {
      _model.focusedCellId.value = null;
      return;
    }
    Navigator.of(context).pop();
  }

  /// Painel DVR sempre deitado (build 30). Reafirmado ao voltar do
  /// quad, cujo dispose libera a orientação (build 32).
  void _forcarDeitado() {
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  /// Nome do cliente comandado pela barra, para o quad rotular os
  /// quadrados (cai para o próprio id se o cadastro não tem nome).
  String _barClientName(String id) {
    for (final slot in _model.slots) {
      if (slot.client.id == id && slot.client.name.isNotEmpty) {
        return slot.client.name;
      }
    }
    for (final client in _model.clients) {
      if (client.id == id && client.name.isNotEmpty) return client.name;
    }
    return id;
  }

  /// Build 32: botão de grade abre o QUAD de verdade — os 4
  /// quadrados com os monitores do cliente comandado pela barra
  /// (o de tela cheia, senão o primeiro da grade, mesma regra dos
  /// botões 1/2/3, teclado e mouse). Antes ele só saía da tela
  /// cheia e, já na grade, não fazia nada: apertar não abria grade
  /// nenhuma. As sessões deste painel continuam vivas por baixo
  /// (o quad adota as irmãs do pool); voltar do quad cai aqui, no
  /// mesmo estado, sem desconectar ninguém.
  Future<void> _openQuadMonitores() async {
    if (_quadAberto) return;
    final id = _barClientId;
    final actions = _barActions;
    final monitors = actions?.displayCount() ?? 0;
    if (id == null || actions == null || monitors <= 0) {
      // Sem cliente conectado (ou ainda conectando, sem saber os
      // monitores) não há quad para abrir: avisa em vez de abrir
      // quadrado vazio ou não fazer nada.
      showToast('Nenhum cliente conectado ainda. '
          'Espere um cliente conectar na grade para abrir o quad '
          'com os monitores dele.');
      return;
    }
    _quadAberto = true;
    // Teclado da tela cheia não fica aberto por cima do quad.
    FocusScope.of(context).unfocus();
    try {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => QuadPage(
            peerId: id,
            peerName: _barClientName(id),
            displayCount: monitors,
          ),
        ),
      );
    } finally {
      _quadAberto = false;
    }
    if (!mounted) return;
    // O dispose do quad libera a orientação (DeviceOrientation
    // .values) e ele roda no FIM da transição de volta: reafirmar
    // só agora seria desfeito por ele ~300 ms depois e o painel
    // ficaria em pé. Reafirma já e de novo depois da transição.
    _forcarDeitado();
    _orientacaoTimer?.cancel();
    _orientacaoTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted) _forcarDeitado();
    });
  }

  @override
  Widget build(BuildContext context) {
    // Build 49: mesma regra do quad — corpo nao encolhe no
    // automatico; so o quadro em tela cheia reserva a faixa do
    // teclado e os escondidos mantem o retangulo da grade.
    final keyboardInset = MediaQuery.of(context).viewInsets.bottom;
    return WillPopScope(
      onWillPop: () async {
        _voltar();
        return false;
      },
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        backgroundColor: MyTheme.hudBg,
        // Build 49: barra flutuando acima do teclado (antes era
        // bottomNavigationBar: com o corpo encolhendo, a grade
        // inteira mudava de tamanho com o teclado aberto).
        // Build 33: tela limpa ao abrir — sem cabeçalho em cima
        // (logo, nome, "ao vivo" saíram; pedido do Rogério no
        // teste de 19/12). A grade/tela cheia ocupa a altura toda
        // e só a barra de funções de baixo fica. Clientes e
        // Logar todos moram na barra de baixo (e seguem no Mais
        // opções); a contagem "ao vivo" virou subtítulo do item
        // Clientes no Mais opções.
        body: Stack(
          children: [
            SafeArea(child: _buildGrid(keyboardInset)),
            // Build 49: barra sempre visivel ao acessar; recolher
            // so na mao, setinha solida recuperavel acima do
            // teclado (antes a setinha transparente sumia na
            // imagem clara e ficava atras do teclado).
            if (_showBar)
              Positioned(
                left: 0,
                right: 0,
                bottom: keyboardInset,
                child: _buildFunctionBar(),
              ),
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

  /// Quadro que a barra comanda: o de tela cheia, senão o primeiro
  /// montado/conectado da grade.
  String? get _barClientId {
    final focused = _model.focusedCellId.value;
    if (focused != null) return focused;
    for (final slot in _model.slots) {
      if (slot.mounted && _cellActions.containsKey(slot.client.id)) {
        return slot.client.id;
      }
    }
    return _cellActions.keys.isEmpty ? null : _cellActions.keys.first;
  }

  DvrCellActions? get _barActions {
    final id = _barClientId;
    return id == null ? null : _cellActions[id];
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

  /// Build 30: barra de funções do Painel DVR — a mesma da sessão
  /// única e do quad: voltar, monitores 1/2/3, grade, teclado,
  /// mouse, águia, mais opções e recolher. Age no quadro em tela
  /// cheia (ou no primeiro da grade); trocar de monitor aqui troca
  /// a tela daquele quadro, sem reconectar. Build 32: o botão de
  /// grade (grid_view) abre o quad com os monitores desse cliente
  /// (igual ao grid_view da sessão única); voltar à grade de
  /// clientes tem botão próprio em tela cheia (view_module), além
  /// do X e do Mais opções. Build 33: sem cabeçalho em cima, esta
  /// barra também carrega Clientes e Logar todos.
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
          final focused = _model.focusedCellId.value;
          final actions = _barActions;
          final monitors = actions?.displayCount() ?? 0;
          final current = actions?.currentDisplay() ?? 0;
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _barButton(
                        Icons.clear,
                        focused != null
                            ? 'Voltar à grade de clientes'
                            : 'Sair do painel (sem desconectar)',
                        _voltar,
                      ),
                      for (var i = 0; i < monitors && i < 4; i++)
                        InkWell(
                          onTap: () => actions?.switchDisplay(i),
                          child: Container(
                            width: 34,
                            height: 34,
                            margin: const EdgeInsets.symmetric(horizontal: 2),
                            decoration: BoxDecoration(
                              border: Border.all(
                                color: i == current
                                    ? MyTheme.hudCyan
                                    : MyTheme.hudBorderCyan,
                                width: i == current ? 2 : 1,
                              ),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Center(
                              child: Text(
                                '${i + 1}',
                                style: TextStyle(
                                  color: i == current
                                      ? MyTheme.hudCyan
                                      : Colors.white,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                        ),
                      // Build 32: em tela cheia, voltar à grade de
                      // clientes continua a um toque (este botão, o
                      // X e o Mais opções); o grid_view é o quad
                      // dos monitores, na grade e na tela cheia.
                      if (focused != null)
                        _barButton(
                          Icons.view_module,
                          'Voltar à grade de clientes',
                          () => _model.focusedCellId.value = null,
                        ),
                      _barButton(
                        Icons.grid_view,
                        'Quad — monitores deste cliente',
                        _openQuadMonitores,
                      ),
                      _barButton(Icons.keyboard, 'Teclado', () {
                        final a = _barActions;
                        if (a == null) {
                          showToast('Nenhum cliente conectado ainda.');
                          return;
                        }
                        a.toggleKeyboard();
                      }),
                      _barButton(Icons.mouse, 'Mouse', _showMouseSheet),
                      // Build 33: Clientes e Logar todos desceram
                      // do cabeçalho removido para cá (continuam
                      // também no Mais opções). A barra rola para
                      // o lado se não couber tudo.
                      _barButton(
                        Icons.people,
                        'Clientes',
                        () => DvrClientsSheet.show(context, _model),
                      ),
                      _barButton(
                        Icons.play_circle_fill,
                        'Logar todos',
                        _logarTodos,
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Image.asset(
                          'assets/icon.png',
                          width: 28,
                          height: 28,
                          fit: BoxFit.contain,
                        ),
                      ),
                      _barButton(
                          Icons.more_vert, 'Mais opções', _showMoreSheet),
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

  void _showMouseSheet() {
    final actions = _barActions;
    if (actions == null) {
      showToast('Nenhum cliente conectado ainda.');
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
                      ? 'Usar toque direto'
                      : 'Usar mouse (arrastar movimenta o cursor)',
                  style: const TextStyle(color: Colors.white)),
              subtitle: Text(
                  actions.isMouseMode()
                      ? 'Agora: arrastar movimenta o cursor sem selecionar, toque clica onde tocou, dois toques abrem a pasta'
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
              subtitle: const Text('Toque para trocar: acompanhar ou ficar fixa', style: TextStyle(color: Colors.white54)),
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

  void _showMoreSheet() {
    final actions = _barActions;
    final focused = _model.focusedCellId.value;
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
                  focused != null ? Icons.view_module : Icons.fullscreen,
                  color: Colors.white70),
              title: Text(
                  focused != null
                      ? 'Voltar à grade de clientes'
                      : 'Tela cheia deste cliente',
                  style: const TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                if (focused != null) {
                  _model.focusedCellId.value = null;
                } else {
                  final id = _barClientId;
                  if (id != null) _model.focusedCellId.value = id;
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.grid_view, color: Colors.white70),
              title: const Text('Quad — monitores deste cliente',
                  style: TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _openQuadMonitores();
              },
            ),
            ListTile(
              leading: const Icon(Icons.people, color: Colors.white70),
              title: const Text('Clientes cadastrados',
                  style: TextStyle(color: Colors.white)),
              // Build 33: a contagem que morava no cabeçalho.
              subtitle: Text('${_model.connectedCount} ao vivo agora',
                  style: const TextStyle(color: Colors.white54)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                DvrClientsSheet.show(context, _model);
              },
            ),
            ListTile(
              leading:
                  const Icon(Icons.play_circle_fill, color: Colors.white70),
              title: const Text('Logar todos',
                  style: TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _logarTodos();
              },
            ),
            if (actions != null)
              ListTile(
                leading:
                    const Icon(Icons.open_in_full, color: Colors.white70),
                title: const Text('Sessão completa deste cliente',
                    style: TextStyle(color: Colors.white)),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  actions.openFullSession();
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
              leading: const Icon(Icons.stop_circle_outlined,
                  color: Colors.white70),
              title: const Text('Desconectar todos',
                  style: TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                MrSessionPool.closeAll();
                _model.disconnectAll();
              },
            ),
            ListTile(
              leading: const Icon(Icons.close, color: Colors.white70),
              title: const Text('Fechar painel e desconectar',
                  style: TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _confirmCloseAndDisconnect();
              },
            ),
          ],
          ),
        ),
      ),
    );
  }

  Widget _buildCell(DvrSlot slot) {
    final key = _cellKeys.putIfAbsent(slot.client.id, () => GlobalKey());
    return DvrMobileCell(
      key: key,
      client: slot.client,
      slot: slot,
      model: _model,
      onActionsReady: (id, actions) {
        if (actions == null) {
          _cellActions.remove(id);
        } else {
          _cellActions[id] = actions;
        }
      },
    );
  }

  Widget _buildGrid([double keyboardInset = 0]) {
    return Obx(() {
      final slots = _model.slots;
      final focusedId = _model.focusedCellId.value;
      if (slots.isEmpty) return _buildEmptyState();
      // Build 35: cada quadro fica SEMPRE no mesmo lugar da
      // árvore (mesmo Stack, mesma ordem da lista); abrir grande
      // só muda o retângulo dele e esconde os outros no lugar.
      // Antes o quadro em tela cheia mudava de posição na grade
      // (GlobalKey) e os escondidos iam para outra camada — o
      // mesmo caminho que abria a tela grande preta no quad.
      final columns = slots.length <= 1 ? 1 : 2;
      final rows = (slots.length / columns).ceil();
      return LayoutBuilder(
        builder: (context, constraints) {
          final area = constraints.biggest;
          // Build 37: igual ao quad — grade grande de ponta a
          // ponta, sem respiro/vão e sem sobra preta nas
          // laterais (a grade centralizada da build 36 ficou
          // pequena). Cada quadro é a fração exata da área.
          final cellW = area.width / columns;
          final cellH = area.height / rows;
          return Stack(
            children: [
              for (var i = 0; i < slots.length; i++)
                Positioned.fromRect(
                  // Build 49: tela cheia reserva a faixa do
                  // teclado; escondido mantem retangulo da grade.
                  rect: focusedId != null &&
                          slots[i].client.id == focusedId
                      ? Rect.fromLTWH(
                          0,
                          0,
                          area.width,
                          (area.height - keyboardInset)
                              .clamp(0.0, area.height))
                      : Rect.fromLTWH(
                          (i % columns) * cellW,
                          (i ~/ columns) * cellH,
                          cellW,
                          cellH,
                        ),
                  child: Offstage(
                    offstage: focusedId != null &&
                        slots[i].client.id != focusedId,
                    child: _buildCell(slots[i]),
                  ),
                ),
            ],
          );
        },
      );
    });
  }

  Widget _buildEmptyState() {
    return Container(
      color: MyTheme.hudBg,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image.asset(
                'assets/icon.png',
                width: 140,
                height: 140,
                fit: BoxFit.contain,
              ),
              const SizedBox(height: 16),
              const Text(
                'Painel DVR',
                style: TextStyle(
                  color: MyTheme.hudCyan,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Nenhum cliente na grade.',
                style: TextStyle(color: Colors.white70, fontSize: 14),
              ),
              const SizedBox(height: 4),
              const Text(
                'Toque em Cadastrar clientes: cadastrou, entra sozinho. '
                'No celular são até 4 imagens de uma vez.',
                style: TextStyle(color: Colors.white70, fontSize: 14),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: MyTheme.hudCyan,
                ),
                onPressed: () => DvrClientsSheet.show(context, _model),
                icon: const Icon(Icons.people, color: MyTheme.hudBg),
                label: const Text(
                  'Cadastrar clientes',
                  style: TextStyle(color: MyTheme.hudBg),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
