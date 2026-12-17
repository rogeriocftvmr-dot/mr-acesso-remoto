// Caminho no repositório: flutter/lib/models/dvr_model.dart
// Painel DVR do MR Acesso Remoto — fase 1.
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
import 'dart:io';

import 'package:get/get.dart';

import 'dvr_client_registry.dart';

/// Estado de um quadro da grade, derivado do que o próprio RemotePage já
/// expõe (pi.isSet, waitForFirstImage) mais o tempo desde o início da
/// conexão. O texto do erro exato vem do diálogo que o próprio RemotePage
/// mostra dentro do quadro.
enum DvrCellStatus {
  idle,
  connecting,
  connected,
  noProgress,

  /// Erro desta sessão (ex.: ID não existe). Fica DENTRO do quadrado,
  /// nunca em diálogo modal por cima da grade/quad (build 24).
  error,

  /// A sessão está esperando a senha do cliente: o campo de senha
  /// aparece dentro do próprio quadrado (build 24). Antes o pedido
  /// de senha era um diálogo global que empilhava atrás do quad e o
  /// quadrado ficava girando para sempre.
  needsPassword,
}

/// Erro de uma sessão de quadrado, para mostrar dentro dele.
class MrCellError {
  final String title;
  final String text;
  const MrCellError(this.title, this.text);
}

/// Build 26 (sessão irmã): token de conexão da primeira sessão já
/// autorizada de cada cliente, para o próximo quadrado/quadro do MESMO
/// cliente herdar a autorização (mesmo `session_id` + senha lembrada)
/// em vez de pedir senha/aceite de novo em cada quadrado. Quem preenche
/// é a célula quando recebe a primeira imagem; quem lê é a célula
/// seguinte daquele cliente, ao montar a sessão (`ffi.start` com
/// `connToken`). Só memória: fecha o aplicativo, some. Cliente sem
/// sessão viva não tem token aqui e continua pedindo senha/aceite na
/// primeira célula — é a segurança do cliente.
class MrSiblingTokens {
  static final Map<String, String> _byPeer = {};

  // Chave sem espaços: o ID pode vir formatado da sessão principal
  // ("36 569 852") e só dígitos do cadastro da grade.
  static String? forPeer(String peerId) =>
      _byPeer[peerId.replaceAll(' ', '')];

  static void remember(String peerId, String? token) {
    if (token != null && token.isNotEmpty) {
      _byPeer[peerId.replaceAll(' ', '')] = token;
    }
  }

  /// Build 28: sessão principal fechou, o token morre junto (irmã não
  /// herda autorização de sessão que não existe mais).
  static void forget(String peerId) {
    _byPeer.remove(peerId.replaceAll(' ', ''));
  }
}

/// Um lugar na grade: o cliente + se a sessão está montada + quantas vezes
/// a sessão já foi reiniciada. Mudar o `sessionNonce` remonta o RemotePage
/// com outra chave e abre uma sessão nova — é o "Tentar de novo".
class DvrSlot {
  final DvrClient client;
  final int sessionNonce;
  final bool mounted;
  final DateTime? startedAt;

  const DvrSlot({
    required this.client,
    this.sessionNonce = 0,
    this.mounted = false,
    this.startedAt,
  });

  DvrSlot copyWith({
    int? sessionNonce,
    bool? mounted,
    DateTime? startedAt,
  }) {
    return DvrSlot(
      client: client,
      sessionNonce: sessionNonce ?? this.sessionNonce,
      mounted: mounted ?? this.mounted,
      startedAt: startedAt ?? this.startedAt,
    );
  }
}

class DvrModel {
  /// Teto de sessões ao vivo no celular (grade 2x2). No PC o teto
  /// continua sendo o do cadastro (8, pronto para 16).
  static const int maxLiveCellsMobile = 4;

  static bool get _isMobile => Platform.isAndroid || Platform.isIOS;

  final DvrClientRegistry registry = DvrClientRegistry();

  /// Clientes cadastrados (a lista do registro).
  final RxList<DvrClient> clients = <DvrClient>[].obs;

  /// Lugares na grade. Um lugar sem sessão montada mostra a águia e o
  /// botão "Conectar".
  final RxList<DvrSlot> slots = <DvrSlot>[].obs;

  /// Quadro com o mouse em cima — é ele que recebe teclado e cliques.
  final RxnString activeCellId = RxnString();

  /// Quadro em tela cheia dentro do painel (2 cliques). null = grade.
  final RxnString focusedCellId = RxnString();

  /// Id dos quadros com vídeo ao vivo (informado por cada DvrCell).
  final RxMap<String, bool> cellConnected = <String, bool>{}.obs;

  int get connectedCount => cellConnected.values.where((v) => v).length;

  /// Quantidade de colunas da grade pela regra 1, 4, 8, 16.
  /// 1 cliente = 1 coluna (tela cheia); 2 a 4 = 2; 5 a 8 = 4; 9 a 16 = 4.
  static int columnsForCount(int count) {
    if (count <= 1) return 1;
    if (count <= 4) return 2;
    return 4;
  }

