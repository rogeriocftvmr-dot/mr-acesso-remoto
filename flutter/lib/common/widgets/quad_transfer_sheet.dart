// Caminho no repositório: flutter/lib/common/widgets/quad_transfer_sheet.dart
// Transferência entre quadrados do quad — MR Acesso Remoto (build 28).
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
//
// Folha única do celular e do PC: menu do quadrado ("Copiar
// pasta/arquivo daqui", "Colar aqui", "Enviar para todos os outros"),
// navegador de pastas do cliente (sessão auxiliar de transferência,
// ver models/quad_transfer.dart) e a barra de progresso que fica
// DENTRO do quadrado. Texto honesto na tela: o arquivo passa por este
// aparelho; nada aqui promete cliente -> cliente direto.
import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart' hide Dialog;
import '../../models/file_model.dart';
import '../../models/quad_transfer.dart';

MrQuadTransferHub get _hub => MrQuadTransferHub.instance;

/// Carga do arrastar entre quadrados no PC: arrastar a alça de um
/// quadrado para outro abre a cópia da origem já com o destino
/// escolhido. O arrasto da tela remota em si não existe (o mouse
/// dentro do quadrado é do cliente), por isso a alça fica na
/// mini-barra.
class MrQuadDragPayload {
  final int sourceIndex;

  /// MR build 29 (PC): arrastar pasta/arquivo da tela local para
  /// um quadrado remoto. Vazio = arrasto da alca de um quadrado
  /// remoto (origem e o quadrado [sourceIndex]).
  final List<String> localPaths;
  const MrQuadDragPayload(this.sourceIndex,
      {this.localPaths = const []});
}

Future<T?> _showSheet<T>(BuildContext context, Widget child) {
  if (isDesktop) {
    return showDialog<T>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: MyTheme.hudPanel,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 640),
          child: child,
        ),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    backgroundColor: MyTheme.hudPanel,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.88,
        ),
        child: child,
      ),
    ),
  );
}

Widget _sheetTitle(String title, String? subtitle) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: const TextStyle(color: Colors.white60, fontSize: 13),
          ),
        ],
      ],
    ),
  );
}

/// Menu de transferência de um quadrado (botão da mini-barra).
Future<void> showQuadCellTransferMenu(
    BuildContext context, int cellIndex) async {
  final cell = _hub.cells[cellIndex];
  if (cell == null) return;
  await _showSheet<void>(
    context,
    Obx(() {
      final clip = _hub.clipboard.value;
      final destinations = _hub.destinationsFrom(cellIndex);
      final task = _hub.tasks[cellIndex];
      return SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _sheetTitle(
              'Transferir — ${cell.label}',
              'O arquivo passa por este aparelho: baixa do cliente de '
              'origem para cá e daqui sobe para o destino.',
            ),
            ListTile(
              leading: const Icon(Icons.copy, color: Colors.white70),
              title: const Text('Copiar pasta/arquivo daqui…',
                  style: TextStyle(color: Colors.white)),
              subtitle: const Text(
                'Escolher no computador deste cliente e baixar para '
                'este aparelho',
                style: TextStyle(color: Colors.white54),
              ),
              enabled: cell.connected() && !(task?.running ?? false),
              onTap: () {
                Navigator.of(context).pop();
                unawaited(showQuadCopyFlow(context, cellIndex));
              },
            ),
            // Build 48: caminho da tela grande (barra ->
            // transferir): copia UMA pasta/arquivo e arma a
            // colagem com o esquerdo na outra tela.
            ListTile(
              leading: const Icon(Icons.content_copy,
                  color: Colors.white70),
              title: const Text(
                  'Copiar uma pasta/arquivo (colar com o esquerdo noutra tela)…',
                  style: TextStyle(color: Colors.white)),
              subtitle: const Text(
                'So aquela pasta/arquivo, nunca todas',
                style: TextStyle(color: Colors.white54),
              ),
              enabled: cell.connected() && !(task?.running ?? false),
              onTap: () {
                Navigator.of(context).pop();
                unawaited(showQuadSingleCopyFlow(context, cellIndex));
              },
            ),
            ListTile(
              leading: const Icon(Icons.paste, color: Colors.white70),
              title: const Text('Colar aqui…',
                  style: TextStyle(color: Colors.white)),
              subtitle: Text(
                clip == null
                    ? 'Nada copiado ainda. Copie de outro quadrado primeiro.'
                    : '${clip.summary} — de ${clip.sourceLabel}',
                style: const TextStyle(color: Colors.white54),
              ),
              enabled: clip != null &&
                  cell.connected() &&
                  !(task?.running ?? false),
              onTap: () {
                Navigator.of(context).pop();
                unawaited(showQuadPasteFlow(context, cellIndex));
              },
            ),
            ListTile(
              leading: const Icon(Icons.send, color: Colors.white70),
              title: const Text('Enviar o copiado para todos os outros…',
                  style: TextStyle(color: Colors.white)),
              subtitle: Text(
                clip == null
                    ? 'Copie de um quadrado primeiro.'
                    : destinations.isEmpty
                        ? 'Nenhum outro quadrado conectado agora.'
                        : '${destinations.length} destino(s): '
                            '${destinations.map((c) => c.label).join(', ')}',
                style: const TextStyle(color: Colors.white54),
              ),
              enabled: clip != null && destinations.isNotEmpty,
              onTap: () {
                Navigator.of(context).pop();
                unawaited(showQuadSendToAllFlow(context,
                    sourceIndex: cellIndex));
              },
            ),
            ListTile(
              leading:
                  const Icon(Icons.upload_file, color: Colors.white70),
              title: Text(
                isDesktop
                    ? 'Enviar arquivo/pasta deste computador para cá…'
                    : 'Enviar arquivo deste aparelho para cá…',
                style: const TextStyle(color: Colors.white),
              ),
              enabled: cell.connected() && !(task?.running ?? false),
              onTap: () {
                Navigator.of(context).pop();
                unawaited(_pickLocalAndPaste(context, cellIndex));
              },
            ),
            if (clip != null)
              ListTile(
                leading: const Icon(Icons.delete_outline,
                    color: Colors.white70),
                title: const Text('Limpar o copiado',
                    style: TextStyle(color: Colors.white)),
                subtitle: Text(
                  clip.fromLocalDevice
                      ? 'Só esquece a escolha; nada é apagado deste aparelho.'
                      : 'Apaga a cópia temporária guardada neste aparelho.',
                  style: const TextStyle(color: Colors.white54),
                ),
                onTap: () {
                  unawaited(_hub.clearClipboard());
                  Navigator.of(context).pop();
                },
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Text(
                isDesktop
                    ? 'Copiar e colar com o teclado: entre computadores '
                        'Windows, Ctrl+C numa tela e Ctrl+V na outra pode '
                        'funcionar pela área de transferência (depende da '
                        'permissão de transferência do cliente). Para '
                        'pasta e para vários destinos de uma vez, use '
                        'Copiar daqui + Enviar para todos. Também dá para '
                        'arrastar a alça da mini-barra de um quadrado '
                        'para outro, ou arrastar do Explorador para cima '
                        'do quadrado.'
                    : 'No celular, copiar arquivo com Ctrl+C dentro da '
                        'tela do cliente não traz o arquivo para cá. Use '
                        'Copiar daqui e depois Colar no outro quadrado '
                        'ou Enviar para todos.',
                style: const TextStyle(color: Colors.white38, fontSize: 12),
              ),
            ),
          ],
        ),
      );
    }),
  );
}

