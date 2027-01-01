// Caminho no repositório: flutter/lib/desktop/widgets/quad_local_cell_desktop.dart
// Quad 2x2 do PC — MR Acesso Remoto (build 33).
// NADA com o nome do aplicativo original aparece em nenhum texto
// visível deste arquivo.
//
// Tela LOCAL do quad (build 31, print dele 31/12 19:55): captura
// REAL da Área de Trabalho deste computador, mesma qualidade e
// imagem — papel de parede, ícones e barra de tarefas de verdade,
// não desenho. Sem espelho infinito: antes de capturar, a janela
// do programa sai da captura (WDA_EXCLUDEFROMCAPTURE), então o
// quad nunca aparece dentro da própria tela local. Se o Windows
// não aceitar excluir a janela, NÃO captura (cairia no espelho):
// mostra as pastas e avisa. Pastas continuam no botão de pastas
// para arrastar arquivo local -> remoto. Arrastar a alça de uma pasta/arquivo daqui para um
// quadrado remoto envia para a pasta da Área de Trabalho daquele
// cliente; arrastar a alça de um quadrado remoto para cá traz o
// escolhido para a pasta da Área de Trabalho deste computador.
// Nos dois sentidos a barrinha fica no quadrado e o aviso ao
// terminar diz onde está (quad_transfer.dart/quad_transfer_sheet.dart).
import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../models/file_model.dart';
import '../../models/quad_model.dart';
import '../../models/quad_transfer.dart';
import '../../common/widgets/quad_transfer_sheet.dart';

/// Build 33: uma tela física DESTE computador (monitor local).
/// O PC dele tem 3 telas: cada quadrado local mostra UMA tela
/// escolhida (Tela 1, 2 ou 3), cheia e nítida — nunca as 3
/// compostas pequeninas como print (foto dele 01/01 09:11).
class MrLocalDisplay {
  final int index;
  final int x;
  final int y;
  final int width;
  final int height;
  final bool primary;
  const MrLocalDisplay(
      this.index, this.x, this.y, this.width, this.height, this.primary);
  String get label =>
      'Tela ${index + 1}${primary ? ' (principal)' : ''} · ${width}x$height';
}

/// Telas físicas deste computador, na ordem do Windows com a
/// principal primeiro na numeração dele (Tela 1 = principal).
List<MrLocalDisplay> mrLocalDisplays() => _MrDesktopCapture.displays();

class QuadLocalCellDesktop extends StatefulWidget {
  final int index;
  final QuadModel model;

