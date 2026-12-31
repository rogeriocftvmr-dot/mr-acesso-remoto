// Caminho no repositório: flutter/lib/models/quad_transfer.dart
// Transferência entre quadrados do quad — MR Acesso Remoto (build 28).
// NADA com o nome do aplicativo original aparece em nenhum texto visível
// deste arquivo.
//
// COMO FUNCIONA DE VERDADE (sem promessa falsa):
// Não existe transferência direta cliente -> cliente no núcleo. A ação
// de arquivo (FileAction) só é aceita pelo computador do cliente numa
// conexão aberta como transferência de arquivos: no host, o tratador
// exige `file_transfer.is_some()` (src/server/connection.rs, ramo
// `message::Union::FileAction`); numa sessão de tela normal a mesma
// ação é ignorada em silêncio. Por isso este arquivo NÃO chama
// `bind.sessionSendFiles` na sessão do quadrado.
//
// O caminho honesto, com o que já existe e sem exigir atualização do
// cliente: para cada computador envolvido abrimos uma sessão AUXILIAR
// de transferência de arquivos (FFI novo, `isFileTransfer: true`),
// herdando a autorização da sessão do quadrado pelo token de sessão
// irmã (`bind.sessionGetConnToken` + `connToken`, mesmo mecanismo da
// build 26; no host, `has_authorized_sibling` vale para qualquer tipo
// de conexão, depois da checagem de permissão de transferência).
// Copiar = baixar do cliente de origem para uma pasta temporária
// NESTE aparelho. Colar = enviar dessa pasta para o cliente de
// destino. "Enviar para todos" = um envio por destino, em paralelo,
// cada um com a sua barra de progresso no próprio quadrado.
//
// Consequências que a interface mostra sem esconder: o arquivo passa
// pelo aparelho do técnico (ocupa espaço temporário aqui), a
// velocidade é a da conexão de cada cliente (relay divide a banda
// entre os envios simultâneos) e o cliente precisa estar com a
// transferência de arquivos permitida (permissão `enable-file-transfer`
// no computador dele; sem ela o host responde
// "No permission of file transfer" e mostramos isso em pt-BR).
import 'dart:async';
import 'dart:io';

import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../common.dart';
import 'dvr_model.dart';
import 'file_model.dart';
import 'model.dart';
import 'platform_model.dart';

/// Tamanho legível em pt-BR.
String mrQuadReadableSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(kb < 10 ? 1 : 0)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(gb < 10 ? 2 : 1)} GB';
}

/// Build 29 (PC): Area de Trabalho REAL deste computador.
///
/// So `home/Desktop` nao basta: com o OneDrive redirecionando a
/// Area de Trabalho, a pasta visivel mora em
/// `OneDrive/Desktop` (ou `OneDrive/Area de Trabalho`) e
/// `home/Desktop` pode existir vazia/escondida — a quarta tela
/// abria "vazia" e a pasta de recebidos nascia fora da area que
/// ele ve. Candidatos: OneDrive/Consumer/Commercial e home,
/// nomes Desktop e Area de Trabalho; vence quem tem a pasta de
/// recebidos e mais itens (empate vazio prefere OneDrive, que e
/// o redirecionamento). Nenhum candidato: cria home/Desktop.
/// Sem home conhecida devolve vazio, nunca inventa caminho.
String mrLocalDesktopRoot() {
  String join(String dir, String name) =>
      dir.endsWith(Platform.pathSeparator)
          ? '$dir$name'
          : '$dir${Platform.pathSeparator}$name';
  final env = Platform.environment;
  final home = env['USERPROFILE'] ?? env['HOME'] ?? '';
  final bases = <String>[
    if ((env['OneDrive'] ?? '').isNotEmpty) env['OneDrive']!,
    if ((env['OneDriveConsumer'] ?? '').isNotEmpty)
      env['OneDriveConsumer']!,
    if ((env['OneDriveCommercial'] ?? '').isNotEmpty)
      env['OneDriveCommercial']!,
    if (home.isNotEmpty) home,
  ];
  final seen = <String>{};
  String best = '';
  var bestScore = -1;
  for (var i = 0; i < bases.length; i++) {
    for (final name in const ['Desktop', 'Área de Trabalho']) {
      final candidate = join(bases[i], name);
      if (!seen.add(candidate.toLowerCase())) continue;
      final dir = Directory(candidate);
      if (!dir.existsSync()) continue;
      var score = i < bases.length - 1 ? 10 : 0;
      try {
        if (Directory(join(candidate, FileController.mrReceivedFolderName))
            .existsSync()) {
          score += 1000;
        }
        var count = 0;
        for (final _ in dir.listSync(followLinks: false)) {
          count++;
          if (count >= 200) break;
        }
        score += count;
      } catch (_) {
        // Pasta sem leitura nao vence uma legivel.
        score -= 100;
      }
      if (score > bestScore) {
        bestScore = score;
        best = candidate;
      }
    }
  }
  if (best.isNotEmpty) return best;
  if (home.isEmpty) return '';
  final desktop = join(home, 'Desktop');
  try {
    Directory(desktop).createSync(recursive: true);
    return desktop;
  } catch (_) {
    return Directory(home).existsSync() ? home : '';
  }
}