Future<void> _pickLocalAndPaste(BuildContext context, int cellIndex) async {
  final paths = <String>[];
  if (isDesktop) {
    final choice = await _showSheet<String>(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _sheetTitle('Enviar deste computador', null),
          ListTile(
            leading: const Icon(Icons.insert_drive_file,
                color: Colors.white70),
            title: const Text('Arquivos…',
                style: TextStyle(color: Colors.white)),
            onTap: () => Navigator.of(context).pop('arquivos'),
          ),
          ListTile(
            leading: const Icon(Icons.folder, color: Colors.white70),
            title: const Text('Uma pasta…',
                style: TextStyle(color: Colors.white)),
            onTap: () => Navigator.of(context).pop('pasta'),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
    if (choice == null) return;
    if (choice == 'pasta') {
      final dir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Escolha a pasta para enviar',
      );
      if (dir != null) paths.add(dir);
    } else {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        dialogTitle: 'Escolha os arquivos para enviar',
      );
      paths.addAll(
          result?.files.map((f) => f.path).whereType<String>() ?? []);
    }
  } else {
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      dialogTitle: 'Escolha os arquivos para enviar',
    );
    paths.addAll(result?.files.map((f) => f.path).whereType<String>() ?? []);
  }
  if (paths.isEmpty || !context.mounted) return;
  final ok = await _hub.setClipboardFromLocalPaths(paths);
  if (!ok) {
    showToast('Não achei esses arquivos neste aparelho.');
    return;
  }
  if (context.mounted) await showQuadPasteFlow(context, cellIndex);
}