  /// Build 33: qual tela física deste PC entra neste quadrado.
  final int localDisplayIndex;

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
    this.localDisplayIndex = 0,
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
  // Build 31: captura real da Area de Trabalho.
  ui.Image? _capture;
  Timer? _captureTimer;
  bool _capturing = false;
  bool _showFolders = false;
  String _captureError = '';
  final _MrDesktopCapture _desktopCapture = _MrDesktopCapture();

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
    if (Platform.isWindows) {
      unawaited(_captureDesktop());
      _captureTimer = Timer.periodic(
          const Duration(milliseconds: 700), (_) => _captureDesktop());
    }
  }

  @override
  void dispose() {
    _captureTimer?.cancel();
    _desktopCapture.restore();
    _capture?.dispose();
    super.dispose();
  }

  Future<void> _captureDesktop() async {
    if (_capturing || !mounted) return;
    _capturing = true;
    try {
      final shot = _desktopCapture.capture(widget.localDisplayIndex);
      if (shot == null) {
        if (mounted && _captureError.isEmpty) {
          setState(() => _captureError =
              'Este Windows não deixou excluir o quad da captura. '
              'Para não virar espelho infinito, mostro as pastas.');
        }
        return;
      }
      final completer = Completer<ui.Image>();
      ui.decodeImageFromPixels(shot.bytes, shot.width, shot.height,
          ui.PixelFormat.bgra8888, completer.complete);
      final image = await completer.future;
      if (!mounted) {
        image.dispose();
        return;
      }
      final old = _capture;
      setState(() {
        _capture = image;
        _captureError = '';
      });
      old?.dispose();
    } catch (_) {
      if (mounted && _captureError.isEmpty) {
        setState(() => _captureError =
            'Não consegui capturar a Área de Trabalho real. '
            'Mostro as pastas.');
      }
    } finally {
      _capturing = false;
    }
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
          Expanded(
            child: Text(
              'Este computador · Tela ${widget.localDisplayIndex + 1}',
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
          _miniBarButton(
            _showFolders ? Icons.photo : Icons.folder_open,
            _showFolders
                ? 'Ver Área de Trabalho real'
                : 'Pastas para arrastar arquivo',
            () => setState(() => _showFolders = !_showFolders),
          ),
          _miniBarButton(Icons.refresh, 'Atualizar', () {
            unawaited(_load(_current));
            unawaited(_captureDesktop());
          }),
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
            Positioned.fill(child: _buildLocalBody()),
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

  // Build 31: padrao e a captura REAL (papel de parede, icones e
  // barra de tarefas de verdade, enquadrada inteira sem cortar).
  // Pastas so no botao, para arrastar arquivo local -> remoto.
  Widget _buildLocalBody() {
    if (_showFolders || _capture == null) {
      return Column(
        children: [
          if (_captureError.isNotEmpty && !_showFolders)
            Container(
              width: double.infinity,
              color: const Color(0xFF3A2A00),
              padding: const EdgeInsets.all(8),
              child: Text(_captureError,
                  style: const TextStyle(
                      color: Colors.white, fontSize: 12)),
            ),
          Expanded(child: _buildFolderList()),
        ],
      );
    }
    // Build 33: captura clicável e arrastável. Camada sobre a
    // imagem com as pastas/arquivos REAIS da Área de Trabalho em
    // grade (coluna a coluna, como os ícones do Windows): passar
    // o mouse mostra o nome, clicar seleciona, dois cliques abrem
    // a pasta e ARRASTAR a pasta leva para o quadrado remoto
    // (mesmo payload da vista de pastas). Não é print morto.
    return Container(
      color: Colors.black,
      child: LayoutBuilder(builder: (context, constraints) {
        final img = _capture!;
        final scale = (constraints.maxWidth / img.width)
            .clamp(0.0, constraints.maxHeight / img.height);
        final w = img.width * scale;
        final h = img.height * scale;
        final dx = (constraints.maxWidth - w) / 2;
        final dy = (constraints.maxHeight - h) / 2;
        return Stack(children: [
          Positioned(
            left: dx,
            top: dy,
            width: w,
            height: h,
            child: RawImage(
              image: img,
              fit: BoxFit.fill,
              filterQuality: FilterQuality.high,
            ),
          ),
          Positioned(
            left: dx,
            top: dy,
            width: w,
            height: h,
            child: _buildCaptureOverlay(w, h),
          ),
        ]);
      }),
    );
  }

  // Build 33: camada clicável/arrastável sobre a captura real.
  // Cada célula é uma pasta/arquivo real da Área de Trabalho
  // (nome no hover/seleção); arrastar envia aquele caminho de
  // verdade para o quadrado remoto onde soltar.
  Widget _buildCaptureOverlay(double w, double h) {
    if (_entries.isEmpty) return const SizedBox.shrink();
    const cellW = 92.0;
    const cellH = 104.0;
    final rows = (h / cellH).floor().clamp(1, 12);
    return Stack(children: [
      for (var i = 0; i < _entries.length; i++)
        if ((i ~/ rows) * cellW + cellW <= w)
          Positioned(
            left: (i ~/ rows) * cellW + 4,
            top: (i % rows) * cellH + 4,
            width: cellW - 8,
            height: cellH - 8,
            child: _buildOverlayEntry(_entries[i]),
          ),
    ]);
  }

  Widget _buildOverlayEntry(FileSystemEntity entry) {
    final isDir = entry is Directory;
    final name = _nameOf(entry.path);
    final selected = _selectedPath == entry.path;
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
      child: Tooltip(
        message: name,
        child: GestureDetector(
          onTap: () => setState(() => _selectedPath = entry.path),
          onDoubleTap: isDir
              ? () => setState(() => _showFolders = true)
              : null,
          child: Container(
            decoration: BoxDecoration(
              color: selected
                  ? Colors.white.withOpacity(0.22)
                  : Colors.transparent,
              border: Border.all(
                color: selected
                    ? Colors.white.withOpacity(0.8)
                    : Colors.white.withOpacity(0.0),
              ),
              borderRadius: BorderRadius.circular(6),
            ),
            child: selected
                ? Align(
                    alignment: Alignment.bottomCenter,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4, vertical: 2),
                      color: Colors.black.withOpacity(0.65),
                      child: Text(name,
                          style: const TextStyle(
                              color: Colors.white, fontSize: 10),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center),
                    ),
                  )
                : null,
          ),
        ),
      ),
    );
  }

  // Build 30: pastas da Area de Trabalho (botao de pastas).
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