/// Traduz os erros conhecidos do núcleo/host para pt-BR. O que não
/// conhecemos volta como veio (melhor mostrar o erro real do que
/// inventar uma explicação).
String mrQuadTranslateError(String raw) {
  final s = raw.trim();
  if (s.contains('No permission of file transfer')) {
    return 'Transferência de arquivos desligada neste cliente. '
        'Ative a permissão de transferência de arquivos no computador dele.';
  }
  if (s.contains('ID does not exist')) {
    return 'ID não existe. Confira o ID deste quadrado.';
  }
  if (s.contains('Failed to connect to rendezvous server')) {
    return 'Não conseguiu falar com o servidor. Confira a internet.';
  }
  if (s.contains('connection abort') || s.contains('os error 103')) {
    return 'A conexão caiu no caminho. Tente de novo.';
  }
  if (s == 'Timeout' || s.contains('timeout')) {
    return 'Demorou demais e a transferência parou. Tente de novo.';
  }
  if (s.contains('Wrong Password')) {
    return 'Senha errada deste cliente.';
  }
  if (s.contains('Offline')) {
    return 'Este cliente está fora do ar agora.';
  }
  if (s.contains('No Password Access')) {
    return 'Este cliente só aceita conexão com aceite na tela dele. '
        'A sessão do quadrado precisa estar conectada antes de transferir.';
  }
  if (s.contains('Connection not allowed')) {
    return 'Conexão não permitida neste cliente.';
  }
  if (s.contains('skipped')) {
    return 'Arquivo pulado (já existia igual no destino).';
  }
  if (s.contains('cancel')) {
    return 'Transferência cancelada.';
  }
  return s;
}

/// Um quadrado registrado no coordenador de transferência. A célula
/// (celular ou PC) registra ao montar e desregistra ao desmontar; é
/// assim que "colar em outro quadrado" e "enviar para todos" enxergam
/// os destinos sem a página precisar passar referência para ninguém.
class MrQuadCellRef {
  final int index;
  final String label;
  final String peerId;

  /// Sessão de tela do quadrado (para pegar o token de irmã). Pode ser
  /// null enquanto o quadrado ainda está conectando.
  final FFI? Function() ffi;

  /// true quando a tela do quadrado já chegou (sessão autorizada).
  final bool Function() connected;

  const MrQuadCellRef({
    required this.index,
    required this.label,
    required this.peerId,
    required this.ffi,
    required this.connected,
  });

  String get peerKey => peerId.replaceAll(' ', '');
}

/// Um item já copiado para este aparelho, pronto para colar.
class MrStagedItem {
  final String name;
  final String localPath;
  final bool isDir;
  final int size;

  const MrStagedItem({
    required this.name,
    required this.localPath,
    required this.isDir,
    required this.size,
  });
}

/// O "copiado" do quad: itens guardados NESTE aparelho (pasta
/// temporária) ou, no PC, arquivos do próprio computador do técnico
/// (arrastados do Explorador; nesse caso nada é apagado depois).
class MrQuadClipboard {
  final String sourceLabel;

  /// Quadrado de origem; -1 quando veio deste aparelho.
  final int sourceIndex;

  /// ID do cliente de origem; vazio quando veio deste aparelho.
  final String sourcePeerId;
  final List<MrStagedItem> items;

  /// Pasta temporária neste aparelho; vazia quando `fromLocalDevice`.
  final String stagingDir;
  final bool fromLocalDevice;
  final DateTime copiedAt;

  const MrQuadClipboard({
    required this.sourceLabel,
    required this.sourceIndex,
    required this.sourcePeerId,
    required this.items,
    required this.stagingDir,
    required this.fromLocalDevice,
    required this.copiedAt,
  });

  int get totalSize => items.fold(0, (sum, item) => sum + item.size);

  String get summary {
    if (items.length == 1) {
      final item = items.first;
      return '${item.isDir ? 'Pasta' : 'Arquivo'} "${item.name}"'
          '${item.size > 0 ? ' (${mrQuadReadableSize(item.size)})' : ''}';
    }
    return '${items.length} itens (${mrQuadReadableSize(totalSize)})';
  }
}

enum MrTransferPhase {
  preparando,
  baixando,
  enviando,
  concluido,
  erro,
  cancelado,
}

/// Uma transferência em andamento (ou a última) de UM quadrado. A
/// célula desenha a barra a partir daqui, dentro do próprio quadrado.
class MrTransferTask {
  final int cellIndex;
  final String label;
  final String peerId;

  final Rx<MrTransferPhase> phase = MrTransferPhase.preparando.obs;

  /// 0..1; -1 = ainda sem total conhecido (barra indeterminada).
  final RxDouble progress = (-1.0).obs;
  final RxString detail = ''.obs;
  final RxString error = ''.obs;

  bool _cancelRequested = false;
  final List<int> _jobIds = [];
  MrAuxSession? _aux;

  MrTransferTask({
    required this.cellIndex,
    required this.label,
    required this.peerId,
  });

  bool get running =>
      phase.value == MrTransferPhase.preparando ||
      phase.value == MrTransferPhase.baixando ||
      phase.value == MrTransferPhase.enviando;

  bool get cancelRequested => _cancelRequested;