/// COPIAR DAQUI: navega nas pastas do cliente, marca arquivo/pasta e
/// baixa para este aparelho. Ao terminar, oferece enviar na hora
/// para os outros quadrados (um, vários ou todos).
Future<void> showQuadCopyFlow(BuildContext context, int cellIndex,
    {int? presetDestinationIndex}) async {
  final cell = _hub.cells[cellIndex];
  if (cell == null) return;
  if (!cell.connected()) {
    showToast('Espere este quadrado conectar para copiar dele.');
    return;
  }
  final aux = _hub.auxFor(cell);
  final selected = await _showSheet<List<Entry>>(
    context,
    _RemoteBrowserSheet(
      title: 'Copiar de ${cell.label}',
      subtitle: 'Marque arquivo ou pasta. Baixa para este aparelho; '
          'depois você cola nos outros quadrados.',
      aux: aux,
      mode: _BrowserMode.selectItems,
      confirmLabel: 'Copiar para este aparelho',
    ),
  );
  if (selected == null || selected.isEmpty || !context.mounted) return;
  final ok = await _hub.copyFromCell(cell, aux, selected);
  if (!context.mounted) return;
  if (!ok) {
    final task = _hub.tasks[cellIndex];
    showToast(task?.error.value.isNotEmpty == true
        ? task!.error.value
        : 'Não copiou. Veja o aviso dentro do quadrado.');
    return;
  }
  showToast('Copiado para este aparelho.');
  final destinations = _hub.destinationsFrom(cellIndex);
  if (destinations.isNotEmpty && context.mounted) {
    await showQuadSendToAllFlow(
      context,
      sourceIndex: cellIndex,
      presetDestinationIndex: presetDestinationIndex,
    );
  }
}

/// Build 48 (video dele 28/12): UMA pasta/arquivo so, nunca
/// todas. O dedo na tela do cliente nao diz o nome do item que
/// ele pegou (a imagem nao carrega o nome), entao a folha
/// confirma o item UNICO: tocar marca so aquele (marcar outro
/// desmarca o anterior) e o botao diz o nome. Com destino ja
/// escolhido (arrastou para o outro quadrado, ou direito ->
/// mandar para aquela tela), confirmar transfere direto para
/// la, sem segunda folha. Sem destino (direito -> copiar),
/// arma a colagem: o proximo toque esquerdo em outra tela
/// cola ali sozinho (showQuadAutoPasteFlow).
Future<void> showQuadSingleCopyFlow(BuildContext context, int cellIndex,
    {int? presetDestinationIndex}) async {
  final cell = _hub.cells[cellIndex];
  if (cell == null) return;
  if (!cell.connected()) {
    showToast('Espere este quadrado conectar para copiar dele.');
    return;
  }
  final dest = presetDestinationIndex == null
      ? null
      : _hub.cells[presetDestinationIndex];
  final aux = _hub.auxFor(cell);
  final selected = await _showSheet<List<Entry>>(
    context,
    _RemoteBrowserSheet(
      title: 'Copiar uma pasta/arquivo de ${cell.label}',
      subtitle: dest == null
          ? 'Marque UMA pasta ou arquivo, so a que voce pegou. '
              'Depois toque com o esquerdo em outra tela para '
              'colar ali.'
          : 'Marque UMA pasta ou arquivo, so a que voce pegou. '
              'Confirmar transfere direto para ${dest.label}, '
              'passando por este aparelho'
              '${isDesktop ? " e caindo na pasta \"MR Acesso Remoto - Arquivos recebidos\" na Área de Trabalho dele" : ' (pasta inicial dele)'}.',
      aux: aux,
      mode: _BrowserMode.selectItems,
      singleItem: true,
      confirmLabel: dest == null
          ? 'Copiar esta pasta/arquivo'
          : 'Transferir para ${dest.label}',
    ),
  );
  if (selected == null || selected.isEmpty || !context.mounted) return;
  // Trava do item unico: mesmo se a folha um dia devolver mais,
  // daqui so sai o primeiro marcado, nunca a pasta inteira.
  final ok = await _hub.copyFromCell(cell, aux, [selected.first]);
  if (!context.mounted) return;
  if (!ok) {
    final task = _hub.tasks[cellIndex];
    showToast(task?.error.value.isNotEmpty == true
        ? task!.error.value
        : 'Não copiou. Veja o aviso dentro do quadrado.');
    return;
  }
  if (dest != null) {
    await _sendToCellsAutomatic(context,
        sourceIndex: cellIndex, cells: [dest]);
    return;
  }
  _hub.armPaste();
  showToast('Copiado: ${_hub.clipboard.value?.summary}. '
      'Toque com o esquerdo em outra tela para colar ali.');
}

/// Build 48: esquerdo colar em outra tela = transferencia
/// automatica do item unico copiado pelo direito/arrasto, para
/// a pasta inicial daquele cliente, sem folha de destino.
/// Devolve false (sem fazer nada) se nao ha colagem armada de
/// item unico vinda de outra tela — toque comum segue comum.
Future<bool> showQuadAutoPasteFlow(
    BuildContext context, int cellIndex) async {
  final clip = _hub.clipboard.value;
  final cell = _hub.cells[cellIndex];
  if (clip == null || cell == null) return false;
  if (!_hub.pasteArmed || !_hub.clipboardIsSingle) return false;
  if (clip.sourceIndex == cellIndex) return false;
  if (!cell.connected()) {
    showToast('Espere esta tela conectar para colar nela.');
    return true;
  }
  _hub.disarmPaste();
  await _sendToCellsAutomatic(context,
      sourceIndex: clip.sourceIndex, cells: [cell]);
  return true;
}