class _MrShot {
  final Uint8List bytes;
  final int width;
  final int height;
  const _MrShot(this.bytes, this.width, this.height);
}

// Captura real da Area de Trabalho no Windows, sem espelho:
// WDA_EXCLUDEFROMCAPTURE tira a janela do programa de qualquer
// captura; so entao o BitBlt da tela pega papel de parede, icones
// e barra de tarefas reais, em resolucao cheia (mesma qualidade).
// Se excluir falhar, devolve null e nada e capturado.
class _MrDesktopCapture {
  static const int _wdaNone = 0x00;
  static const int _wdaExcludeFromCapture = 0x11;
  static const int _smXVirtualScreen = 76;
  static const int _smYVirtualScreen = 77;
  static const int _smCxVirtualScreen = 78;
  static const int _smCyVirtualScreen = 79;
  static const int _srccopy = 0x00CC0020;
  static const int _dibRgbColors = 0;

  int _hwnd = 0;
  bool _excluded = false;
  bool _failed = false;

  DynamicLibrary get _user32 => DynamicLibrary.open('user32.dll');
  DynamicLibrary get _gdi32 => DynamicLibrary.open('gdi32.dll');
  DynamicLibrary get _kernel32 => DynamicLibrary.open('kernel32.dll');

  bool _excludeOwnWindow() {
    if (_excluded) return true;
    if (_failed) return false;
    try {
      final getForeground = _user32.lookupFunction<IntPtr Function(),
          int Function()>('GetForegroundWindow');
      final getPid = _kernel32.lookupFunction<Uint32 Function(),
          int Function()>('GetCurrentProcessId');
      final getWindowPid = _user32.lookupFunction<
          Uint32 Function(IntPtr, Pointer<Uint32>),
          int Function(int, Pointer<Uint32>)>(
          'GetWindowThreadProcessId');
      final setAffinity = _user32.lookupFunction<
          Int32 Function(IntPtr, Uint32),
          int Function(int, int)>('SetWindowDisplayAffinity');
      final hwnd = getForeground();
      if (hwnd == 0) return false;
      // So exclui se a janela da frente for deste programa.
      final pidPtr = Pointer<Uint32>.fromAddress(
          _kernel32.lookupFunction<IntPtr Function(Uint32, IntPtr),
              int Function(int, int)>('GlobalAlloc')(0, 4));
      var ownerPid = 0;
      if (pidPtr.address != 0) {
        getWindowPid(hwnd, pidPtr);
        ownerPid = pidPtr.value;
        _kernel32.lookupFunction<IntPtr Function(IntPtr),
            int Function(int)>('GlobalFree')(pidPtr.address);
      }
      if (ownerPid != getPid()) return false;
      if (setAffinity(hwnd, _wdaExcludeFromCapture) == 0) {
        _failed = true;
        return false;
      }
      _hwnd = hwnd;
      _excluded = true;
      return true;
    } catch (_) {
      _failed = true;
      return false;
    }
  }

