// Caminho no repositório: flutter/lib/desktop/pages/dvr_panel_page.dart
// Painel DVR do MR Acesso Remoto — fase 1.
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
import 'dart:async';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';

import '../../common.dart' hide Dialog;
import '../../consts.dart';
import '../../models/dvr_client_registry.dart';
import '../../models/dvr_model.dart';
import '../../utils/multi_window_manager.dart';
import '../widgets/dvr_cell.dart';

/// Painel DVR do técnico — a janela da grade.
///
/// Uma janela só com até 8 quadros ao vivo (fase 1), cada quadro com a sua
/// sessão. O painel não verifica chave (o gancho das chaves é a fase 3).
///
/// Fechar o painel desconecta as sessões. A janela é escondida, não
/// destruída (é o padrão das subjanelas): ao abrir de novo, a grade volta
/// vazia e o técnico toca em "Logar todos".
class DvrPanelPage extends StatefulWidget {
  final Map<String, dynamic> params;

  const DvrPanelPage({Key? key, required this.params}) : super(key: key);

  @override
  State<DvrPanelPage> createState() => _DvrPanelPageState();
}

class _DvrPanelPageState extends State<DvrPanelPage> with WindowListener {
  late final DvrModel _model;
  final Map<String, GlobalKey> _cellKeys = {};
  bool _closing = false;

  int get _windowId => widget.params['windowId'] as int? ?? -1;

  @override
  void initState() {
    super.initState();
    _model = Get.put(DvrModel());
    _model.loadClients();
    windowManager.addListener(this);
    rustDeskWinManager.setMethodHandler(_dvrMethodHandler);
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    Get.delete<DvrModel>();
    super.dispose();
  }

  Future<dynamic> _dvrMethodHandler(MethodCall call, int fromWindowId) async {
    if (call.method == kWindowEventNewDvrPanel) {
      // A janela pode ter sido escondida e estar a voltar a abrir: mostra-a
      // de novo (o caminho de reutilização não mostra a janela por si).
      await windowManager.show();
      await windowManager.focus();
      // Começa com a grade vazia.
      _model.disconnectAll();
      _model.slots.clear();
      await _model.loadClients();
      return true;
    } else if (call.method == 'onDestroy') {
      _model.disconnectAll();
      _model.slots.clear();
    }
    return null;
  }

  @override
  void onWindowClose() async {
    // Sem confirmação aqui: na fase 1 não há transferência em andamento.
    // O botão "Fechar painel" confirma quando há cliente ao vivo.
    await _closePanelWindow();
    super.onWindowClose();
  }

  Future<void> _closePanelWindow() async {
    if (_closing) return;
    _closing = true;
    _model.disconnectAll();
    try {
      await saveWindowPosition(WindowType.DvrPanel, windowId: _windowId);
    } catch (_) {}
    if (_windowId >= 0) {
      final controller = WindowController.fromWindowId(_windowId);
      await controller.hide();
      await rustDeskWinManager.call(
        WindowType.Main,
        kWindowEventHide,
        {'id': _windowId},
      );
    }
    _closing = false;
  }

  Future<void> _confirmClosePanel() async {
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
    await _closePanelWindow();
  }