/// Envio automatico para destinos ja escolhidos: prepara cada
/// destino (senha na tela, se pedir) e envia, com a barra
/// dentro de cada quadrado. Sem folha de escolha: quem chamou
/// ja sabe o destino (arrasto, direito ou toque esquerdo).
Future<void> _sendToCellsAutomatic(
  BuildContext context, {
  required int sourceIndex,
  required List<MrQuadCellRef> cells,
  bool overwrite = false,
}) async {
  final readyCells = <MrQuadCellRef>[];
  for (final cell in cells) {
    if (!context.mounted) return;
    final aux = _hub.auxFor(cell);
    if (!aux.ready) {
      final ok = await _showSheet<bool>(
        context,
        _AuxGateSheet(
          title: 'Preparando ${cell.label}',
          aux: aux,
        ),
      );
      if (ok != true) {
        showToast('${cell.label} ficou de fora: '
            '${aux.error.value.isNotEmpty ? aux.error.value : 'não abriu a transferência.'}');
        continue;
      }
    }
    readyCells.add(cell);
  }
  if (readyCells.isEmpty || !context.mounted) return;
  showToast('Transferindo para ${readyCells.map((c) => c.label).join(', ')}. '
      'A barra fica dentro do quadrado.');
  final results = await _hub.sendClipboardToCells(
    readyCells,
    overwrite: overwrite,
    // MR build 29 (PC): automatico/arrastar cai na pasta da Area
    // de Trabalho do destino. Celular segue pasta inicial (49).
    toDesktopFolder: isDesktop,
  );
  if (!context.mounted) return;
  final okCount = results.values.where((ok) => ok).length;
  if (okCount == readyCells.length) {
    // Aviso ao terminar, dizendo onde esta.
    showToast(
      isDesktop
          ? 'Transferência terminou. Está na Área de Trabalho de '
              '${readyCells.map((c) => c.label).join(', ')}, na pasta '
              '"MR Acesso Remoto - Arquivos recebidos".'
          : 'Chegou em ${readyCells.map((c) => c.label).join(', ')} '
              '(pasta inicial).',
      timeout: const Duration(seconds: 6),
    );
  } else {
    showToast('Chegou em $okCount de ${readyCells.length}. '
        'Veja o aviso dentro do quadrado que falhou.');
  }
}

/// COLAR AQUI: escolhe a pasta de destino neste cliente e envia.
Future<void> showQuadPasteFlow(BuildContext context, int cellIndex) async {
  final cell = _hub.cells[cellIndex];
  final clip = _hub.clipboard.value;
  if (cell == null || clip == null) return;
  if (!cell.connected()) {
    showToast('Espere este quadrado conectar para colar nele.');
    return;
  }
  final aux = _hub.auxFor(cell);
  final choice = await _showSheet<_PasteChoice>(
    context,
    _RemoteBrowserSheet(
      title: 'Colar em ${cell.label}',
      subtitle: '${clip.summary} — de ${clip.sourceLabel}, passando '
          'por este aparelho. Abra a pasta de destino e confirme.',
      aux: aux,
      mode: _BrowserMode.chooseFolder,
      confirmLabel: 'Colar nesta pasta',
    ),
  );
  if (choice == null || !context.mounted) return;
  final results = await _hub.sendClipboardToCells(
    [cell],
    destDirs: {cellIndex: choice.folder},
    overwrite: choice.overwrite,
  );
  if (!context.mounted) return;
  if (results[cellIndex] == true) {
    showToast('Chegou em ${cell.label}.');
  } else {
    final task = _hub.tasks[cellIndex];
    showToast(task?.error.value.isNotEmpty == true
        ? task!.error.value
        : 'Não colou. Veja o aviso dentro do quadrado.');
  }
}


/// MR build 29 (PC): arrastar pasta/arquivo da tela LOCAL para um
/// quadrado remoto. Selecionou/arrastou, soltou: transfere direto
/// para a pasta da Area de Trabalho daquele cliente e avisa ao
/// terminar. Sem folha de destino.
Future<void> showQuadLocalPathsToCellFlow(
    BuildContext context, List<String> paths, int cellIndex) async {
  final cell = _hub.cells[cellIndex];
  if (cell == null || paths.isEmpty) return;
  if (!cell.connected()) {
    showToast('Espere este quadrado conectar para enviar para ele.');
    return;
  }
  final ok = await _hub.setClipboardFromLocalPaths(paths);
  if (!ok) {
    showToast('Não achei esse arquivo/pasta neste computador.');
    return;
  }
  if (!context.mounted) return;
  await _sendToCellsAutomatic(context,
      sourceIndex: -1, cells: [cell]);
}

