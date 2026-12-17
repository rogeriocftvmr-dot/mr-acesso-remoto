// Caminho no repositório: flutter/lib/mobile/pages/dvr_mobile_page.dart
// Painel DVR do MR Acesso Remoto — grade no celular (build 21).
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../models/dvr_model.dart';
import '../../models/mr_session_pool.dart';
import '../../update/mr_update.dart';
import '../mr_keepalive.dart';
import '../widgets/dvr_clients_sheet.dart';
import '../widgets/dvr_mobile_cell.dart';

/// Painel DVR no celular: grade 2x2 com até 4 clientes ao vivo.
///
/// Tocar num quadro abre ele em tela cheia sem reconectar (os outros
/// continuam montados escondidos, sessão viva); voltar retorna à grade.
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

  @override
  void initState() {
    super.initState();
    _model = DvrModel();
    // Abriu o painel, os clientes marcados entram sozinhos (build 23):
    // ninguém precisa apertar "Logar todos". O botão continua como
    // reforço manual para quem ficou de fora ou falhou.
    _model.loadClients().then((_) {
      if (mounted) _logarTodos();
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
    _model.disconnectAll();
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
      final targets = _model.clients
          .where((c) => c.selected && _model.cellConnected[c.id] != true)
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
                  const Duration(seconds: 60);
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

  Future<void> _confirmClose() async {
    var close = true;
    if (_model.connectedCount > 0) {
      close = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('Fechar o painel DVR'),
              content: const Text(
                'Fechar o painel desconecta os clientes que estão ao vivo. '
                'Fechar mesmo?',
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
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return WillPopScope(
      onWillPop: () async {
        // Em tela cheia, o voltar do celular retorna à grade.
        if (_model.focusedCellId.value != null) {
          _model.focusedCellId.value = null;
          return false;
        }
        await _confirmClose();
        return false;
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Column(
            children: [
              _buildHeader(),
              Expanded(child: _buildGrid()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Container(
      color: Colors.black,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.asset(
              'assets/icon.png',
              height: 40,
              width: 40,
              fit: BoxFit.cover,
            ),
          ),
          const SizedBox(width: 10),
          const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'MR Acesso Remoto',
                style: TextStyle(
                  color: MyTheme.accent,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text(
                'Painel DVR',
                style: TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ],
          ),
          const Spacer(),
          Obx(
            () => Text(
              '${_model.connectedCount} ao vivo',
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.people, color: Colors.white70),
            tooltip: 'Clientes',
            onPressed: () => DvrClientsSheet.show(context, _model),
          ),
          IconButton(
            icon: const Icon(Icons.stop_circle_outlined, color: Colors.white70),
            tooltip: 'Desconectar todos',
            onPressed: () {
              // Desconectar todos é fechar de verdade, não devolver
              // ao pool. (Fechar a página, sim, devolve: reabrir a
              // grade adota as sessões aquecidas.)
              MrSessionPool.closeAll();
              _model.disconnectAll();
            },
          ),
          IconButton(
            icon: const Icon(Icons.close, color: Colors.white70),
            tooltip: 'Fechar painel',
            onPressed: _confirmClose,
          ),
          // Só o ícone: com o texto "Logar todos" o cabeçalho estourava
          // a largura do celular em pé. Como agora entra sozinho, o
          // botão é reforço manual.
          IconButton(
            icon: const Icon(Icons.play_circle_fill, color: MyTheme.accent),
            tooltip: 'Logar todos',
            onPressed: _logarTodos,
          ),
        ],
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
    );
  }

  List<Widget> _spaced(List<Widget> children) {
    final spaced = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) spaced.add(const SizedBox(width: 6, height: 6));
      spaced.add(children[i]);
    }
    return spaced;
  }

  Widget _buildGrid() {
    return Obx(() {
      final slots = _model.slots;
      final focusedId = _model.focusedCellId.value;
      if (slots.isEmpty) return _buildEmptyState();
      final visible = focusedId == null
          ? slots
          : slots.where((s) => s.client.id == focusedId).toList();
      final hidden = focusedId == null
          ? <DvrSlot>[]
          : slots.where((s) => s.client.id != focusedId).toList();
      // No celular a grade é 1 ou 2x2 (teto de 4 ao vivo).
      final columns = visible.length <= 1 ? 1 : 2;
      final rows = <Widget>[];
      for (var r = 0; r < (visible.length / columns).ceil(); r++) {
        final rowCells = <Widget>[];
        for (var c = 0; c < columns; c++) {
          final index = r * columns + c;
          if (index >= visible.length) {
            rowCells.add(const Expanded(child: SizedBox.shrink()));
          } else {
            rowCells.add(Expanded(child: _buildCell(visible[index])));
          }
        }
        rows.add(Expanded(child: Row(children: _spaced(rowCells))));
      }
      return Padding(
        padding: const EdgeInsets.all(6),
        child: Stack(
          children: [
            Column(children: _spaced(rows)),
            // Quadros escondidos continuam montados (sessão ao vivo)
            // sem ocupar espaço: a volta da tela cheia é instantânea e
            // ninguém reconecta. A GlobalKey preserva o estado.
            ...hidden.map((s) => Offstage(child: _buildCell(s))),
          ],
        ),
      );
    });
  }

  Widget _buildEmptyState() {
    return Container(
      color: Colors.black,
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
                  color: MyTheme.accent,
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
                  backgroundColor: MyTheme.accent,
                ),
                onPressed: () => DvrClientsSheet.show(context, _model),
                icon: const Icon(Icons.people, color: Colors.black),
                label: const Text(
                  'Cadastrar clientes',
                  style: TextStyle(color: Colors.black),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
