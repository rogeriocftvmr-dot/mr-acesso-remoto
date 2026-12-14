// Caminho no repositório: flutter/lib/models/quad_model.dart
// Quad dentro da sessão — MR Acesso Remoto (build 22).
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
  final int displayIndex;

  const QuadSlotSpec({
    required this.peerId,
    required this.peerName,
    this.displayIndex = 0,
  });

  String get label =>
      displayIndex == 0 ? peerName : '$peerName · Monitor ${displayIndex + 1}';

  QuadSlotSpec copyWith({String? peerName, int? displayIndex}) {
    return QuadSlotSpec(
      peerId: peerId,
      peerName: peerName ?? this.peerName,
      displayIndex: displayIndex ?? this.displayIndex,
    );
  }
}

/// Estado do quad: 4 quadrados no celular (no PC a grade é de 8, build
/// Windows separada). null = quadrado virtual vazio.
class QuadModel {
  static const int slotCount = 4;

  /// Os 4 quadrados. Trocar um item remonta a célula daquele quadrado
  /// (sessão nova); os outros quadrados não são tocados.
  final RxList<QuadSlotSpec?> slots =
      List<QuadSlotSpec?>.filled(slotCount, null).obs;

  /// Quadrado selecionado (borda dourada, recebe o toque).
  final RxnInt selectedIndex = RxnInt();

  /// Quadrado em tela cheia (dois toques). null = quad.
  final RxnInt focusedIndex = RxnInt();

  /// Geração de cada quadrado: sobe no "Tentar de novo" para remontar a
  /// sessão sem trocar o cliente/monitor.
  final RxList<int> nonces = List<int>.filled(slotCount, 0).obs;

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
    for (var i = 0; i < slotCount; i++) {
      slots[i] = i < count
          ? QuadSlotSpec(peerId: peerId, peerName: peerName, displayIndex: i)
          : null;
      nonces[i] = 0;
    }
    selectedIndex.value = 0;
    focusedIndex.value = null;
  }
}