/// MR build 29 (PC): arrastar a alca de um quadrado remoto para a
/// tela LOCAL. Marca arquivo/pasta no cliente, baixa e guarda na
/// pasta da Area de Trabalho deste computador, avisando ao
/// terminar. Nunca mostra a propria tela/quad (sem espelho
/// infinito): a tela local e area/pastas deste PC.
Future<void> showQuadCopyToLocalFlow(
    BuildContext context, int sourceIndex, int localIndex) async {
  final cell = _hub.cells[sourceIndex];
  if (cell == null) return;
  if (!cell.connected()) {
    showToast('Espere este quadrado conectar para copiar dele.');
    return;
  }
  final aux = _hub.auxFor(cell);
  final selected = await _showSheet<List<Entry>>(
    context,
    _RemoteBrowserSheet(
      title: 'Trazer de ${cell.label} para este computador',
      subtitle: 'Marque arquivo ou pasta. Ao terminar, fica na '
          'pasta "MR Acesso Remoto - Arquivos recebidos" na '
          'Área de Trabalho deste computador.',
      aux: aux,
      mode: _BrowserMode.selectItems,
      confirmLabel: 'Trazer para este computador',
    ),
  );
  if (selected == null || selected.isEmpty || !context.mounted) return;
  final copied = await _hub.copyFromCell(cell, aux, selected);
  if (!context.mounted) return;
  if (!copied) {
    final task = _hub.tasks[sourceIndex];
    showToast(task?.error.value.isNotEmpty == true
        ? task!.error.value
        : 'Não copiou. Veja o aviso dentro do quadrado.');
    return;
  }
  final delivered = await _hub.deliverClipboardToLocalDesktop(localIndex);
  if (!context.mounted) return;
  if (delivered) {
    showToast(
      'Transferência terminou. Está na Área de Trabalho deste '
      'computador, na pasta "MR Acesso Remoto - Arquivos recebidos".',
      timeout: const Duration(seconds: 6),
    );
  } else {
    final task = _hub.tasks[localIndex];
    showToast(task?.error.value.isNotEmpty == true
        ? task!.error.value
        : 'Não guardou neste computador. Veja o aviso na tela local.');
  }
}

class _PasteChoice {
  final String folder;
  final bool overwrite;
  const _PasteChoice(this.folder, this.overwrite);
}

/// ENVIAR PARA TODOS (ou para os marcados): prepara a sessão de cada
/// destino (senha na tela, se pedir) e envia em paralelo. Vai para a
/// pasta inicial de cada cliente; para outra pasta, use Colar aqui
/// naquele quadrado.
Future<void> showQuadSendToAllFlow(
  BuildContext context, {
  required int sourceIndex,
  int? presetDestinationIndex,
}) async {
  final clip = _hub.clipboard.value;
  if (clip == null) return;
  final destinations = _hub.destinationsFrom(sourceIndex);
  if (destinations.isEmpty) {
    showToast('Nenhum outro quadrado conectado para receber.');
    return;
  }
  final chosen = await _showSheet<_SendToAllChoice>(
    context,
    _SendToAllSheet(
      clip: clip,
      destinations: destinations,
      presetDestinationIndex: presetDestinationIndex,
    ),
  );
  if (chosen == null || chosen.cells.isEmpty || !context.mounted) return;
  // Prepara cada destino antes de enviar: senha pedida aqui, na
  // tela, nunca no meio do envio (build 48: mesmo caminho do
  // envio automatico do arrasto/direito).
  await _sendToCellsAutomatic(context,
      sourceIndex: sourceIndex,
      cells: chosen.cells,
      overwrite: chosen.overwrite);
}

class _SendToAllChoice {
  final List<MrQuadCellRef> cells;
  final bool overwrite;
  const _SendToAllChoice(this.cells, this.overwrite);
}

class _SendToAllSheet extends StatefulWidget {
  final MrQuadClipboard clip;
  final List<MrQuadCellRef> destinations;
  final int? presetDestinationIndex;

  const _SendToAllSheet({
    required this.clip,
    required this.destinations,
    this.presetDestinationIndex,
  });

  @override
  State<_SendToAllSheet> createState() => _SendToAllSheetState();
}

class _SendToAllSheetState extends State<_SendToAllSheet> {
  late final Set<int> _marked;
  bool _overwrite = false;

