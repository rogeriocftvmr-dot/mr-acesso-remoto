// Caminho no repositório: flutter/lib/desktop/widgets/quad_local_cell_desktop.dart
// Quad 2x2 do PC — MR Acesso Remoto (build 30).
// NADA com o nome do aplicativo original aparece em nenhum texto
// visível deste arquivo.
//
// Quarta tela LOCAL opcional do quad: painel escuro com a Área de
// Trabalho e as pastas DESTE computador. Nunca captura a própria
// tela nem mostra o próprio quad (sem espelho infinito): não há
// RemotePage nem sessão remota aqui, só a lista de pastas/arquivos
// locais. Arrastar a alça de uma pasta/arquivo daqui para um
// quadrado remoto envia para a pasta da Área de Trabalho daquele
// cliente; arrastar a alça de um quadrado remoto para cá traz o
// escolhido para a pasta da Área de Trabalho deste computador.
// Nos dois sentidos a barrinha fica no quadrado e o aviso ao
// terminar diz onde está (quad_transfer.dart/quad_transfer_sheet.dart).
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../models/file_model.dart';
import '../../models/quad_model.dart';
import '../../models/quad_transfer.dart';
import '../../common/widgets/quad_transfer_sheet.dart';

class QuadLocalCellDesktop extends StatefulWidget {
  final int index;
  final QuadModel model;

  /// Fecha a tela local e volta ao quadrado vazio.
  final VoidCallback onClose;

  /// Troca este quadrado por uma tela remota (folha de escolha).
  final VoidCallback onChange;

  const QuadLocalCellDesktop({
    Key? key,
    required this.index,
    required this.model,
    required this.onClose,
    required this.onChange,
  }) : super(key: key);

  @override
  State<QuadLocalCellDesktop> createState() =>
      _QuadLocalCellDesktopState();
}

class _QuadLocalCellDesktopState extends State<QuadLocalCellDesktop> {
  String _current = '';
  List<FileSystemEntity> _entries = [];
  bool _loading = true;
  String _error = '';
  MrTransferTask? _refreshedForTask;
  String? _selectedPath;

  QuadModel get _model => widget.model;
  bool get _isSelected => _model.selectedIndex.value == widget.index;
  bool get _isFocused => _model.focusedIndex.value == widget.index;

  // Build 29: Area de Trabalho real, com OneDrive redirecionando
  // (ver mrLocalDesktopRoot). Antes era so home/Desktop: com
  // redirecionamento abria pasta vazia/escondida e parecia que
  // a quarta tela nao abria a Area de Trabalho dele.
  String get _desktopRoot => mrLocalDesktopRoot();

  @override
  void initState() {
    super.initState();
    _current = _desktopRoot;
    unawaited(_load(_current, initial: true));
  }