  /// Cancela os trabalhos desta transferência na sessão auxiliar.
  /// O que já chegou no destino fica lá (arquivo parcial pode ficar;
  /// a interface avisa). Não fecha a sessão do quadrado.
  Future<void> cancel() async {
    if (!running) return;
    _cancelRequested = true;
    detail.value = 'Cancelando…';
    final aux = _aux;
    if (aux != null) {
      for (final id in List<int>.from(_jobIds)) {
        try {
          await aux.ffi.fileModel.jobController.cancelJob(id);
        } catch (_) {
          // Trabalho já terminou; o vigia fecha a tarefa.
        }
      }
    }
  }
}

/// Sessão auxiliar de transferência de arquivos de um cliente.
/// Nasce com o token de irmã da sessão do quadrado; se o host pedir
/// senha mesmo assim (token vencido, quadrado ainda sem autorização),
/// a folha mostra o campo de senha e chama [submitPassword].
class MrAuxSession {
  final String peerId;
  final String label;
  final FFI ffi;

  final RxBool needsPassword = false.obs;
  final RxBool wrongPassword = false.obs;
  final RxString waitText = ''.obs;
  final RxString error = ''.obs;
  bool closed = false;

  MrAuxSession._(this.peerId, this.label, this.ffi);

  FileModel get fileModel => ffi.fileModel;
  FileController get remote => fileModel.remoteController;

  bool get ready =>
      !closed &&
      ffi.ffiModel.pi.isSet.value &&
      (remote.directory.value.path.isNotEmpty || remote.homePath.isNotEmpty);

  bool get remoteIsWindows => remote.options.value.isWindows;

  String get remoteHome => remote.homePath;

  String get currentRemoteDir => remote.directory.value.path;

  List<Entry> get entries => remote.directory.value.entries;

  static MrAuxSession open({
    required String peerId,
    required String label,
    required String? connToken,
  }) {
    final ffi = FFI(Uuid().v4obj());
    final aux = MrAuxSession._(peerId, label, ffi);
    ffi.ffiModel.mrCellMsgBoxHandler = aux._handleMsgBox;
    ffi.ffiModel.updateEventListener(ffi.sessionId, peerId);
    ffi.start(peerId, isFileTransfer: true, connToken: connToken);
    return aux;
  }

  /// Erro/senha da sessão auxiliar ficam na folha/na tarefa, nunca em
  /// diálogo global por cima do quad (mesma regra da build 24).
  bool _handleMsgBox(Map<String, dynamic> evt) {
    final type = (evt['type'] ?? '').toString();
    final title = (evt['title'] ?? '').toString();
    final text = (evt['text'] ?? '').toString();
    if (type == 'input-password' || type == 're-input-password') {
      wrongPassword.value = type == 're-input-password';
      needsPassword.value = true;
      waitText.value = '';
      return true;
    }
    if (type == 'wait-remote-accept-nook') {
      waitText.value = 'Aguardando aceite no computador do cliente…';
      return true;
    }
    if (type == 'input-2fa') {
      error.value =
          'Este computador pede código de verificação. Abra a sessão '
          'principal dele, passe pelo código e tente transferir de novo.';
      return true;
    }
    if (text == 'Waiting for image...' || type == 'success') {
      return true;
    }
    if (type.contains('error') ||
        title == 'Connection Error' ||
        type == 'restarting' ||
        type == 'restarting-show') {
      // Senha errada volta como pedido de senha de novo; o resto é
      // erro final desta sessão auxiliar.
      if (text.contains('Wrong Password')) {
        wrongPassword.value = true;
        needsPassword.value = true;
        return true;
      }
      error.value = mrQuadTranslateError(text.isNotEmpty ? text : title);
      waitText.value = '';
      return true;
    }
    return true;
  }

  void submitPassword(String password) {
    if (password.isEmpty || closed) return;
    needsPassword.value = false;
    wrongPassword.value = false;
    waitText.value = 'Conectando…';
    ffi.login('', '', ffi.sessionId, password, true);
  }