  @override
  void initState() {
    super.initState();
    _marked = widget.presetDestinationIndex != null
        ? {widget.presetDestinationIndex!}
        : widget.destinations.map((c) => c.index).toSet();
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sheetTitle(
            'Enviar para os outros quadrados',
            '${widget.clip.summary} — de ${widget.clip.sourceLabel}, '
            'passando por este aparelho. '
            '${isDesktop ? "Vai para a pasta \"MR Acesso Remoto - Arquivos recebidos\" na Área de Trabalho de cada cliente." : 'Vai para a pasta inicial de cada cliente.'} '
            'Para outra pasta, use "Colar aqui" naquele quadrado.',
          ),
          for (final cell in widget.destinations)
            CheckboxListTile(
              value: _marked.contains(cell.index),
              onChanged: (value) => setState(() {
                if (value == true) {
                  _marked.add(cell.index);
                } else {
                  _marked.remove(cell.index);
                }
              }),
              title: Text(cell.label,
                  style: const TextStyle(color: Colors.white)),
              subtitle: Text(
                  isDesktop
                      ? 'Área de Trabalho deste cliente, pasta '
                          '"MR Acesso Remoto - Arquivos recebidos"'
                      : 'Pasta inicial deste cliente',
                  style: const TextStyle(color: Colors.white54)),
              controlAffinity: ListTileControlAffinity.leading,
              activeColor: MyTheme.accent,
              checkColor: Colors.black,
            ),
          SwitchListTile(
            value: _overwrite,
            onChanged: (value) => setState(() => _overwrite = value),
            title: const Text('Substituir se já existir',
                style: TextStyle(color: Colors.white)),
            subtitle: const Text(
              'Desligado: arquivo que já existe no destino é pulado.',
              style: TextStyle(color: Colors.white54),
            ),
            activeColor: MyTheme.accent,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                    backgroundColor: MyTheme.accent),
                icon: const Icon(Icons.send, color: Colors.black),
                label: Text(
                  _marked.length <= 1
                      ? 'Enviar'
                      : 'Enviar para os ${_marked.length} de uma vez',
                  style: const TextStyle(color: Colors.black),
                ),
                onPressed: _marked.isEmpty
                    ? null
                    : () => Navigator.of(context).pop(_SendToAllChoice(
                          widget.destinations
                              .where((c) => _marked.contains(c.index))
                              .toList(),
                          _overwrite,
                        )),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: SizedBox(
              width: double.infinity,
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text(
                    'Agora não — fica copiado neste aparelho'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

enum _BrowserMode { selectItems, chooseFolder }

/// Portão da sessão auxiliar: conectando / senha / erro, em pt-BR,
/// dentro da folha. Devolve true quando a sessão está pronta.
class _AuxGateSheet extends StatefulWidget {
  final String title;
  final MrAuxSession aux;

  const _AuxGateSheet({required this.title, required this.aux});

  @override
  State<_AuxGateSheet> createState() => _AuxGateSheetState();
}

class _AuxGateSheetState extends State<_AuxGateSheet> {
  final TextEditingController _passwordController = TextEditingController();
  bool _waiting = true;

  @override
  void initState() {
    super.initState();
    unawaited(_wait());
  }

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _wait() async {
    setState(() => _waiting = true);
    final ok = await widget.aux.waitReady();
    if (!mounted) return;
    setState(() => _waiting = false);
    if (ok) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final aux = widget.aux;
      return SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _sheetTitle(widget.title, null),
            if (aux.error.value.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(aux.error.value,
                        style: const TextStyle(color: Colors.redAccent)),
                    const SizedBox(height: 12),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                          backgroundColor: MyTheme.accent),
                      onPressed: () => Navigator.of(context).pop(false),
                      child: const Text('Fechar',
                          style: TextStyle(color: Colors.black)),
                    ),
                  ],
                ),
              )
            else if (aux.needsPassword.value)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      aux.wrongPassword.value
                          ? 'Senha errada. Digite a senha do computador '
                              'deste cliente.'
                          : 'Digite a senha do computador deste cliente '
                              'para abrir a transferência.',
                      style: const TextStyle(color: Colors.white70),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _passwordController,
                      obscureText: true,
                      style: const TextStyle(color: Colors.white),
                      decoration: const InputDecoration(
                        labelText: 'Senha do cliente',
                        labelStyle: TextStyle(color: Colors.white54),
                      ),
                      onSubmitted: (_) => _submit(),
                    ),
                    const SizedBox(height: 12),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                          backgroundColor: MyTheme.accent),
                      onPressed: _submit,
                      child: const Text('Conectar',
                          style: TextStyle(color: Colors.black)),
                    ),
                  ],
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: MyTheme.accent),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        aux.waitText.value.isNotEmpty
                            ? aux.waitText.value
                            : 'Abrindo a transferência deste cliente…',
                        style: const TextStyle(color: Colors.white70),
                      ),
                    ),
                    if (!_waiting)
                      TextButton(
                        onPressed: () => unawaited(_wait()),
                        child: const Text('Tentar de novo'),
                      ),
                  ],
                ),
              ),
          ],
        ),
      );
    });
  }

  void _submit() {
    final password = _passwordController.text;
    _passwordController.clear();
    widget.aux.submitPassword(password);
    unawaited(_wait());
  }
}

/// Navegador de pastas do cliente na sessão auxiliar. Dois usos:
/// marcar arquivo/pasta para copiar daqui, ou abrir a pasta de
/// destino para colar.
class _RemoteBrowserSheet extends StatefulWidget {
  final String title;
  final String subtitle;
  final MrAuxSession aux;
  final _BrowserMode mode;
  final String confirmLabel;

  /// Build 48: marcar um item desmarca qualquer outro — a
  /// folha do arrasto/direito transfere UMA pasta/arquivo, a
  /// que ele pegou, nunca todas as da lista.
  final bool singleItem;

  const _RemoteBrowserSheet({
    required this.title,
    required this.subtitle,
    required this.aux,
    required this.mode,
    required this.confirmLabel,
    this.singleItem = false,
  });

  @override
  State<_RemoteBrowserSheet> createState() => _RemoteBrowserSheetState();
}