  void restore() {
    if (!_excluded || _hwnd == 0) return;
    try {
      _user32.lookupFunction<Int32 Function(IntPtr, Uint32),
          int Function(int, int)>(
          'SetWindowDisplayAffinity')(_hwnd, _wdaNone);
    } catch (_) {}
    _excluded = false;
  }

  /// Build 33: telas físicas via EnumDisplayMonitors. Principal
  /// vira Tela 1; as outras seguem a ordem do Windows.
  static List<MrLocalDisplay> displays() {
    if (!Platform.isWindows) {
      return const [MrLocalDisplay(0, 0, 0, 1920, 1080, true)];
    }
    try {
      final user32 = DynamicLibrary.open('user32.dll');
      final found = <MrLocalDisplay>[];
      final callback = NativeCallable<
          Int32 Function(IntPtr, IntPtr, Pointer<Int32>, IntPtr)>.isolateLocal(
        (int hMonitor, int hdc, Pointer<Int32> rect, int data) {
          // MONITORINFO: cbSize, rcMonitor(4), rcWork(4), dwFlags.
          final info = Pointer<Uint8>.fromAddress(
              DynamicLibrary.open('kernel32.dll')
                  .lookupFunction<IntPtr Function(Uint32, IntPtr),
                      int Function(int, int)>('GlobalAlloc')(0, 40));
          if (info.address != 0) {
            ByteData.sublistView(info.asTypedList(40))
                .setUint32(0, 40, Endian.little);
            final ok = user32.lookupFunction<
                Int32 Function(IntPtr, Pointer<Uint8>),
                int Function(int, Pointer<Uint8>)>(
                'GetMonitorInfoW')(hMonitor, info);
            if (ok != 0) {
              final d = ByteData.sublistView(info.asTypedList(40));
              final left = d.getInt32(4, Endian.little);
              final top = d.getInt32(8, Endian.little);
              final right = d.getInt32(12, Endian.little);
              final bottom = d.getInt32(16, Endian.little);
              final flags = d.getUint32(36, Endian.little);
              found.add(MrLocalDisplay(found.length, left, top,
                  right - left, bottom - top, flags & 1 != 0));
            }
            DynamicLibrary.open('kernel32.dll')
                .lookupFunction<IntPtr Function(IntPtr),
                    int Function(int)>('GlobalFree')(info.address);
          }
          return 1;
        },
        exceptionalReturn: 0,
      );
      user32.lookupFunction<
          Int32 Function(IntPtr, IntPtr,
              Pointer<NativeFunction<Int32 Function(IntPtr, IntPtr, Pointer<Int32>, IntPtr)>>,
              IntPtr),
          int Function(
              int,
              int,
              Pointer<NativeFunction<Int32 Function(IntPtr, IntPtr, Pointer<Int32>, IntPtr)>>,
              int)>(
          'EnumDisplayMonitors')(0, 0, callback.nativeFunction, 0);
      callback.close();
      if (found.isEmpty) {
        return const [MrLocalDisplay(0, 0, 0, 1920, 1080, true)];
      }
      found.sort((a, b) => (b.primary ? 1 : 0) - (a.primary ? 1 : 0));
      return [
        for (var i = 0; i < found.length; i++)
          MrLocalDisplay(i, found[i].x, found[i].y, found[i].width,
              found[i].height, found[i].primary)
      ];
    } catch (_) {
      return const [MrLocalDisplay(0, 0, 0, 1920, 1080, true)];
    }
  }