  /// Espera a sessão auxiliar ficar pronta para navegar/transferir.
  /// Devolve false se pedir senha, der erro ou estourar o tempo — quem
  /// chamou lê [needsPassword]/[error] e mostra na folha.
  Future<bool> waitReady({
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (closed) return false;
      if (error.value.isNotEmpty) return false;
      if (needsPassword.value) return false;
      if (ready) {
        // Primeira navegação: garante a lista da pasta inicial.
        if (currentRemoteDir.isEmpty) {
          await openRemoteDir(remoteHome);
        }
        return error.value.isEmpty;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (error.value.isEmpty && !needsPassword.value) {
      error.value =
          'Demorou demais para abrir a transferência deste cliente. '
          'Confira se o computador dele está ligado e tente de novo.';
    }
    return false;
  }

  Future<bool> openRemoteDir(String path) async {
    if (closed) return false;
    try {
      return await remote.openDirectory(path);
    } catch (e) {
      error.value = mrQuadTranslateError(e.toString());
      return false;
    }
  }

  Future<bool> goHome() => openRemoteDir(remoteHome);

  Future<bool> goParent() async {
    final current = currentRemoteDir;
    if (current.isEmpty) return goHome();
    final parent = PathUtil.dirname(current, remoteIsWindows);
    if (parent == current) {
      // Raiz do Windows: '/' lista as unidades.
      if (remoteIsWindows && current != '/') return openRemoteDir('/');
      return true;
    }
    return openRemoteDir(parent);
  }

  Future<void> close() async {
    if (closed) return;
    closed = true;
    try {
      // NÃO chama fileModel.close(): ele grava local_dir/remote_dir e
      // apagaria a preferência do gerenciador de arquivos do técnico.
      await fileModel.evtLoop.close();
    } catch (_) {}
    try {
      ffi.dialogManager.dismissAll();
    } catch (_) {}
    try {
      await bind.sessionClose(sessionId: ffi.sessionId);
    } catch (_) {}
    try {
      await ffi.close(closeSession: false);
    } catch (_) {}
  }
}

/// Coordenador único da transferência entre quadrados. Uma instância
/// só, porque só existe um quad aberto por vez (celular ou PC). A
/// página do quad chama [closeAll] ao fechar: cancela o que estiver
/// andando, fecha as sessões auxiliares e apaga a pasta temporária.
class MrQuadTransferHub {
  MrQuadTransferHub._();
  static final MrQuadTransferHub instance = MrQuadTransferHub._();

  /// Quadrados vivos, por índice.
  final RxMap<int, MrQuadCellRef> cells = <int, MrQuadCellRef>{}.obs;

  /// Última tarefa de cada quadrado (barra dentro do quadrado).
  final RxMap<int, MrTransferTask> tasks = <int, MrTransferTask>{}.obs;

  /// O que foi copiado e está guardado neste aparelho.
  final Rxn<MrQuadClipboard> clipboard = Rxn<MrQuadClipboard>();

  // Build 48 (video dele 28/12: "botao direito copiar aqui,
  // esquerdo colar outro computador, transferencia automatica"):
  // copiar UMA pasta/arquivo pelo clique direito ARMA a colagem.
  // O proximo toque esquerdo em outra tela cola ali sozinho, sem
  // folha de destino. Copiar pelo menu (varios itens) nao arma:
  // colar automatico e so do item unico identificado na folha.
  bool _pasteArmed = false;
  bool get pasteArmed => _pasteArmed;
  bool get clipboardIsSingle => clipboard.value?.items.length == 1;
  void armPaste() => _pasteArmed = clipboardIsSingle;
  void disarmPaste() => _pasteArmed = false;

  final Map<String, MrAuxSession> _auxByPeer = {};

  void registerCell(MrQuadCellRef cell) {
    cells[cell.index] = cell;
  }

  void unregisterCell(int index) {
    final cell = cells.remove(index);
    tasks.remove(index);
    if (cell == null) return;
    final stillUsed =
        cells.values.any((c) => c.peerKey == cell.peerKey);
    if (!stillUsed) {
      final aux = _auxByPeer.remove(cell.peerKey);
      if (aux != null) unawaited(aux.close());
    }
  }

  /// Destinos possíveis a partir de um quadrado: os outros quadrados
  /// conectados, um por computador (dois monitores do mesmo cliente
  /// são o mesmo computador — enviar uma vez só, e a interface diz
  /// isso). Quem não conectou ainda não entra.
  List<MrQuadCellRef> destinationsFrom(int sourceIndex,
      {bool excludeSourcePeer = true, bool onePerPeer = true}) {
    final source = cells[sourceIndex];
    final seen = <String>{};
    final result = <MrQuadCellRef>[];
    final sorted = cells.values.toList()
      ..sort((a, b) => a.index.compareTo(b.index));
    for (final cell in sorted) {
      if (cell.index == sourceIndex) continue;
      if (excludeSourcePeer &&
          source != null &&
          cell.peerKey == source.peerKey) {
        continue;
      }
      // Build 48: destino explicito (arrastar/direito para um
      // quadrado) enxerga tambem o outro monitor do MESMO
      // computador; enviar para todos segue um por computador.
      if (onePerPeer && !seen.add(cell.peerKey)) continue;
      if (!cell.connected()) continue;
      result.add(cell);
    }
    return result;
  }

  String? _tokenFor(MrQuadCellRef cell) {
    final ffi = cell.ffi();
    if (ffi != null && !ffi.closed) {
      final token = bind.sessionGetConnToken(sessionId: ffi.sessionId);
      if (token != null && token.isNotEmpty) return token;
    }
    if (!gFFI.closed && gFFI.id.replaceAll(' ', '') == cell.peerKey) {
      final token = bind.sessionGetConnToken(sessionId: gFFI.sessionId);
      if (token != null && token.isNotEmpty) return token;
    }
    return MrSiblingTokens.forPeer(cell.peerId);
  }

  /// Sessão auxiliar deste cliente, reaproveitada enquanto o quad
  /// estiver aberto (abrir de novo a cada colagem custaria uma
  /// reconexão inteira pelo relay).
  MrAuxSession auxFor(MrQuadCellRef cell) {
    final existing = _auxByPeer[cell.peerKey];
    if (existing != null && !existing.closed && existing.error.value.isEmpty) {
      return existing;
    }
    if (existing != null) {
      _auxByPeer.remove(cell.peerKey);
      unawaited(existing.close());
    }
    final aux = MrAuxSession.open(
      peerId: cell.peerId,
      label: cell.label,
      connToken: _tokenFor(cell),
    );
    _auxByPeer[cell.peerKey] = aux;
    return aux;
  }

  Future<Directory> _newStagingDir(String peerId) async {
    final temp = await getTemporaryDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final dir = Directory(
        '${temp.path}${Platform.pathSeparator}mr-quad-transfer'
        '${Platform.pathSeparator}$stamp-${peerId.replaceAll(' ', '')}');
    await dir.create(recursive: true);
    return dir;
  }

  String _joinLocal(String dir, String name) =>
      '$dir${Platform.pathSeparator}$name';

  /// COPIAR DAQUI: baixa [entries] (arquivos/pastas escolhidos na
  /// folha de navegação) do cliente deste quadrado para a pasta
  /// temporária deste aparelho e guarda como "copiado do quad".
  /// A barra aparece dentro do quadrado de origem.
  Future<bool> copyFromCell(
    MrQuadCellRef cell,
    MrAuxSession aux,
    List<Entry> entries,
  ) async {
    if (entries.isEmpty) return false;
    final task = MrTransferTask(
      cellIndex: cell.index,
      label: cell.label,
      peerId: cell.peerId,
    ).._aux = aux;
    tasks[cell.index] = task;
    task.phase.value = MrTransferPhase.baixando;
    task.detail.value = 'Baixando para este aparelho…';
    try {
      final staging = await _newStagingDir(cell.peerId);
      final items = SelectedItems(isLocal: false);
      for (final entry in entries) {
        items.add(entry);
      }
      final otherSide = DirectoryData(
        FileDirectory()..path = staging.path,
        DirectoryOptions(
          home: staging.path,
          isWindows: Platform.isWindows,
          showHidden: true,
        ),
      );
      final before = _jobIdsOf(aux);
      // remoteController.sendFiles = cliente -> este aparelho
      // (isRemote: true no bind.sessionSendFiles de file_model.dart).
      await aux.remote.sendFiles(items, otherSide);
      final ok = await _watchJobs(aux, task, before,
          verb: 'Baixando para este aparelho');
      if (!ok) {
        await _deleteDirQuiet(staging.path);
        return false;
      }
      final staged = <MrStagedItem>[];
      for (final entry in entries) {
        final localPath = _joinLocal(staging.path, entry.name);
        if (entry.isDirectory) {
          // Pasta vazia pode não ter sido criada pelo trabalho de
          // baixar; criar aqui mantém a pasta no destino.
          final dir = Directory(localPath);
          if (!await dir.exists()) await dir.create(recursive: true);
          staged.add(MrStagedItem(
            name: entry.name,
            localPath: localPath,
            isDir: true,
            size: await _dirSize(dir),
          ));
        } else {
          final file = File(localPath);
          if (!await file.exists()) {
            task.phase.value = MrTransferPhase.erro;
            task.error.value =
                'O arquivo "${entry.name}" não chegou neste aparelho. '
                'Tente copiar de novo.';
            await _deleteDirQuiet(staging.path);
            return false;
          }
          staged.add(MrStagedItem(
            name: entry.name,
            localPath: localPath,
            isDir: false,
            size: await file.length(),
          ));
        }
      }
      final previous = clipboard.value;
      clipboard.value = MrQuadClipboard(
        sourceLabel: cell.label,
        sourceIndex: cell.index,
        sourcePeerId: cell.peerId,
        items: staged,
        stagingDir: staging.path,
        fromLocalDevice: false,
        copiedAt: DateTime.now(),
      );
      if (previous != null && !previous.fromLocalDevice) {
        await _deleteDirQuiet(previous.stagingDir);
      }
      task.phase.value = MrTransferPhase.concluido;
      task.progress.value = 1;
      task.detail.value =
          'Copiado para este aparelho. Agora cole em outro quadrado '
          'ou envie para todos.';
      return true;
    } catch (e) {
      task.phase.value = MrTransferPhase.erro;
      task.error.value = mrQuadTranslateError(e.toString());
      return false;
    }
  }

  /// Origem = arquivos deste aparelho (PC do técnico: arrastados do
  /// Explorador ou escolhidos no seletor). Nada é copiado nem
  /// apagado; o envio lê direto dos caminhos originais.
  Future<bool> setClipboardFromLocalPaths(List<String> paths) async {
    final items = <MrStagedItem>[];
    for (final path in paths) {
      final type = await FileSystemEntity.type(path);
      if (type == FileSystemEntityType.notFound) continue;
      final name = path
          .split(RegExp(r'[/\\]'))
          .where((part) => part.isNotEmpty)
          .last;
      if (type == FileSystemEntityType.directory) {
        items.add(MrStagedItem(
          name: name,
          localPath: path,
          isDir: true,
          size: await _dirSize(Directory(path)),
        ));
      } else {
        items.add(MrStagedItem(
          name: name,
          localPath: path,
          isDir: false,
          size: await File(path).length(),
        ));
      }
    }
    if (items.isEmpty) return false;
    final previous = clipboard.value;
    clipboard.value = MrQuadClipboard(
      sourceLabel: 'deste aparelho',
      sourceIndex: -1,
      sourcePeerId: '',
      items: items,
      stagingDir: '',
      fromLocalDevice: true,
      copiedAt: DateTime.now(),
    );
    if (previous != null && !previous.fromLocalDevice) {
      await _deleteDirQuiet(previous.stagingDir);
    }
    return true;
  }

  /// COLAR / ENVIAR PARA TODOS: envia o copiado para cada destino,
  /// em paralelo, um trabalho por quadrado de destino (barra e erro
  /// dentro de cada quadrado). [destDirs] escolhe a pasta de cada
  /// destino; sem escolha, vai para a pasta inicial daquele cliente.
  /// [overwrite] responde adiantado ao conflito "já existe": true
  /// substitui, false pula o arquivo que já existe.
  ///
  /// Quem chama deve ter aberto a sessão auxiliar de cada destino
  /// antes (folha), para senha ser pedida na tela e não no meio do
  /// envio. Se mesmo assim faltar senha, aquele destino falha com o
  /// aviso em pt-BR e os outros continuam.
  Future<Map<int, bool>> sendClipboardToCells(
    List<MrQuadCellRef> destinations, {
    Map<int, String> destDirs = const {},
    bool overwrite = false,
    // MR build 29 (PC): arrastar/automatico cai na pasta fixa da
    // Area de Trabalho do destino, criada sozinha, com aviso ao
    // terminar. Pasta escolhida na mao (destDirs) continua valendo.
    bool toDesktopFolder = false,
  }) async {
    final clip = clipboard.value;
    if (clip == null || destinations.isEmpty) return {};
    final seen = <String>{};
    final unique = <MrQuadCellRef>[];
    for (final cell in destinations) {
      if (seen.add(cell.peerKey)) unique.add(cell);
    }
    final results = await Future.wait(unique.map((cell) async {
      final ok = await _sendToCell(
        cell,
        clip,
        destDir: destDirs[cell.index],
        overwrite: overwrite,
        toDesktopFolder: toDesktopFolder,
      );
      return MapEntry(cell.index, ok);
    }));
    return Map.fromEntries(results);
  }

  Future<bool> _sendToCell(
    MrQuadCellRef cell,
    MrQuadClipboard clip, {
    String? destDir,
    required bool overwrite,
    bool toDesktopFolder = false,
  }) async {
    final task = MrTransferTask(
      cellIndex: cell.index,
      label: cell.label,
      peerId: cell.peerId,
    );
    tasks[cell.index] = task;
    try {
      final aux = auxFor(cell);
      task._aux = aux;
      task.detail.value = 'Abrindo a transferência deste cliente…';
      final ready = await aux.waitReady();
      if (!ready) {
        task.phase.value = MrTransferPhase.erro;
        task.error.value = aux.needsPassword.value
            ? 'Este cliente pediu senha para transferir. Toque em '
                '"Colar aqui" neste quadrado e digite a senha dele.'
            : (aux.error.value.isNotEmpty
                ? aux.error.value
                : 'Não abriu a transferência deste cliente.');
        return false;
      }
      final desktopFolder = toDesktopFolder &&
          (destDir == null || destDir.isEmpty) &&
          aux.remoteHome.isNotEmpty;
      final targetDir = (destDir != null && destDir.isNotEmpty)
          ? destDir
          : desktopFolder
              ? PathUtil.join(
                  PathUtil.join(aux.remoteHome, 'Desktop', aux.remoteIsWindows),
                  FileController.mrReceivedFolderName,
                  aux.remoteIsWindows)
              : aux.remoteHome;
      if (targetDir.isEmpty) {
        task.phase.value = MrTransferPhase.erro;
        task.error.value =
            'Não achei a pasta inicial deste cliente para colar.';
        return false;
      }
      if (desktopFolder) {
        // Pasta criada no destino antes de mandar; a escrita do
        // nucleo tambem cria as pastas-pai.
        await aux.remote.createDirWithRemote(targetDir, true);
      }
      task.phase.value = MrTransferPhase.enviando;
      task.detail.value = desktopFolder
          ? 'Enviando para a Área de Trabalho de ${cell.label}…'
          : 'Enviando para ${cell.label}…';
      final items = SelectedItems(isLocal: true);
      for (final item in clip.items) {
        items.add(Entry()
          ..name = item.name
          ..path = item.localPath
          ..size = item.isDir ? 0 : item.size
          // Entry: entryType < 3 é pasta, 3 é unidade, > 3 é arquivo
          // (file_model.dart). 0 = pasta, 4 = arquivo.
          ..entryType = item.isDir ? 0 : 4);
      }
      final otherSide = DirectoryData(
        FileDirectory()..path = targetDir,
        DirectoryOptions(
          home: aux.remoteHome,
          isWindows: aux.remoteIsWindows,
          showHidden: true,
        ),
      );
      final before = _jobIdsOf(aux);
      // localController.sendFiles = este aparelho -> cliente
      // (isRemote: false no bind.sessionSendFiles de file_model.dart).
      await aux.fileModel.localController.sendFiles(items, otherSide);
      // Resposta adiantada ao "já existe", do jeito que o técnico
      // escolheu na folha — sem diálogo global no meio do quad. Se o
      // evento de conflito chegar antes desta linha, o diálogo
      // padrão do gerenciador aparece como reserva.
      for (final id in _jobIdsOf(aux).difference(before)) {
        aux.fileModel.jobController
            .rememberTransferConflictBatch(id, overwrite ? true : null);
      }
      aux.fileModel.evtLoop.setOverrideConfirm(overwrite ? true : null);
      aux.fileModel.evtLoop.setSkip(!overwrite);
      final ok = await _watchJobs(aux, task, before,
          verb: 'Enviando para ${cell.label}');
      if (ok) {
        task.phase.value = MrTransferPhase.concluido;
        task.progress.value = 1;
        // MR build 29: aviso ao terminar dizendo onde esta.
        task.detail.value = desktopFolder
            ? 'Transferência terminou. Está na Área de Trabalho de '
                '${cell.label}, na pasta '
                '"${FileController.mrReceivedFolderName}".'
            : 'Chegou em ${cell.label} (${clip.summary}).';
      }
      return ok;
    } catch (e) {
      task.phase.value = MrTransferPhase.erro;
      task.error.value = mrQuadTranslateError(e.toString());
      return false;
    }
  }

  Set<int> _jobIdsOf(MrAuxSession aux) =>
      aux.fileModel.jobController.jobTable.map((job) => job.id).toSet();

  /// Vigia os trabalhos criados depois de [before] na sessão
  /// auxiliar e alimenta a barra do quadrado. Termina quando todos
  /// concluem, algum falha ou o técnico cancela.
  Future<bool> _watchJobs(
    MrAuxSession aux,
    MrTransferTask task,
    Set<int> before, {
    required String verb,
  }) async {
    // sendFiles cria os trabalhos de forma síncrona antes de
    // devolver; um respiro cobre o registro assíncrono das pastas
    // vazias.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final ids = _jobIdsOf(aux).difference(before).toList();
    task._jobIds.addAll(ids);
    if (ids.isEmpty) {
      task.phase.value = MrTransferPhase.erro;
      task.error.value =
          'A transferência não começou neste cliente. Tente de novo.';
      return false;
    }
    while (true) {
      if (task.cancelRequested) {
        for (final id in ids) {
          try {
            await aux.fileModel.jobController.cancelJob(id);
          } catch (_) {}
        }
        task.phase.value = MrTransferPhase.cancelado;
        task.detail.value =
            'Cancelado. O que já tinha chegado ficou no destino.';
        return false;
      }
      if (aux.closed || aux.ffi.closed) {
        task.phase.value = MrTransferPhase.erro;
        task.error.value =
            'A conexão de transferência deste cliente caiu no meio. '
            'Tente de novo.';
        return false;
      }
      var finished = 0;
      var total = 0;
      var doneCount = 0;
      var speed = 0.0;
      String? firstError;
      for (final id in ids) {
        final index = aux.fileModel.jobController.getJob(id);
        if (index < 0) {
          doneCount++;
          continue;
        }
        final job = aux.fileModel.jobController.jobTable[index];
        finished += job.finishedSize;
        total += job.totalSize;
        speed += job.speed;
        if (job.state == JobState.done) {
          doneCount++;
          finished = total > finished ? finished : total;
        } else if (job.state == JobState.error) {
          doneCount++;
          firstError ??= job.err;
        }
      }
      if (total > 0) {
        task.progress.value = (finished / total).clamp(0.0, 1.0);
        task.detail.value = '$verb: ${mrQuadReadableSize(finished)} de '
            '${mrQuadReadableSize(total)}'
            '${speed > 0 ? ' · ${mrQuadReadableSize(speed.round())}/s' : ''}';
      } else {
        task.progress.value = -1;
        task.detail.value = '$verb…';
      }
      if (doneCount >= ids.length) {
        if (firstError != null && firstError != 'skipped') {
          if (firstError == 'cancel') {
            task.phase.value = MrTransferPhase.cancelado;
            task.detail.value =
                'Cancelado. O que já tinha chegado ficou no destino.';
          } else {
            task.phase.value = MrTransferPhase.erro;
            task.error.value = mrQuadTranslateError(firstError);
          }
          return false;
        }
        return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
  }

  Future<int> _dirSize(Directory dir) async {
    var total = 0;
    try {
      await for (final entity
          in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          try {
            total += await entity.length();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return total;
  }

  Future<void> _deleteDirQuiet(String path) async {
    if (path.isEmpty) return;
    try {
      final dir = Directory(path);
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {
      // Pasta temporária: o sistema limpa depois se ficar algo.
    }
  }


  /// Pasta fixa deste computador: Area de Trabalho +
  /// [FileController.mrReceivedFolderName]. Vazia se nao achar a
  /// pasta do usuario (nunca inventa caminho).
  String localDesktopReceivedDir() {
    // Mesma Area de Trabalho real da tela local (OneDrive
    // incluido): recebido cai onde ele ve, nao numa Desktop
    // escondida.
    final desktop = mrLocalDesktopRoot();
    if (desktop.isEmpty) return '';
    return _joinLocal(desktop, FileController.mrReceivedFolderName);
  }

  /// MR build 29 (PC): o copiado (baixado de um quadrado remoto)
  /// cai NESTE computador, na pasta da Area de Trabalho, com
  /// barrinha no quadrado local e aviso ao terminar. Nome que ja
  /// existe ganha " (2)", " (3)"... nunca sobrescreve calado.
  Future<bool> deliverClipboardToLocalDesktop(int localCellIndex) async {
    final clip = clipboard.value;
    if (clip == null) return false;
    final task = MrTransferTask(
      cellIndex: localCellIndex,
      label: 'Este computador',
      peerId: '',
    );
    tasks[localCellIndex] = task;
    final destDir = localDesktopReceivedDir();
    if (destDir.isEmpty) {
      task.phase.value = MrTransferPhase.erro;
      task.error.value =
          'Não achei a Área de Trabalho deste computador.';
      return false;
    }
    task.phase.value = MrTransferPhase.enviando;
    task.detail.value =
        'Guardando na Área de Trabalho deste computador…';
    try {
      await Directory(destDir).create(recursive: true);
      final total = clip.totalSize;
      var copied = 0;
      void onBytes(int n) {
        copied += n;
        if (total > 0) {
          task.progress.value = (copied / total).clamp(0.0, 1.0);
          task.detail.value =
              'Guardando na Área de Trabalho deste computador: '
              '${mrQuadReadableSize(copied)} de '
              '${mrQuadReadableSize(total)}';
        }
      }

      for (final item in clip.items) {
        if (task.cancelRequested) {
          task.phase.value = MrTransferPhase.cancelado;
          task.detail.value =
              'Cancelado. O que já tinha chegado ficou na pasta.';
          return false;
        }
        final dest = await _freeLocalPath(_joinLocal(destDir, item.name),
            isDir: item.isDir);
        final ok = item.isDir
            ? await _copyLocalDir(item.localPath, dest, task, onBytes)
            : await _copyLocalFile(item.localPath, dest, task, onBytes);
        if (!ok) {
          if (task.cancelRequested) {
            task.phase.value = MrTransferPhase.cancelado;
            task.detail.value =
                'Cancelado. O que já tinha chegado ficou na pasta.';
          }
          return false;
        }
      }
      task.phase.value = MrTransferPhase.concluido;
      task.progress.value = 1;
      task.detail.value =
          'Transferência terminou. Está na Área de Trabalho deste '
          'computador, na pasta '
          '"${FileController.mrReceivedFolderName}".';
      return true;
    } catch (e) {
      task.phase.value = MrTransferPhase.erro;
      task.error.value = mrQuadTranslateError(e.toString());
      return false;
    }
  }

  Future<String> _freeLocalPath(String path,
      {required bool isDir}) async {
    if (await FileSystemEntity.type(path) ==
        FileSystemEntityType.notFound) {
      return path;
    }
    final sep = path.lastIndexOf(Platform.pathSeparator);
    final dir = sep >= 0 ? path.substring(0, sep) : '';
    final name = sep >= 0 ? path.substring(sep + 1) : path;
    var stem = name;
    var ext = '';
    if (!isDir) {
      final dot = name.lastIndexOf('.');
      if (dot > 0) {
        stem = name.substring(0, dot);
        ext = name.substring(dot);
      }
    }
    for (var n = 2; n < 1000; n++) {
      final candidate = _joinLocal(dir, '$stem ($n)$ext');
      if (await FileSystemEntity.type(candidate) ==
          FileSystemEntityType.notFound) {
        return candidate;
      }
    }
    return path;
  }

  Future<bool> _copyLocalFile(String from, String to,
      MrTransferTask task, void Function(int) onBytes) async {
    final source = File(from);
    if (!await source.exists()) {
      task.phase.value = MrTransferPhase.erro;
      task.error.value = 'O arquivo copiado sumiu deste aparelho. '
          'Copie de novo do quadrado de origem.';
      return false;
    }
    final sink = File(to).openWrite();
    try {
      await for (final chunk in source.openRead()) {
        if (task.cancelRequested) {
          await sink.close();
          return false;
        }
        sink.add(chunk);
        onBytes(chunk.length);
      }
      await sink.flush();
      await sink.close();
      return true;
    } catch (_) {
      try {
        await sink.close();
      } catch (_) {}
      rethrow;
    }
  }

  Future<bool> _copyLocalDir(String from, String to,
      MrTransferTask task, void Function(int) onBytes) async {
    final source = Directory(from);
    await Directory(to).create(recursive: true);
    if (!await source.exists()) return true;
    await for (final entity
        in source.list(recursive: false, followLinks: false)) {
      if (task.cancelRequested) return false;
      final name = entity.path
          .split(Platform.pathSeparator)
          .where((part) => part.isNotEmpty)
          .last;
      final dest = _joinLocal(to, name);
      final ok = entity is Directory
          ? await _copyLocalDir(entity.path, dest, task, onBytes)
          : await _copyLocalFile(entity.path, dest, task, onBytes);
      if (!ok) return false;
    }
    return true;
  }

  /// Limpa o copiado (e apaga a pasta temporária, se veio de cliente).
  Future<void> clearClipboard() async {
    final clip = clipboard.value;
    clipboard.value = null;
    _pasteArmed = false;
    if (clip != null && !clip.fromLocalDevice) {
      await _deleteDirQuiet(clip.stagingDir);
    }
  }

  /// Fechar o quad: cancela envios, fecha sessões auxiliares e apaga
  /// o temporário. Idempotente (página e células desmontam em ordem
  /// imprevisível).
  Future<void> closeAll() async {
    for (final task in tasks.values.toList()) {
      if (task.running) await task.cancel();
    }
    final auxes = _auxByPeer.values.toList();
    _auxByPeer.clear();
    for (final aux in auxes) {
      await aux.close();
    }
    await clearClipboard();
    tasks.clear();
    cells.clear();
  }
}
