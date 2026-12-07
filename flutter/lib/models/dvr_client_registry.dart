// Caminho no repositório: flutter/lib/models/dvr_client_registry.dart
// Painel DVR do MR Acesso Remoto — fase 1.
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo. O nome interno do diretório de configuração só aparece
// no comentário abaixo porque ele não pode mudar (o ID do PC vive lá).
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// MR Acesso Remoto — cadastro local de clientes do painel DVR.
///
/// Guarda SÓ: id, nome da loja, observação, telefone do técnico e o marcador "usar senha
/// guardada". A senha NUNCA fica aqui e nunca fica em texto: ela vive no
/// mecanismo de senha lembrada do próprio cliente (o hash guardado por
/// cliente), e o painel só pede a senha na primeira conexão de cada um.
///
/// Persistência: opção principal 'dvr-clients' (o mesmo mecanismo da chave
/// de licença em `license/mr_license.dart`). Só a janela do painel DVR lê
/// e escreve esta chave; a janela principal nunca a toca.
///
/// Limite conhecido: a opção principal é um arquivo partilhado entre os
/// processos das janelas. Se a janela principal gravar outra opção enquanto
/// o painel DVR estiver aberto, a cópia dela em memória pode ainda não ter
/// a lista. Por isso o registro relê a lista do disco antes de cada
/// gravação (ler-modificar-gravar), e o plano de testes tem um passo que
/// confere se a lista sobrevive a uma troca de licença na janela principal.
class DvrClient {
  /// Só dígitos, 9 dígitos, sem espaços (ex.: 36569852).
  final String id;

  /// Nome da loja (ex.: "Loja 1 — Centro").
  final String name;

  /// Observação livre (ex.: "caixa 2", "servidor da loja").
  final String note;
  /// WhatsApp do técnico que atende este cliente (só dígitos com DDI, ex.: 5511962579428). É para este número que vai o suporte do cliente.
  final String technicianPhone;

  /// Marcador "usar senha guardada". Na fase 1 é só um dado guardado e
  /// mostrado na lista: a entrada sempre tenta primeiro a senha guardada
  /// que já existe (é o comportamento do mecanismo de senha lembrada).
  /// O comportamento de "não usar a guardada" precisa de uma API nova
  /// para forçar o pedido de senha e fica para depois — não foi inventado
  /// nada aqui.
  final bool useSavedPassword;

  /// Marcado para "Logar selecionados" / "Logar todos".
  final bool selected;

  const DvrClient({
    required this.id,
    required this.name,
    this.note = '',
    this.technicianPhone = '',
    this.useSavedPassword = true,
    this.selected = true,
  });

  DvrClient copyWith({
    String? id,
    String? name,
    String? note,
    String? technicianPhone,
    bool? useSavedPassword,
    bool? selected,
  }) {
    return DvrClient(
      id: id ?? this.id,
      name: name ?? this.name,
      note: note ?? this.note,
      technicianPhone: technicianPhone ?? this.technicianPhone,
      useSavedPassword: useSavedPassword ?? this.useSavedPassword,
      selected: selected ?? this.selected,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'note': note,
      'technicianPhone': technicianPhone,
      'useSavedPassword': useSavedPassword,
      'selected': selected,
    };
  }

  factory DvrClient.fromJson(Map<String, dynamic> json) {
    final rawId = (json['id'] ?? '').toString();
    return DvrClient(
      id: DvrClientRegistry.normalizeId(rawId),
      name: (json['name'] ?? '').toString(),
      note: (json['note'] ?? '').toString(),
      technicianPhone: (json['technicianPhone'] ?? '').toString(),
      useSavedPassword: json['useSavedPassword'] != false,
      selected: json['selected'] != false,
    );
  }

  /// ID com espaços a cada 3 dígitos, como o programa mostra (36 569 852).
  String get displayId => DvrClientRegistry.formatId(id);
}

class DvrClientRegistry {
  static const String _optionKey = 'dvr-clients';

  /// Fase 1: até 8 clientes na grade. A grade já nasce pronta para 16.
  static const int maxClients = 8;

  /// Tira espaços e traços e confere: 9 dígitos.
  static String normalizeId(String raw) {
    return raw.replaceAll(' ', '').replaceAll('-', '').trim();
  }

  static bool isValidId(String raw) {
    final id = normalizeId(raw);
    return RegExp(r'^\d{9}$').hasMatch(id);
  }

  static String formatId(String id) {
    final clean = normalizeId(id);
    if (clean.length != 9) return clean;
    return '${clean.substring(0, 3)} ${clean.substring(3, 6)} '
        '${clean.substring(6, 9)}';
  }

  Future<List<DvrClient>> load() async {
    final raw = bind.mainGetOptionSync(key: _optionKey);
    if (raw.isEmpty) return <DvrClient>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <DvrClient>[];
      final clients = <DvrClient>[];
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          final client = DvrClient.fromJson(item);
          if (isValidId(client.id) && client.name.trim().isNotEmpty) {
            clients.add(client);
          }
        } else if (item is Map) {
          final client =
              DvrClient.fromJson(Map<String, dynamic>.from(item));
          if (isValidId(client.id) && client.name.trim().isNotEmpty) {
            clients.add(client);
          }
        }
      }
      return clients;
    } catch (e) {
      debugPrint('Falha ao ler o cadastro DVR: $e');
      return <DvrClient>[];
    }
  }

  Future<void> save(List<DvrClient> clients) async {
    final limited = clients.take(maxClients).toList();
    await bind.mainSetOption(
      key: _optionKey,
      value: jsonEncode(limited.map((c) => c.toJson()).toList()),
    );
  }

  /// Lê a lista atual, aplica a mudança e grava. Relê antes de gravar
  /// para não apagar uma mudança feita noutra janela.
  Future<List<DvrClient>> add(DvrClient client) async {
    final clients = await load();
    if (clients.length >= maxClients) return clients;
    if (clients.any((c) => c.id == client.id)) return clients;
    clients.add(client);
    await save(clients);
    return clients;
  }

  Future<List<DvrClient>> update(DvrClient client) async {
    final clients = await load();
    final index = clients.indexWhere((c) => c.id == client.id);
    if (index < 0) return clients;
    clients[index] = client;
    await save(clients);
    return clients;
  }

  Future<List<DvrClient>> remove(String id) async {
    final clients = await load();
    clients.removeWhere((c) => c.id == id);
    await save(clients);
    return clients;
  }
}
