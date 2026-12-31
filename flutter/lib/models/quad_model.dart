// Caminho no repositório: flutter/lib/models/quad_model.dart
// Quad dentro da sessão — MR Acesso Remoto (build 22; grade até 8 no PC na build 29).
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
import 'package:get/get.dart';

/// O que ocupa um quadrado do quad.
///
/// Quadrado livre, do jeito que o Rogério pediu: pode ser um monitor do
/// cliente da sessão atual, um monitor de outro cliente, ou ficar vazio
/// (quadrado virtual) esperando um cliente novo. Mistura como quiser:
/// cliente com 3 telas em 3 quadrados + outro cliente no quarto.
class QuadSlotSpec {
  /// ID do cliente (só dígitos, sem espaços).
  final String peerId;

  /// Nome mostrado na mini-barra do quadrado.
  final String peerName;

  /// Monitor deste cliente neste quadrado (0 = Monitor 1).
  /// Tela virtual além dos físicos: displayIndex continua sendo o
  /// índice real na lista de telas do cliente (físicos primeiro,
  /// virtuais depois), para a sessão nascer já nela.
  final int displayIndex;

  /// Build 29 (PC): número da tela virtual (1..4) quando este
  /// quadrado é uma tela virtual remota além dos monitores
  /// físicos; null = monitor físico/cliente comum.
  final int? virtualIndex;

  const QuadSlotSpec({
    required this.peerId,
    required this.peerName,
    this.displayIndex = 0,
    this.virtualIndex,
  });

  bool get isVirtualDisplay => virtualIndex != null;

  String get label => isVirtualDisplay
      ? '$peerName · Tela virtual $virtualIndex'
      : (displayIndex == 0
          ? peerName
          : '$peerName · Monitor ${displayIndex + 1}');

  QuadSlotSpec copyWith({String? peerName, int? displayIndex}) {
    return QuadSlotSpec(
      peerId: peerId,
      peerName: peerName ?? this.peerName,
      displayIndex: displayIndex ?? this.displayIndex,
      virtualIndex: virtualIndex,
    );
  }
}

/// Estado do quad: 4 quadrados no celular (padrão, sem mexer) e
/// até 8 no PC (build 29: Quad 2x2 aprovado + Quad 2x com 8).
/// null = quadrado livre/vazio, esperando escolha (remoto, tela
/// virtual remota ou tela local no PC).
class QuadModel {
  static const int slotCount = 4;

  /// Quantos quadrados esta instância tem (celular 4, PC 8).
  final int capacity;

  QuadModel({this.capacity = slotCount})
      : slots = List<QuadSlotSpec?>.filled(capacity, null).obs,
        nonces = List<int>.filled(capacity, 0).obs;

  /// Os quadrados. Trocar um item remonta a célula daquele quadrado
  /// (sessão nova); os outros quadrados não são tocados.
  final RxList<QuadSlotSpec?> slots;

  /// Quadrado selecionado (borda dourada, recebe o toque).
  final RxnInt selectedIndex = RxnInt();

  /// Quadrado em tela cheia (dois toques). null = quad.
  final RxnInt focusedIndex = RxnInt();

  /// Geração de cada quadrado: sobe no "Tentar de novo" para remontar a
  /// sessão sem trocar o cliente/monitor.
  final RxList<int> nonces;

  int get filledCount => slots.where((s) => s != null).length;

  void setSlot(int index, QuadSlotSpec? spec) {
    slots[index] = spec;
    nonces[index] = nonces[index] + 1;
    if (spec == null && focusedIndex.value == index) {
      focusedIndex.value = null;
    }
    if (selectedIndex.value == null && spec != null) {
      selectedIndex.value = index;
    }
  }

  void retrySlot(int index) {
    nonces[index] = nonces[index] + 1;
  }

  /// Preenchimento inicial ao abrir o quad de dentro de uma sessão:
  /// os monitores do cliente atual primeiro (Monitor 1, 2, 3...), o
  /// resto fica virtual para colocar outro cliente.
  void fillFromCurrentPeer({
    required String peerId,
    required String peerName,
    required int displayCount,
  }) {
    final count = displayCount < 1 ? 1 : displayCount;
    for (var i = 0; i < capacity; i++) {
      slots[i] = i < count
          ? QuadSlotSpec(peerId: peerId, peerName: peerName, displayIndex: i)
          : null;
      nonces[i] = 0;
    }
    selectedIndex.value = 0;
    focusedIndex.value = null;
  }
}
