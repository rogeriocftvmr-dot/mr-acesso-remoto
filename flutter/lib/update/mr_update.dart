// MR Acesso Remoto — atualização automática total (build 21).
//
// Regra: modificação nova entra sozinha. Com o programa aberto, ele
// confere updates/version.json a cada 1 minuto (e ao abrir). Achou
// build maior que a desta instalação: baixa sozinho e abre a
// instalação sem perguntar nada. No Android o toque final de
// confirmar é do sistema. Se houver sessão remota ativa, baixa mas só
// abre o instalador quando a última sessão fechar — nunca derruba o
// técnico no meio do atendimento. Sem rede ou com o version.json
// quebrado: silêncio, tenta de novo no minuto seguinte.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../common.dart';
import '../models/platform_model.dart';
import '../models/state_model.dart';
import 'mr_build_info.dart';

/// Endereço da verdade da versão: arquivo no repo público, lido sem login.
const String kMrVersionJsonUrl =
    'https://raw.githubusercontent.com/rogeriocftvmr-dot/mr-acesso-remoto/master/updates/version.json';

class MrUpdateInfo {
  final int build;
  final String versionName;
  final String downloadUrl;
  final int size;

  const MrUpdateInfo({
    required this.build,
    required this.versionName,
    required this.downloadUrl,
    required this.size,
  });

  factory MrUpdateInfo.fromJson(Map<String, dynamic> json) {
    return MrUpdateInfo(
      build: (json['build'] as num).toInt(),
      versionName: (json['versionName'] ?? json['version'] ?? '') as String,
      downloadUrl: (json['apkUrl'] ?? json['msiUrl'] ?? '') as String,
      size: (json['size'] as num?)?.toInt() ?? 0,
    );
  }
}

class MrUpdateService {
  MrUpdateService._();

  /// Última atualização encontrada (null = nenhuma). O cartão na tela
  /// inicial do celular lê daqui.
  static final ValueNotifier<MrUpdateInfo?> latestUpdate =
      ValueNotifier<MrUpdateInfo?>(null);

  /// Progresso do download automático (0.0 a 1.0).
  static final ValueNotifier<double> downloadProgress =
      ValueNotifier<double>(0);

  static Timer? _timer;
  static int _activeSessions = 0;
  static int _downloadingBuild = 0;
  static int _downloadedBuild = 0;
  static String? _downloadedPath;
  static int _installerOpenedBuild = 0;
  static int _toastShownBuild = 0;
  static bool _checking = false;

  /// Chamado na abertura (main.dart). Confere já e depois a cada
  /// 1 minuto, enquanto o programa estiver aberto. Não trava a
  /// abertura: roda em segundo plano e qualquer falha é silêncio.
  static void checkOnStartup() {
    if (!Platform.isAndroid && !Platform.isWindows) return;
    if (_timer != null) return;
    unawaited(_checkOnce());
    _timer = Timer.periodic(const Duration(minutes: 1), (_) {
      unawaited(_checkOnce());
    });
  }

  static Future<void> _checkOnce() async {
    if (_checking) return;
    _checking = true;
    try {
      final info = await _fetchLatest();
      if (info == null) return;
      if (info.build <= MrBuildInfo.currentBuild) return;
      if (info.downloadUrl.isEmpty) return;
      // Acende o cartão na tela inicial do celular.
      stateGlobal.updateUrl.value = info.downloadUrl;
      latestUpdate.value = info;
      await _maybeAutoInstall(info);
    } catch (_) {
      // Sem rede ou version.json quebrado: tenta no minuto seguinte.
    } finally {
      _checking = false;
    }
  }