  _MrShot? capture([int displayIndex = 0]) {
    if (!Platform.isWindows || !_excludeOwnWindow()) return null;
    var screenDc = 0;
    var memDc = 0;
    var bitmap = 0;
    var bitsPtr = 0;
    var infoPtr = 0;
    try {
      final getMetrics = _user32.lookupFunction<Int32 Function(Int32),
          int Function(int)>('GetSystemMetrics');
      // Build 33: SÓ a tela escolhida, cheia e nítida. Antes era
      // a tela virtual inteira (as 3 compostas pequeninas, como
      // print — foto dele 01/01 09:11).
      final telas = displays();
      final tela = telas[displayIndex.clamp(0, telas.length - 1)];
      final x = tela.x;
      final y = tela.y;
      final width = tela.width;
      final height = tela.height;
      if (width <= 0 || height <= 0) return null;
      final getDc = _user32.lookupFunction<IntPtr Function(IntPtr),
          int Function(int)>('GetDC');
      final createDc = _gdi32.lookupFunction<IntPtr Function(IntPtr),
          int Function(int)>('CreateCompatibleDC');
      final createBitmap = _gdi32.lookupFunction<
          IntPtr Function(IntPtr, Int32, Int32),
          int Function(int, int, int)>('CreateCompatibleBitmap');
      final selectObject = _gdi32.lookupFunction<
          IntPtr Function(IntPtr, IntPtr),
          int Function(int, int)>('SelectObject');
      final bitBlt = _gdi32.lookupFunction<
          Int32 Function(IntPtr, Int32, Int32, Int32, Int32, IntPtr,
              Int32, Int32, Uint32),
          int Function(int, int, int, int, int, int, int, int, int)>(
          'BitBlt');
      final getDiBits = _gdi32.lookupFunction<
          Int32 Function(IntPtr, IntPtr, Uint32, Uint32,
              Pointer<Uint8>, Pointer<Uint8>, Uint32),
          int Function(int, int, int, int, Pointer<Uint8>,
              Pointer<Uint8>, int)>('GetDIBits');
      final globalAlloc = _kernel32.lookupFunction<
          IntPtr Function(Uint32, IntPtr),
          int Function(int, int)>('GlobalAlloc');

      screenDc = getDc(0);
      memDc = createDc(screenDc);
      bitmap = createBitmap(screenDc, width, height);
      if (screenDc == 0 || memDc == 0 || bitmap == 0) return null;
      selectObject(memDc, bitmap);
      if (bitBlt(memDc, 0, 0, width, height, screenDc, x, y,
              _srccopy) ==
          0) {
        return null;
      }
      final byteCount = width * height * 4;
      bitsPtr = globalAlloc(0, byteCount);
      infoPtr = globalAlloc(0, 40);
      if (bitsPtr == 0 || infoPtr == 0) return null;
      final info = Pointer<Uint8>.fromAddress(infoPtr)
          .asTypedList(40);
      final header = ByteData.sublistView(info);
      header.setUint32(0, 40, Endian.little);
      header.setInt32(4, width, Endian.little);
      header.setInt32(8, -height, Endian.little); // topo primeiro
      header.setUint16(12, 1, Endian.little);
      header.setUint16(14, 32, Endian.little);
      header.setUint32(16, 0, Endian.little); // BI_RGB
      final lines = getDiBits(memDc, bitmap, 0, height,
          Pointer<Uint8>.fromAddress(bitsPtr),
          Pointer<Uint8>.fromAddress(infoPtr), _dibRgbColors);
      if (lines == 0) return null;
      final bytes = Uint8List.fromList(
          Pointer<Uint8>.fromAddress(bitsPtr).asTypedList(byteCount));
      return _MrShot(bytes, width, height);
    } catch (_) {
      return null;
    } finally {
      try {
        final globalFree = _kernel32.lookupFunction<
            IntPtr Function(IntPtr), int Function(int)>('GlobalFree');
        if (bitsPtr != 0) globalFree(bitsPtr);
        if (infoPtr != 0) globalFree(infoPtr);
        if (bitmap != 0) {
          _gdi32.lookupFunction<Int32 Function(IntPtr),
              int Function(int)>('DeleteObject')(bitmap);
        }
        if (memDc != 0) {
          _gdi32.lookupFunction<Int32 Function(IntPtr),
              int Function(int)>('DeleteDC')(memDc);
        }
        if (screenDc != 0) {
          _user32.lookupFunction<Int32 Function(IntPtr, IntPtr),
              int Function(int, int)>('ReleaseDC')(0, screenDc);
        }
      } catch (_) {}
    }
  }
}