class _RemoteBrowserSheetState extends State<_RemoteBrowserSheet> {
  final TextEditingController _passwordController = TextEditingController();
  final Map<String, Entry> _selected = {};
  bool _loading = true;
  bool _overwrite = false;

  MrAuxSession get _aux => widget.aux;

  // Build 48: chave do item marcado. Caminho vazio (item sem
  // caminho formatado) fazia TODAS as linhas parecerem
  // marcadas ao marcar uma, porque a chave era a mesma ('').
  String _keyFor(Entry entry) => entry.path.isNotEmpty
      ? entry.path
      : '${directoryPathForKey()}/${entry.entryType}/${entry.name}';
  String directoryPathForKey() => _aux.currentRemoteDir;

  void _toggleSelected(Entry entry, bool mark) {
    setState(() {
      if (!mark) {
        _selected.remove(_keyFor(entry));
        return;
      }
      if (widget.singleItem) _selected.clear();
      _selected[_keyFor(entry)] = entry;
    });
  }

  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _prepare() async {
    setState(() => _loading = true);
    await _aux.waitReady();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _open(String path) async {
    setState(() => _loading = true);
    await _aux.openRemoteDir(path);
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _parent() async {
    setState(() => _loading = true);
    await _aux.goParent();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _home() async {
    setState(() => _loading = true);
    await _aux.goHome();
    if (mounted) setState(() => _loading = false);
  }

  void _submitPassword() {
    final password = _passwordController.text;
    _passwordController.clear();
    _aux.submitPassword(password);
    unawaited(_prepare());
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final aux = _aux;
      // Reconstrói quando a pasta muda no controlador remoto.
      final directory = aux.remote.directory.value;
      final entries = directory.entries;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sheetTitle(widget.title, widget.subtitle),
          if (aux.error.value.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Text(aux.error.value,
                  style: const TextStyle(color: Colors.redAccent)),
            )
          else if (aux.needsPassword.value)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    aux.wrongPassword.value
                        ? 'Senha errada. Digite a senha do computador '
                            'deste cliente.'
                        : 'Digite a senha do computador deste cliente '
                            'para abrir a transferência.',
                    style: const TextStyle(color: Colors.white70),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _passwordController,
                    obscureText: true,
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(
                      labelText: 'Senha do cliente',
                      labelStyle: TextStyle(color: Colors.white54),
                    ),
                    onSubmitted: (_) => _submitPassword(),
                  ),
                  const SizedBox(height: 12),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                        backgroundColor: MyTheme.accent),
                    onPressed: _submitPassword,
                    child: const Text('Conectar',
                        style: TextStyle(color: Colors.black)),
                  ),
                ],
              ),
            )
          else if (_loading || !aux.ready)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
              child: Row(
                children: [
                  const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: MyTheme.accent),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      aux.waitText.value.isNotEmpty
                          ? aux.waitText.value
                          : 'Abrindo as pastas deste cliente…',
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ),
                ],
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.home, color: Colors.white70),
                    tooltip: 'Pasta inicial',
                    onPressed: () => unawaited(_home()),
                  ),
                  IconButton(
                    icon: const Icon(Icons.arrow_upward,
                        color: Colors.white70),
                    tooltip: 'Pasta acima',
                    onPressed: () => unawaited(_parent()),
                  ),
                  Expanded(
                    child: Text(
                      directory.path.isEmpty
                          ? aux.remoteHome
                          : directory.path,
                      style: const TextStyle(
                          color: Colors.white54, fontSize: 12),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: entries.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text('Pasta vazia.',
                          style: TextStyle(color: Colors.white54)),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: entries.length,
                      itemBuilder: (context, index) {
                        final entry = entries[index];
                        final isDir = entry.isDirectory || entry.isDrive;
                        final marked = _selected.containsKey(_keyFor(entry));
                        return ListTile(
                          dense: true,
                          leading: Icon(
                            entry.isDrive
                                ? Icons.storage
                                : entry.isDirectory
                                    ? Icons.folder
                                    : Icons.insert_drive_file,
                            color: Colors.white70,
                          ),
                          title: Text(entry.name,
                              style:
                                  const TextStyle(color: Colors.white)),
                          subtitle: entry.isFile
                              ? Text(mrQuadReadableSize(entry.size),
                                  style: const TextStyle(
                                      color: Colors.white38, fontSize: 12))
                              : null,
                          trailing:
                              widget.mode == _BrowserMode.selectItems &&
                                      !entry.isDrive
                                  ? Checkbox(
                                      value: marked,
                                      activeColor: MyTheme.accent,
                                      checkColor: Colors.black,
                                      onChanged: (value) =>
                                          _toggleSelected(
                                              entry, value == true),
                                    )
                                  : (isDir
                                      ? const Icon(Icons.chevron_right,
                                          color: Colors.white38)
                                      : null),
                          onTap: () {
                            if (isDir) {
                              unawaited(_open(entry.path));
                            } else if (widget.mode ==
                                _BrowserMode.selectItems) {
                              _toggleSelected(entry, !marked);
                            }
                          },
                        );
                      },
                    ),
            ),
            if (widget.mode == _BrowserMode.chooseFolder)
              SwitchListTile(
                value: _overwrite,
                onChanged: (value) => setState(() => _overwrite = value),
                title: const Text('Substituir se já existir',
                    style: TextStyle(color: Colors.white)),
                subtitle: const Text(
                  'Desligado: arquivo que já existe aqui é pulado.',
                  style: TextStyle(color: Colors.white54),
                ),
                activeColor: MyTheme.accent,
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                      backgroundColor: MyTheme.accent),
                  onPressed: widget.mode == _BrowserMode.selectItems &&
                          _selected.isEmpty
                      ? null
                      : () {
                          if (widget.mode ==
                              _BrowserMode.selectItems) {
                            Navigator.of(context)
                                .pop(_selected.values.toList());
                          } else {
                            Navigator.of(context).pop(_PasteChoice(
                              directory.path.isEmpty
                                  ? aux.remoteHome
                                  : directory.path,
                              _overwrite,
                            ));
                          }
                        },
                  child: Text(
                    widget.mode == _BrowserMode.selectItems &&
                            _selected.isNotEmpty
                        ? (widget.singleItem
                            ? '${widget.confirmLabel}: '
                                '"${_selected.values.first.name}"'
                            : '${widget.confirmLabel} '
                                '(${_selected.length})')
                        : widget.confirmLabel,
                    style: const TextStyle(color: Colors.black),
                  ),
                ),
              ),
            ),
          ],
        ],
      );
    });
  }
}