  Future<void> _load(String dir,
      {bool initial = false, bool fallback = true}) async {
    if (dir.isEmpty) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Não achei a Área de Trabalho deste computador.';
      });
      return;
    }
    // Na abertura o estado ja nasce carregando; setState sincrono
    // dentro do initState nao e necessario.
    if (!initial && mounted) setState(() => _loading = true);
    try {
      final entries = await Directory(dir)
          .list(followLinks: false)
          .where((e) {
            final name = _nameOf(e.path);
            return !name.startsWith('.') &&
                name.toLowerCase() != 'desktop.ini';
          })
          .toList();
      entries.sort((a, b) {
        final aDir = a is Directory;
        final bDir = b is Directory;
        if (aDir != bDir) return aDir ? -1 : 1;
        return _nameOf(a.path)
            .toLowerCase()
            .compareTo(_nameOf(b.path).toLowerCase());
      });
      if (!mounted) return;
      setState(() {
        _current = dir;
        _entries = entries;
        _loading = false;
        _error = '';
      });
    } catch (_) {
      if (!mounted) return;
      // Pasta escolhida ilegivel: volta para a Area de Trabalho
      // real uma vez, em vez de prender a tela local no erro.
      final root = _desktopRoot;
      if (fallback && root.isNotEmpty && root != dir) {
        unawaited(_load(root, fallback: false));
        return;
      }
      setState(() {
        _loading = false;
        _error = 'Não consegui abrir esta pasta deste computador.';
      });
    }
  }

  String _nameOf(String path) => path
      .split(Platform.pathSeparator)
      .where((part) => part.isNotEmpty)
      .last;

  void _goUp() {
    final parent = Directory(_current).parent.path;
    if (parent != _current) unawaited(_load(parent));
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final selected = _isSelected;
      // Transferência terminou caindo aqui: lista atualiza sozinha
      // para a pasta recebida aparecer sem apertar nada.
      final task = MrQuadTransferHub.instance.tasks[widget.index];
      if (task != null &&
          task.phase.value == MrTransferPhase.concluido &&
          !identical(_refreshedForTask, task)) {
        _refreshedForTask = task;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_load(_current));
        });
      }
      return MouseRegion(
        onEnter: (_) {
          if (_model.selectedIndex.value != widget.index) {
            _model.selectedIndex.value = widget.index;
          }
        },
        child: Container(
          decoration: BoxDecoration(
            // Escura, como o resto do quad; opcional: só abre
            // pelo botão "Abrir tela local" do quadrado vazio.
            color: const Color(0xFF101418),
            border: Border.all(
              color: selected
                  ? MyTheme.accent
                  : Colors.grey.withOpacity(0.4),
              width: selected ? 2.0 : 1.0,
            ),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Column(
            children: [
              _buildMiniBar(),
              Expanded(child: _buildBody()),
            ],
          ),
        ),
      );
    });
  }

  Widget _miniBarButton(
      IconData icon, String tooltip, VoidCallback onPressed) {
    return IconButton(
      icon: Icon(icon, size: 18, color: Colors.white70),
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
      onPressed: onPressed,
    );
  }

  Widget _buildMiniBar() {
    return Container(
      color: const Color(0xFF1A1A1A),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: const BoxDecoration(
              color: Color.fromARGB(255, 50, 190, 166),
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          const Expanded(
            child: Text(
              'Este computador · Área de Trabalho',
              style: TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.bold,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          _miniBarButton(
            _isFocused ? Icons.fullscreen_exit : Icons.fullscreen,
            _isFocused ? 'Voltar ao quad' : 'Ampliar',
            () => _model.focusedIndex.value =
                _isFocused ? null : widget.index,
          ),
          _miniBarButton(Icons.refresh, 'Atualizar pastas',
              () => unawaited(_load(_current))),
          _miniBarButton(
              Icons.swap_horiz, 'Trocar por tela remota', widget.onChange),
          _miniBarButton(
              Icons.close, 'Fechar tela local', widget.onClose),
        ],
      ),
    );
  }

  Widget _buildBody() {
    return DragTarget<MrQuadDragPayload>(
      // Só aceita a alça de quadrado remoto. Item da própria tela
      // local soltado aqui não faz nada (já está neste PC).
      onWillAcceptWithDetails: (details) =>
          details.data.localPaths.isEmpty &&
          details.data.sourceIndex != widget.index,
      onAcceptWithDetails: (details) {
        unawaited(showQuadCopyToLocalFlow(
            context, details.data.sourceIndex, widget.index));
      },
      builder: (context, candidateData, rejectedData) {
        return Stack(
          children: [
            Positioned.fill(child: _buildFolderList()),
            if (candidateData.isNotEmpty)
              Positioned.fill(
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: MyTheme.accent, width: 3),
                    color: MyTheme.accent.withOpacity(0.12),
                  ),
                  child: const Center(
                    child: Text(
                      'Solte para trazer para a Área de Trabalho '
                      'deste computador',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: MrQuadTransferOverlay(cellIndex: widget.index),
            ),
          ],
        );
      },
    );
  }

  // Build 30: tela local e AREA DE TRABALHO VISUAL, nao lista de
  // arquivos. Papel de parede proprio (nunca captura da tela, sem
  // espelho do quad), icones das pastas/arquivos da Area de
  // Trabalho real em grade como no Windows, clique seleciona,
  // dois cliques abrem a pasta, arrastar o icone inteiro envia
  // para o quadrado remoto. Barra de tarefas embaixo com a pasta
  // aberta e a hora real deste computador.
  Widget _buildFolderList() {
    final hub = MrQuadTransferHub.instance;
    final now = DateTime.now();
    final hora =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    return Stack(
      children: [
        Positioned.fill(
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color(0xFF0B2A5B),
                  Color(0xFF0E4D7A),
                  Color(0xFF123B6D),
                  Color(0xFF2A1E5C),
                ],
              ),
            ),
          ),
        ),
        Positioned(
          right: -60,
          top: -60,
          child: Container(
            width: 220,
            height: 220,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: MyTheme.hudCyan.withOpacity(0.14),
            ),
          ),
        ),
        Positioned(
          left: -80,
          bottom: 30,
          child: Container(
            width: 260,
            height: 260,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: const Color(0xFF7C4DFF).withOpacity(0.16),
            ),
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_upward,
                        size: 18, color: Colors.white),
                    tooltip: 'Pasta acima',
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 28, minHeight: 28),
                    onPressed: _current.isEmpty ? null : _goUp,
                  ),
                  Expanded(
                    child: Text(
                      _current.isEmpty ? 'Área de Trabalho' : _current,
                      style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          shadows: [Shadow(blurRadius: 4)]),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            Obx(() {
              final clip = hub.clipboard.value;
              if (clip == null || clip.fromLocalDevice) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
                child: SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                        backgroundColor: MyTheme.accent),
                    icon: const Icon(Icons.download, color: Colors.black),
                    label: Text(
                      'Guardar o copiado aqui (${clip.summary})',
                      style: const TextStyle(color: Colors.black),
                      overflow: TextOverflow.ellipsis,
                    ),
                    onPressed: () async {
                      final ok = await hub
                          .deliverClipboardToLocalDesktop(widget.index);
                      if (!mounted) return;
                      showToast(
                        ok
                            ? 'Transferência terminou. Está na Área de '
                                'Trabalho deste computador, na pasta '
                                '"${FileController.mrReceivedFolderName}".'
                            : 'Não guardou neste computador. '
                                'Veja o aviso na tela local.',
                        timeout: const Duration(seconds: 6),
                      );
                    },
                  ),
                ),
              );
            }),
            Expanded(child: _buildDesktopIcons()),
            Container(
              height: 36,
              color: const Color(0xCC0A0F16),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                children: [
                  const Icon(Icons.desktop_windows,
                      size: 18, color: Colors.white),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _current.isEmpty
                          ? 'Área de Trabalho deste computador'
                          : _nameOf(_current),
                      style: const TextStyle(
                          color: Colors.white, fontSize: 12),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(hora,
                      style: const TextStyle(
                          color: Colors.white70, fontSize: 12)),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildDesktopIcons() {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    }
    if (_error.isNotEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(_error,
              style: const TextStyle(
                  color: Colors.white, shadows: [Shadow(blurRadius: 4)]),
              textAlign: TextAlign.center),
        ),
      );
    }
    if (_entries.isEmpty) {
      return const Center(
        child: Text('Área de Trabalho vazia.',
            style: TextStyle(
                color: Colors.white, shadows: [Shadow(blurRadius: 4)])),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final colunas =
            (constraints.maxWidth / 96).floor().clamp(2, 12);
        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: colunas,
            mainAxisExtent: 104,
            crossAxisSpacing: 6,
            mainAxisSpacing: 6,
          ),
          itemCount: _entries.length,
          itemBuilder: (context, i) => _buildDesktopIcon(_entries[i]),
        );
      },
    );
  }

  Widget _buildDesktopIcon(FileSystemEntity entry) {
    final isDir = entry is Directory;
    final name = _nameOf(entry.path);
    final isReceivedFolder =
        isDir && name == FileController.mrReceivedFolderName;
    final selected = _selectedPath == entry.path;
    final icon = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          isDir ? Icons.folder : Icons.insert_drive_file,
          size: 44,
          color: isReceivedFolder
              ? MyTheme.accent
              : isDir
                  ? const Color(0xFFFFC94D)
                  : Colors.white,
          shadows: const [Shadow(blurRadius: 6, color: Colors.black54)],
        ),
        const SizedBox(height: 4),
        Text(
          name,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            shadows: [Shadow(blurRadius: 4, color: Colors.black)],
          ),
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        if (isReceivedFolder)
          const Text('recebidos caem aqui',
              style: TextStyle(color: Colors.white70, fontSize: 9),
              textAlign: TextAlign.center),
      ],
    );
    return Draggable<MrQuadDragPayload>(
      data: MrQuadDragPayload(widget.index, localPaths: [entry.path]),
      feedback: Material(
        color: Colors.transparent,
        child: Container(
          padding:
              const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: MyTheme.hudPanel2,
            border: Border.all(color: MyTheme.accent),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text('Enviar "$name"',
              style: const TextStyle(color: Colors.white, fontSize: 12)),
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.35, child: icon),
      child: GestureDetector(
        onTap: () => setState(() => _selectedPath = entry.path),
        onDoubleTap:
            isDir ? () => unawaited(_load(entry.path)) : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? Colors.white.withOpacity(0.22)
                : Colors.transparent,
            border: Border.all(
              color: selected
                  ? Colors.white.withOpacity(0.65)
                  : Colors.transparent,
            ),
            borderRadius: BorderRadius.circular(6),
          ),
          child: icon,
        ),
      ),
    );
  }

  String _fileSizeText(String path) {
    try {
      return mrQuadReadableSize(File(path).lengthSync());
    } catch (_) {
      return 'Arquivo deste computador';
    }
  }
}
