// Caminho no repositório: flutter/lib/mobile/widgets/dvr_clients_sheet.dart
// Painel DVR do MR Acesso Remoto — cadastro de clientes no celular
// (build 21). NADA com o nome do aplicativo original aparece em nenhum
// texto visível deste arquivo.
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../models/dvr_client_registry.dart';
import '../../models/dvr_model.dart';

/// Cadastro de clientes do painel DVR no celular (folha de baixo).
///
/// É a mesma tela de clientes do PC, guardada neste aparelho na opção
/// 'dvr-clients' (não sincroniza com o PC — cada aparelho tem o seu
/// cadastro). A senha NUNCA aparece aqui: não há campo de senha — ela é
/// pedida na primeira conexão de cada cliente e fica guardada no
/// mecanismo de senha lembrada.
class DvrClientsSheet extends StatefulWidget {
  final DvrModel model;

  const DvrClientsSheet({Key? key, required this.model}) : super(key: key);

  /// Abre o cadastro por cima da grade.
  static Future<void> show(BuildContext context, DvrModel model) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: MyTheme.hudPanel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (context) => DvrClientsSheet(model: model),
    );
  }

  @override
  State<DvrClientsSheet> createState() => _DvrClientsSheetState();
}

class _DvrClientsSheetState extends State<DvrClientsSheet> {
  final _nameController = TextEditingController();
  final _idController = TextEditingController();
  final _noteController = TextEditingController();
  final _tecnicoFoneController = TextEditingController();
  bool _useSavedPassword = true;
  bool _editing = false;
  String? _editingId;
  String? _error;

  DvrModel get _model => widget.model;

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
    final foneDigitos =
        _tecnicoFoneController.text.replaceAll(RegExp(r'[^0-9]'), '');
    final technicianPhone = foneDigitos.isEmpty
        ? ''
        : (foneDigitos.startsWith('55') ? foneDigitos : '55$foneDigitos');
    if (name.isEmpty) {
      setState(() => _error = 'Escreva o nome da loja.');
      return;
    }
    if (!DvrClientRegistry.isValidId(id)) {
      setState(() => _error =
          'Confira o ID: só números, do jeito que aparece no computador do cliente (ex.: 36 569 852). Não coloque zero na frente.');
      return;
    }
    if (_editingId == null &&
        _model.clients.length >= DvrClientRegistry.maxClients) {
      setState(() => _error =
          'Cadastro cheio: no máximo ${DvrClientRegistry.maxClients} clientes.');
      return;
    }
    if (_model.clients.any((c) => c.id == id && c.id != _editingId)) {
      setState(() => _error = 'Este ID já está cadastrado.');
      return;
    }
    final client = DvrClient(
      id: id,
      name: name,
      note: note,
      technicianPhone: technicianPhone,
      useSavedPassword: _useSavedPassword,
      // Editar não remarca quem estava desmarcado; cliente novo já
      // nasce marcado e entra sozinho na grade (build 23).
      selected: _editingId == null
          ? true
          : _model.clients
              .firstWhere((c) => c.id == _editingId,
                  orElse: () => DvrClient(id: id, name: name))
              .selected,
    );
    if (_editingId == null) {
      await _model.addClient(client);
      // Cadastrou, entra sozinho; se a grade já tem 4 ao vivo, avisa
      // que este espera um quadro liberar (fica na grade, botão
      // Conectar).
      final entrou = _model.slots
          .any((slot) => slot.client.id == client.id && slot.mounted);
      if (!entrou) {
        showToast(
            'Cliente cadastrado. A grade já tem 4 ao vivo: ele entra quando um quadro liberar.');
      }
    } else {
      await _model.updateClient(client, oldId: _editingId);
    }
    if (!mounted) return;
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
      await _model.removeClient(client.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SafeArea(
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.85,
          child: Column(
            children: [
              _buildHeader(),
              Expanded(child: _buildList()),
              if (_editing) Flexible(child: SingleChildScrollView(child: _buildForm())),
              _buildFooter(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.asset(
              'assets/icon.png',
              height: 36,
              width: 36,
              fit: BoxFit.cover,
            ),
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
              '${_model.clients.length} cadastrados',
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildList() {
    return Obx(() {
      final clients = _model.clients;
      if (clients.isEmpty) {
        return const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Nenhum cliente cadastrado.\nToque em Adicionar cliente para cadastrar a primeira loja.',
              style: TextStyle(color: Colors.white70, fontSize: 14),
              textAlign: TextAlign.center,
            ),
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
              activeColor: MyTheme.accent,
              checkColor: Colors.black,
              onChanged: (value) {
                if (value != null) {
                  _model.toggleSelect(client.id, value);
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
            textCapitalization: TextCapitalization.words,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _idController,
            decoration: InputDecoration(
              labelText: 'ID do cliente',
              hintText: '36 569 852',
              // O ID identifica a máquina: para corrigir um ID errado,
              // apaga o cliente e cadastra de novo.
              helperText:
                  _editingId == null ? null : 'O ID não muda na edição.',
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
          TextField(
            controller: _tecnicoFoneController,
            decoration: const InputDecoration(
              labelText: 'WhatsApp do técnico',
              hintText: '11 96257-9428',
              helperText:
                  'Número do técnico que atende este cliente. É para ele que vai o suporte do cliente.',
            ),
            keyboardType: TextInputType.phone,
          ),
          // Sem caixa "usar senha guardada": ela não tinha efeito
          // nenhum (a senha guardada sempre é tentada primeiro) e
          // controle que não faz nada confunde. Na primeira conexão a
          // senha é pedida uma vez no quadro e fica guardada.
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