/// Barra de progresso DENTRO do quadrado: fase, barra, detalhe,
/// cancelar enquanto anda e fechar o aviso quando termina. Erro em
/// pt-BR aqui, sem diálogo por cima do quad.
class MrQuadTransferOverlay extends StatelessWidget {
  final int cellIndex;
  const MrQuadTransferOverlay({Key? key, required this.cellIndex})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final task = _hub.tasks[cellIndex];
      if (task == null) return const SizedBox.shrink();
      return Obx(() {
        final phase = task.phase.value;
        final isError = phase == MrTransferPhase.erro;
        final isDone = phase == MrTransferPhase.concluido;
        final text = isError
            ? task.error.value
            : (task.detail.value.isNotEmpty
                ? task.detail.value
                : 'Transferindo…');
        return Container(
          color: Colors.black.withOpacity(0.88),
          padding: const EdgeInsets.fromLTRB(10, 6, 4, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    isError
                        ? Icons.error
                        : isDone
                            ? Icons.check_circle
                            : Icons.swap_horiz,
                    size: 16,
                    color: isError
                        ? Colors.redAccent
                        : isDone
                            ? const Color.fromARGB(255, 50, 190, 166)
                            : MyTheme.accent,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      text,
                      style: TextStyle(
                        color: isError ? Colors.redAccent : Colors.white,
                        fontSize: 12,
                      ),
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (task.running)
                    TextButton(
                      onPressed: () => unawaited(task.cancel()),
                      child: const Text('Cancelar',
                          style: TextStyle(color: Colors.white70)),
                    )
                  else
                    IconButton(
                      icon: const Icon(Icons.close,
                          size: 16, color: Colors.white54),
                      tooltip: 'Fechar aviso',
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 32, minHeight: 32),
                      onPressed: () => _hub.tasks.remove(cellIndex),
                    ),
                ],
              ),
              if (task.running) ...[
                const SizedBox(height: 4),
                LinearProgressIndicator(
                  value: task.progress.value < 0
                      ? null
                      : task.progress.value,
                  color: MyTheme.accent,
                  backgroundColor: Colors.white24,
                ),
              ],
            ],
          ),
        );
      });
    });
  }
}

/// Faixa do "copiado" na página do quad: o que está guardado neste
/// aparelho, enviar para todos e limpar. Some quando nada foi
/// copiado.
class MrQuadClipboardBar extends StatelessWidget {
  const MrQuadClipboardBar({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final clip = _hub.clipboard.value;
      if (clip == null) return const SizedBox.shrink();
      final destinations = _hub.destinationsFrom(clip.sourceIndex);
      return Container(
        color: MyTheme.hudPanel2,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            const Icon(Icons.content_paste,
                size: 18, color: MyTheme.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Copiado: ${clip.summary} (de ${clip.sourceLabel}, '
                'guardado neste aparelho)',
                style: const TextStyle(color: Colors.white, fontSize: 13),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton(
              onPressed: destinations.isEmpty
                  ? null
                  : () => unawaited(showQuadSendToAllFlow(context,
                      sourceIndex: clip.sourceIndex)),
              child: const Text('Enviar para todos'),
            ),
            IconButton(
              icon: const Icon(Icons.close, size: 18, color: Colors.white54),
              tooltip: 'Limpar o copiado',
              onPressed: () => unawaited(_hub.clearClipboard()),
            ),
          ],
        ),
      );
    });
  }
}
