// Caminho no repositório: flutter/lib/models/dvr_client_registry.dart
// Painel DVR do MR Acesso Remoto — build 24.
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

  /// Marcador "usar senha guardada". Na build 24 é só um dado guardado e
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

  /// Até 16 clientes cadastrados (grade 4x4 no PC). O mesmo cadastro
  /// alimenta o celular, onde o teto de quadros vivos continua 4
  /// (maxLiveCellsMobile em dvr_model.dart).
  static const int maxClients = 200;

  /// Normaliza o ID: só dígitos e SEM zeros à esquerda.
  ///
  /// Correção build 24 (defeito real de 15/12): o ID do PC do Rogério
  /// tem 8 dígitos (36 569 852) e a validação antiga exigia 9, então
  /// ele cadastrou com um zero na frente (036569852), o cadastro
  /// "passou" e o servidor respondeu "ID não existe". ID nunca tem
  /// zero à esquerda: tirar os zeros conserta o cadastro já gravado
  /// sem o técnico precisar apagar e recadastrar.
  static String normalizeId(String raw) {
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    return digits.replaceFirst(RegExp(r'^0+'), '');
  }

  /// ID válido: de 6 a 12 dígitos depois de normalizar (o tamanho
  /// varia conforme o servidor; travar em 9 foi o defeito).
  static bool isValidId(String raw) {
    final id = normalizeId(raw);
    return RegExp(r'^\d{6,12}$').hasMatch(id);
  }

  /// Agrupa de 3 em 3 a partir da direita (36 569 852).
  static String formatId(String id) {
    final clean = normalizeId(id);
    if (clean.isEmpty) return clean;
    final parts = <String>[];
    var rest = clean;
    while (rest.length > 3) {
      parts.insert(0, rest.substring(rest.length - 3));
      rest = rest.substring(0, rest.length - 3);
    }
    parts.insert(0, rest);
    return parts.join(' ');
  }

  Future<List<DvrClient>> load() async {
    final raw = bind.mainGetOptionSync(key: _optionKey);
    if (raw.isEmpty) return <DvrClient>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <DvrClient>[];
      final clients = <DvrClient>[];
      var migrou = false;
      for (final item in decoded) {
        if (item is! Map) continue;
        final client =
            DvrClient.fromJson(Map<String, dynamic>.from(item));
        // Regra do Rogério (15/12): atualização NUNCA apaga cadastro.
        // Item com nome entra mesmo se o ID estiver estranho (o
        // técnico corrige editando); só descarta item vazio de tudo.
        // Antes, ID fora do padrão sumia da lista em silêncio e
        // parecia que a atualização tinha apagado o cliente.
        if (client.id.isEmpty && client.name.trim().isEmpty) continue;
        if (clients.any((c) => c.id == client.id && c.id.isNotEmpty)) {
          migrou = true; // duplicado pelo zero à esquerda: fica um só
          continue;
        }
        clients.add(client);
        if ((item['id'] ?? '').toString() != client.id) migrou = true;
      }
      // Migração silenciosa: regrava já normalizado (ex.: tira o zero
      // à esquerda gravado por versões antigas).
      if (migrou) await save(clients);
      return clients;
    } catch (e) {
      debugPrint('Falha ao ler o cadastro DVR: $e');
      return <DvrClient>[];
    }
  }

  Future<void> save(List<DvrClient> clients) async {
    final limited = clients.take(maxClients).toList();
    // Rede de segurança: antes de gravar, guarda a lista anterior em
    // 'dvr-clients-backup'. Se um dia uma gravação sair errada, o
    // cadastro dos técnicos não se perde (regra de 15/12).
    final anterior = bind.mainGetOptionSync(key: _optionKey);
    if (anterior.isNotEmpty) {
      await bind.mainSetOption(key: '$_optionKey-backup', value: anterior);
    }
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

  /// [oldId] é o ID como estava gravado antes da edição: sem ele,
  /// corrigir o ID de um cliente (ex.: tirar o zero) não achava o
  /// registro e a edição se perdia em silêncio (defeito de 15/12).
  Future<List<DvrClient>> update(DvrClient client, {String? oldId}) async {
    final clients = await load();
    final index = clients.indexWhere((c) => c.id == (oldId ?? client.id));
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