  Future<void> _openRegistry() async {
    await showDialog<void>(
      context: context,
      builder: (context) => _DvrRegistryDialog(model: _model),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Column(
        children: [
          _buildHeader(context),
          Expanded(child: _buildGrid(context)),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Container(
      color: Colors.black,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.asset(
              'assets/icon.png',
              height: 44,
              width: 44,
              fit: BoxFit.cover,
            ),
          ),
          const SizedBox(width: 12),
          const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'MR Acesso Remoto',
                style: TextStyle(
                  color: MyTheme.accent,
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text(
                'Painel DVR',
                style: TextStyle(color: Colors.white70, fontSize: 13),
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
          const SizedBox(width: 12),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: MyTheme.action,
            ),
            onPressed: _model.connectSelected,
            icon: const Icon(Icons.play_arrow, size: 18, color: Colors.white),
            label: const Text(
              'Logar todos',
              style: TextStyle(color: Colors.white),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: _model.disconnectAll,
            icon: const Icon(Icons.stop, size: 18),
            label: const Text('Desconectar todos'),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: _openRegistry,
            icon: const Icon(Icons.people, size: 18),
            label: const Text('Clientes'),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: _confirmClosePanel,
            icon: const Icon(Icons.close, size: 18),
            label: const Text('Fechar painel'),
          ),
        ],
      ),
    );
  }

  Widget _buildCell(DvrSlot slot) {
    final key = _cellKeys.putIfAbsent(slot.client.id, () => GlobalKey());
    return DvrCell(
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

  Widget _buildGrid(BuildContext context) {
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
      final columns = DvrModel.columnsForCount(visible.length);
      final rows = <Widget>[];
      for (var r = 0; r < (visible.length / columns).ceil(); r++) {
        final rowCells = <Widget>[];
        for (var c = 0; c < columns; c++) {
          final index = r * columns + c;
          if (index >= visible.length) break;
          rowCells.add(Expanded(child: _buildCell(visible[index])));
        }
        rows.add(Expanded(child: Row(children: _spaced(rowCells))));
      }
      return Stack(
        children: [
          Column(children: _spaced(rows)),
          // Quadros escondidos continuam montados (sessão ao vivo) mas sem
          // ocupar espaço, para a volta da tela cheia ser instantânea. A
          // chave GlobalKey do quadro preserva o estado na troca de lugar.
          ...hidden.map((s) => Offstage(child: _buildCell(s))),
        ],
      );
    });
  }

  Widget _buildEmptyState() {
    return Container(
      color: Colors.black,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.asset(
              'assets/icon.png',
              width: 160,
              height: 160,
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
              'Toque em Clientes para cadastrar as lojas e depois em '
              'Logar todos.',
              style: TextStyle(color: Colors.white70, fontSize: 14),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: MyTheme.accent,
              ),
              onPressed: _openRegistry,
              icon: const Icon(Icons.people, color: Colors.black),
              label: const Text(
                'Cadastrar clientes',
                style: TextStyle(color: Colors.black),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Diálogo de cadastro de clientes do painel DVR.
///
/// A lista fica guardada no PC do técnico. A senha NUNCA aparece aqui:
/// não há campo de senha — a senha é pedida na primeira conexão de cada
/// cliente, dentro do próprio quadro, e fica guardada no mecanismo de
/// senha lembrada do cliente.
class _DvrRegistryDialog extends StatefulWidget {
  final DvrModel model;

  const _DvrRegistryDialog({required this.model});

  @override
  State<_DvrRegistryDialog> createState() => _DvrRegistryDialogState();
}

class _DvrRegistryDialogState extends State<_DvrRegistryDialog> {
  final _nameController = TextEditingController();
  final _idController = TextEditingController();
  final _noteController = TextEditingController();
  final _tecnicoFoneController = TextEditingController();
  bool _useSavedPassword = true;
  bool _editing = false;
  String? _editingId;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    _idController.dispose();
    _noteController.dispose();
    _tecnicoFoneController.dispose();
    super.dispose();
  }

  void _startAdd() {
    setState(() {
      _editing = true;
      _editingId = null;
      _nameController.text = '';
      _idController.text = '';
      _noteController.text = '';
      _tecnicoFoneController.text = '';
      _useSavedPassword = true;
      _error = null;
    });
  }

  void _startEdit(DvrClient client) {
    setState(() {
      _editing = true;
      _editingId = client.id;
      _nameController.text = client.name;
      _idController.text = client.displayId;
      _noteController.text = client.note;
      _tecnicoFoneController.text = client.technicianPhone;
      _useSavedPassword = client.useSavedPassword;
      _error = null;
    });
  }

  Future<void> _save() async {
    final name = _nameController.text.trim();
    final id = DvrClientRegistry.normalizeId(_idController.text);
    final note = _noteController.text.trim();
  final foneDigitos = _tecnicoFoneController.text.replaceAll(RegExp(r'[^0-9]'), '');
  final technicianPhone = foneDigitos.isEmpty
      ? ''
      : (foneDigitos.startsWith('55') ? foneDigitos : '55$foneDigitos');
    if (name.isEmpty) {
      setState(() => _error = 'Escreva o nome da loja.');
      return;
    }
    if (!DvrClientRegistry.isValidId(id)) {
      setState(() => _error = 'O ID tem 9 dígitos (ex.: 36 569 852).');
      return;
    }
    final client = DvrClient(
      id: id,
      name: name,
      note: note,
      technicianPhone: technicianPhone,
      useSavedPassword: _useSavedPassword,
      selected: true,
    );
    if (_editingId == null) {
      await widget.model.addClient(client);
    } else {
      await widget.model.updateClient(client);
    }
    setState(() {
      _editing = false;
      _editingId = null;
      _error = null;
    });
  }

  Future<void> _confirmDelete(DvrClient client) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Apagar cliente'),
        content: Text(
          'Apagar ${client.name} (${client.displayId}) do cadastro?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Apagar'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.model.removeClient(client.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: const Color(0xFF121212),
      child: SizedBox(
        width: 560,
        height: 560,
        child: Column(
          children: [
            _buildDialogHeader(),
            Expanded(child: _buildList()),
            if (_editing) _buildForm(),
            _buildFooter(),
          ],
        ),
      ),
    );
  }

  Widget _buildDialogHeader() {
    return Container(
      color: Colors.black,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Image.asset(
            'assets/icon.png',
            height: 36,
            width: 36,
            fit: BoxFit.cover,
          ),
          const SizedBox(width: 12),
          const Text(
            'Clientes',
            style: TextStyle(
              color: MyTheme.accent,
              fontSize: 18,
              fontWeight: FontWeight.bold,
            ),
          ),
          const Spacer(),
          Obx(
            () => Text(
              '${widget.model.clients.length} cadastrados',
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildList() {
    return Obx(() {
      final clients = widget.model.clients;
      if (clients.isEmpty) {
        return const Center(
          child: Text(
            'Nenhum cliente cadastrado.',
            style: TextStyle(color: Colors.white70, fontSize: 14),
          ),
        );
      }
      return ListView.builder(
        itemCount: clients.length,
        itemBuilder: (context, index) {
          final client = clients[index];
          return ListTile(
            leading: Checkbox(
              value: client.selected,
              onChanged: (value) {
                if (value != null) {
                  widget.model.toggleSelect(client.id, value);
                }
              },
            ),
            title: Text(
              client.name,
              style: const TextStyle(color: Colors.white),
            ),
            subtitle: Text(
              '${client.displayId}'
              '${client.note.isEmpty ? '' : ' — ${client.note}'}'
              '${client.useSavedPassword ? '' : ' — sem senha guardada'}',
              style: TextStyle(color: Colors.grey[400]),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.edit, color: Colors.white70),
                  tooltip: 'Editar',
                  onPressed: () => _startEdit(client),
                ),
                IconButton(
                  icon: const Icon(Icons.delete, color: Colors.white70),
                  tooltip: 'Apagar',
                  onPressed: () => _confirmDelete(client),
                ),
              ],
            ),
          );
        },
      );
    });
  }

  Widget _buildForm() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: MyTheme.accent)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _nameController,
            decoration: const InputDecoration(
              labelText: 'Nome da loja',
              hintText: 'Loja 1 — Centro',
            ),
            autofocus: true,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _idController,
            decoration: InputDecoration(
              labelText: 'ID do cliente',
              hintText: '36 569 852',
              // O ID identifica a máquina: para corrigir um ID errado,
              // apaga o cliente e cadastra de novo.
              helperText: _editingId == null
                  ? null
                  : 'O ID não muda na edição.',
            ),
            keyboardType: TextInputType.number,
            readOnly: _editingId != null,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _noteController,
            decoration: const InputDecoration(
              labelText: 'Observação',
            hintText: 'caixa 2, servidor da loja…',
          ),
        ),
        const SizedBox(height: 8),
        TextField(controller: _tecnicoFoneController, decoration: const InputDecoration(labelText: 'WhatsApp do técnico', hintText: '11 96257-9428', helperText: 'Número do técnico que atende este cliente. É para ele que vai o suporte do cliente.'), keyboardType: TextInputType.phone),
        CheckboxListTile(
            title: const Text(
              'Usar senha guardada',
              style: TextStyle(color: Colors.white),
            ),
            subtitle: const Text(
              'Na primeira conexão a senha é pedida uma vez no quadro.',
              style: TextStyle(color: Colors.white70),
            ),
            value: _useSavedPassword,
            onChanged: (value) {
              if (value != null) {
                setState(() => _useSavedPassword = value);
              }
            },
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: EdgeInsets.zero,
          ),
          if (_error != null)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _error!,
                style: const TextStyle(
                  color: Color.fromARGB(255, 224, 79, 95),
                ),
              ),
            ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () {
                  setState(() {
                    _editing = false;
                    _editingId = null;
                    _error = null;
                  });
                },
                child: const Text('Cancelar'),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: MyTheme.accent,
                ),
                onPressed: _save,
                child: const Text(
                  'Salvar',
                  style: TextStyle(color: Colors.black),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFooter() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Colors.white24)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (!_editing)
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: MyTheme.accent,
              ),
              onPressed: _startAdd,
              icon: const Icon(Icons.add, color: Colors.black),
              label: const Text(
                'Adicionar cliente',
                style: TextStyle(color: Colors.black),
              ),
            ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Fechar'),
          ),
        ],
      ),
    );
  }
}