  static Future<MrUpdateInfo?> _fetchLatest() async {
    // Anti-cache: sem isto o CDN do GitHub pode segurar o
    // version.json velho por até 5 minutos e a build nova demora a
    // aparecer, mesmo conferindo a cada 1 minuto.
    final url = Uri.parse(kMrVersionJsonUrl).replace(queryParameters: {
      't': '${DateTime.now().millisecondsSinceEpoch ~/ 60000}',
    });
    final res = await http.get(url, headers: {
      'Cache-Control': 'no-cache',
    }).timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) return null;
    final data = jsonDecode(res.body);
    if (data is! Map<String, dynamic>) return null;
    final section =
        Platform.isAndroid ? data['android'] : data['windows'];
    if (section is! Map<String, dynamic>) return null;
    return MrUpdateInfo.fromJson(section);
  }

  /// A sessão única, a grade DVR e a sessão do PC avisam aqui quando
  /// abrem e fecham. Com sessão ativa a atualização baixa, mas o
  /// instalador só abre quando a última fechar.
  static void sessionStarted() {
    _activeSessions++;
  }

  static void sessionEnded() {
    if (_activeSessions > 0) _activeSessions--;
    if (_activeSessions == 0) {
      final info = latestUpdate.value;
      if (info != null) unawaited(_maybeAutoInstall(info));
    }
  }

  static bool get _hasActiveSession => _activeSessions > 0;

  /// Baixa (se ainda não baixou esta build) e abre o instalador,
  /// sozinho, quando não houver sessão ativa.
  static Future<void> _maybeAutoInstall(MrUpdateInfo info) async {
    if (_installerOpenedBuild == info.build) return;
    final path = await _ensureDownloaded(info);
    if (path == null) return; // falhou: tenta no minuto seguinte
    if (_hasActiveSession) {
      // Avisa uma vez por build, não a cada minuto da sessão.
      if (_toastShownBuild != info.build) {
        _toastShownBuild = info.build;
        showToast(
            'Atualização baixada. Ela instala sozinha ao fechar a sessão.');
      }
      return;
    }
    await _openInstaller(info, path);
  }

  /// Devolve o caminho do instalador já baixado, baixando se preciso.
  /// O cache tem o número da build no nome: a mesma build nunca baixa
  /// duas vezes, nem depois de fechar e abrir o programa.
  static Future<String?> _ensureDownloaded(MrUpdateInfo info) async {
    if (_downloadedBuild == info.build && _downloadedPath != null) {
      return _downloadedPath;
    }
    if (_downloadingBuild == info.build) return null;
    final ext = Platform.isAndroid ? 'apk' : 'msi';
    final dir = Platform.isAndroid
        ? await getTemporaryDirectory()
        : Directory.systemTemp;
    final path = '${dir.path}/mr-update-build${info.build}.$ext';
    final file = File(path);
    if (info.size > 0 &&
        await file.exists() &&
        await file.length() == info.size) {
      _downloadedBuild = info.build;
      _downloadedPath = path;
      return path;
    }
    _downloadingBuild = info.build;
    downloadProgress.value = 0;
    showToast('Baixando atualização do MR Acesso Remoto…');
    final downloaded = await _downloadFile(
        info.downloadUrl, path, downloadProgress,
        expectedSize: info.size);
    _downloadingBuild = 0;
    if (downloaded == null) return null;
    _downloadedBuild = info.build;
    _downloadedPath = downloaded;
    return downloaded;
  }

  static Future<void> _openInstaller(MrUpdateInfo info, String path) async {
    // Marca antes de abrir: se a pessoa cancelar no Android, não
    // reabre a cada minuto. Tenta de novo na próxima abertura do
    // programa ou pelo cartão na tela inicial.
    _installerOpenedBuild = info.build;
    if (Platform.isAndroid) {
      final ok = await gFFI.invokeMethod('install_apk', path);
      if (ok != true) {
        final context = globalKey.currentContext;
        if (context != null && context.mounted) {
          await _showMessage(context,
              'Para atualizar sozinho, permita "Instalar apps desconhecidos" para o MR Acesso Remoto nas Configurações do celular. Depois toque no cartão de atualização na tela inicial.');
        }
      }
    } else if (Platform.isWindows) {
      // O instalador assume daqui: mostra o progresso e pede a
      // permissão do Windows (UAC). O programa fecha para não travar
      // os arquivos. O ID do PC vive fora do instalador e não muda.
      await Process.start('msiexec', ['/i', path, '/passive']);
      await Future.delayed(const Duration(seconds: 2));
      exit(0);
    }
  }

  /// Baixa um arquivo com progresso (0.0 a 1.0). Devolve o caminho do
  /// arquivo, ou null se falhar.
  static Future<String?> _downloadFile(
    String url,
    String savePath,
    ValueNotifier<double> progress, {
    int expectedSize = 0,
  }) async {
    try {
      final request = await HttpClient().getUrl(Uri.parse(url));
      final response = await request.close();
      if (response.statusCode != 200) return null;
      final total = response.contentLength;
      var received = 0;
      final file = File(savePath);
      final sink = file.openWrite();
      await for (final chunk in response) {
        received += chunk.length;
        sink.add(chunk);
        if (total > 0) progress.value = received / total;
      }
      await sink.close();
      // Download cortado no meio não vira instalador: confere o
      // tamanho anunciado, apaga o pedaço e tenta no minuto seguinte
      // (antes o arquivo incompleto era aceito e o instalador
      // falhava sem nova tentativa automática).
      if (expectedSize > 0 && received != expectedSize) {
        try {
          await file.delete();
        } catch (_) {}
        return null;
      }
      return file.path;
    } catch (_) {
      return null;
    }
  }

  /// Mostra o diálogo de progresso do download. Devolve uma função que
  /// fecha o diálogo.
  static void Function() _showProgressDialog(
      BuildContext context, ValueNotifier<double> progress) {
    var closed = false;
    unawaited(showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => ValueListenableBuilder<double>(
        valueListenable: progress,
        builder: (context, value, _) => AlertDialog(
          title: const Text('Baixando atualização'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LinearProgressIndicator(value: value > 0 ? value : null),
              const SizedBox(height: 12),
              Text(value > 0
                  ? 'Baixado ${(value * 100).toStringAsFixed(0)}%'
                  : 'Conectando...'),
            ],
          ),
        ),
      ),
    ).then((_) {
      closed = true;
    }));
    return () {
      if (!closed && context.mounted) Navigator.of(context).pop();
    };
  }

  static Future<void> _showMessage(BuildContext context, String text) async {
    await showDialog(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  /// Toque manual no cartão da tela inicial: força agora (reusa o
  /// cache). Com sessão ativa não força — avisa e instala ao fechar.
  static Future<void> startAndroidUpdate(
      BuildContext context, MrUpdateInfo info) async {
    if (_hasActiveSession) {
      showToast(
          'Atualização baixada. Ela instala sozinha ao fechar a sessão.');
      unawaited(_ensureDownloaded(info));
      return;
    }
    _installerOpenedBuild = 0;
    final closeProgress = _showProgressDialog(context, downloadProgress);
    final path = await _ensureDownloaded(info);
    closeProgress();
    if (path == null) {
      if (context.mounted) {
        await _showMessage(context,
            'Não consegui baixar a atualização. Confira a internet e tente de novo pelo cartão na tela inicial.');
      }
      return;
    }
    await _openInstaller(info, path);
  }

  /// Toque manual no Windows (mesma regra: sem sessão ativa).
  static Future<void> startWindowsUpdate(
      BuildContext context, MrUpdateInfo info) async {
    if (_hasActiveSession) {
      showToast(
          'Atualização baixada. Ela instala sozinha ao fechar a sessão.');
      unawaited(_ensureDownloaded(info));
      return;
    }
    _installerOpenedBuild = 0;
    final closeProgress = _showProgressDialog(context, downloadProgress);
    final path = await _ensureDownloaded(info);
    closeProgress();
    if (path == null) {
      if (context.mounted) {
        await _showMessage(context,
            'Não consegui baixar a atualização. Confira a internet e tente de novo na próxima abertura.');
      }
      return;
    }
    await _openInstaller(info, path);
  }
}