  Future<void> loadClients() async {
    clients.value = await registry.load();
    if (_isMobile) {
      // No celular todo cliente cadastrado tem um lugar na grade desde
      // o início (desconectado, com botão Conectar): quem passa do
      // teto de 4 espera visível, não some da tela. Sessões já
      // montadas não são tocadas.
      for (final client in clients) {
        if (!slots.any((s) => s.client.id == client.id)) {
          slots.add(DvrSlot(client: client));
        }
      }
    }
  }

  Future<void> addClient(DvrClient client) async {
    clients.value = await registry.add(client);
    if (_isMobile && clients.any((c) => c.id == client.id)) {
      // Cadastrou, entra sozinho (regra do Rogério, build 23): monta a
      // sessão na hora, respeitando o teto de 4 ao vivo. Se o teto
      // estiver cheio, fica o lugar na grade com botão Conectar.
      if (!slots.any((s) => s.client.id == client.id)) {
        slots.add(DvrSlot(client: client));
      }
      if (client.selected) connectClient(client);
    }
  }

  Future<void> updateClient(DvrClient client, {String? oldId}) async {
    clients.value = await registry.update(client, oldId: oldId);
    final index =
        slots.indexWhere((s) => s.client.id == (oldId ?? client.id));
    if (index >= 0) {
      slots[index] = DvrSlot(
        client: client,
        sessionNonce: slots[index].sessionNonce,
        mounted: slots[index].mounted,
        startedAt: slots[index].startedAt,
      );
    }
  }

  Future<void> removeClient(String id) async {
    clients.value = await registry.remove(id);
    slots.removeWhere((s) => s.client.id == id);
    if (activeCellId.value == id) activeCellId.value = null;
    if (focusedCellId.value == id) focusedCellId.value = null;
  }

  void toggleSelect(String id, bool value) {
    final index = clients.indexWhere((c) => c.id == id);
    if (index < 0) return;
    clients[index] = clients[index].copyWith(selected: value);
    // A marcação fica guardada: reabrir o painel não religa sozinho
    // quem o técnico desmarcou (antes só vivia na memória).
    registry.update(clients[index]);
  }

  void selectAll(bool value) {
    for (var i = 0; i < clients.length; i++) {
      clients[i] = clients[i].copyWith(selected: value);
    }
  }

  /// Monta (ou remonta) a sessão do cliente na grade.
  /// No celular, se já há [maxLiveCellsMobile] quadros montados e este
  /// não é um deles, não monta e devolve false (o resto espera um
  /// quadro liberar). Remontar um quadro já montado ("Tentar de novo")
  /// sempre pode.
  bool connectClient(DvrClient client) {
    final index = slots.indexWhere((s) => s.client.id == client.id);
    final jaMontado = index >= 0 && slots[index].mounted;
    if (_isMobile && !jaMontado) {
      final live = slots.where((s) => s.mounted).length;
      if (live >= maxLiveCellsMobile) return false;
    }
    final now = DateTime.now();
    if (index < 0) {
      slots.add(DvrSlot(
        client: client,
        sessionNonce: 0,
        mounted: true,
        startedAt: now,
      ));
    } else {
      slots[index] = slots[index].copyWith(
        sessionNonce: slots[index].sessionNonce + 1,
        mounted: true,
        startedAt: now,
      );
    }
    return true;
  }

  /// "Logar todos": monta a sessão de cada cliente marcado que ainda não
  /// está ao vivo. Quem já está ao vivo não reinicia. No celular para
  /// no teto de [maxLiveCellsMobile] (o "Logar todos" da tela do
  /// celular é escalonado e avisa quem ficou de fora).
  void connectSelected() {
    () async {
      for (final client in clients) {
        if (!client.selected) continue;
        if (cellConnected[client.id] == true) continue;
        if (!connectClient(client)) break;
        // Build 28: no celular, todos ao mesmo tempo (senha/erro ficam
        // dentro de cada quadro, não empilham mais). No PC mantém um
        // respiro curto entre quadros da grade grande.
        if (!_isMobile) {
          await Future.delayed(const Duration(milliseconds: 150));
        }
      }
    }();
  }

  /// Desmonta a sessão do cliente (o RemotePage fecha a sessão ao sair
  /// da árvore).
  void disconnectClient(String id) {
    final index = slots.indexWhere((s) => s.client.id == id);
    if (index < 0) return;
    slots[index] = slots[index].copyWith(mounted: false, startedAt: null);
    cellConnected.remove(id);
    if (activeCellId.value == id) activeCellId.value = null;
    if (focusedCellId.value == id) focusedCellId.value = null;
  }

  void disconnectAll() {
    for (var i = 0; i < slots.length; i++) {
      slots[i] = slots[i].copyWith(mounted: false, startedAt: null);
    }
    cellConnected.clear();
    activeCellId.value = null;
    focusedCellId.value = null;
  }

  void setActiveCell(String? id) {
    if (activeCellId.value != id) activeCellId.value = id;
  }

  void toggleFocusedCell(String id) {
    focusedCellId.value = focusedCellId.value == id ? null : id;
  }

  void setCellConnected(String id, bool connected) {
    if (connected) {
      cellConnected[id] = true;
    } else {
      cellConnected.remove(id);
    }
  }
}
