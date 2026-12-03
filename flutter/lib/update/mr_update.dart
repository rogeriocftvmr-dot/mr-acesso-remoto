// MR Acesso Remoto — atualização dentro do app (build 17 Android / 11 Windows).
//
// Na abertura, o app lê updates/version.json no repo público e compara o
// número da build com o número desta instalação (mr_build_info.dart).
// Se houver build nova: mostra o diálogo "Atualizar agora / Depois" e
// acende o cartão na tela inicial do celular (slot _buildUpdateUI).
// Sem rede, sem versão nova ou com o version.json quebrado: o app abre
// normal, sem erro e sem aviso. Nada é baixado escondido: o download só
// começa quando o técnico toca "Atualizar agora".
//
// Só Android e Windows. O arquivo usa dart:io — os workflows de build
// desta entrega só compilam essas duas plataformas (ver RISCOS.md).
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

/// Chave guardada com o número da build que o técnico dispensou ("Depois").
/// O diálogo só volta a aparecer quando sair uma build maior que essa.
const String kMrUpdateDismissedBuildKey = 'mr-update-dismissed-build';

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

  /// Última atualização encontrada (null = nenhuma). O diálogo da abertura
  /// e o cartão da tela inicial leem daqui.
  static final ValueNotifier<MrUpdateInfo?> latestUpdate =
      ValueNotifier<MrUpdateInfo?>(null);

  /// O diálogo já foi mostrado nesta abertura (não insiste na mesma sessão).
  static bool dialogShownThisSession = false;

  /// Chamado na abertura (main.dart, runMainApp/runMobileApp). Não trava a
  /// abertura: roda em segundo plano e qualquer falha é silêncio.
  static void checkOnStartup() {
    if (!Platform.isAndroid && !Platform.isWindows) return;
    _fetchLatest().then((info) {
      if (info == null) return;
      if (info.build <= MrBuildInfo.currentBuild) return;
      if (info.downloadUrl.isEmpty) return;
      // Acende o cartão na tela inicial do celular.
      stateGlobal.updateUrl.value = info.downloadUrl;
      latestUpdate.value = info;
    }).catchError((_) {
      // Sem rede ou version.json quebrado: abre normal, sem aviso.
    });
  }

  static Future<MrUpdateInfo?> _fetchLatest() async {
    final res = await http
        .get(Uri.parse(kMrVersionJsonUrl))
        .timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) return null;
    final data = jsonDecode(res.body);
    if (data is! Map<String, dynamic>) return null;
    final section =
        Platform.isAndroid ? data['android'] : data['windows'];
    if (section is! Map<String, dynamic>) return null;
    return MrUpdateInfo.fromJson(section);
  }

  /// "Depois" já foi tocado para esta build? (só vale para o diálogo; o
  /// cartão na tela inicial continua aparecendo).
  static bool dismissedForBuild(int build) {
    final dismissed = bind.mainGetOptionSync(key: kMrUpdateDismissedBuildKey);
    return dismissed == build.toString();
  }

  /// Diálogo da abertura: "Atualizar agora" ou "Depois".
  static Future<void> showUpdateDialog(
      BuildContext context, MrUpdateInfo info) async {
    final sizeText = info.size > 0
        ? ' (${(info.size / 1024 / 1024).toStringAsFixed(0)} MB)'
        : '';
    final update = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (context) => AlertDialog(
        title: const Text('Atualização disponível'),
        content: Text(
            'A versão nova do MR Acesso Remoto já está pronta$sizeText. Quer atualizar agora?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Depois'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: MyTheme.accent),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Atualizar agora',
                style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (update != true) {
      await bind.mainSetOption(
          key: kMrUpdateDismissedBuildKey, value: info.build.toString());
      return;
    }
    if (Platform.isAndroid) {
      await startAndroidUpdate(context, info);
    } else if (Platform.isWindows) {
      await startWindowsUpdate(context, info);
    }
  }

  /// Baixa um arquivo com progresso (0.0 a 1.0). Devolve o caminho do
  /// arquivo, ou null se falhar.
  static Future<String?> _downloadFile(
    String url,
    String savePath,
    ValueNotifier<double> progress,
  ) async {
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

  /// Android: baixa o APK com progresso e abre o instalador do sistema.
  /// Na primeira vez o Android pede para permitir "instalar apps
  /// desconhecidos" — o usuário permite uma vez só.
  static Future<void> startAndroidUpdate(
      BuildContext context, MrUpdateInfo info) async {
    final progress = ValueNotifier<double>(0);
    final closeProgress = _showProgressDialog(context, progress);
    final dir = await getTemporaryDirectory();
    final path = await _downloadFile(
        info.downloadUrl, '${dir.path}/mr-acesso-remoto-update.apk', progress);
    closeProgress();
    if (path == null) {
      if (context.mounted) {
        await _showMessage(context,
            'Não consegui baixar a atualização. Confira a internet e tente de novo pelo cartão na tela inicial.');
      }
      return;
    }
    final ok = await gFFI.invokeMethod('install_apk', path);
    if (ok != true && context.mounted) {
      await _showMessage(context,
          'Para instalar, permita "Instalar apps desconhecidos" para o MR Acesso Remoto nas Configurações do celular e toque em "Atualizar agora" de novo.');
    }
  }

  /// Windows: baixa o MSI e roda o instalador por cima (sem desinstalar).
  /// O ID do PC vive em %APPDATA%\RustDesk e o instalador não mexe nele.
  /// O app fecha sozinho para o instalador trocar os arquivos em uso.
  static Future<void> startWindowsUpdate(
      BuildContext context, MrUpdateInfo info) async {
    final progress = ValueNotifier<double>(0);
    final closeProgress = _showProgressDialog(context, progress);
    final path = await _downloadFile(info.downloadUrl,
        '${Directory.systemTemp.path}\\mr-acesso-remoto-update.msi', progress);
    closeProgress();
    if (path == null) {
      if (context.mounted) {
        await _showMessage(context,
            'Não consegui baixar a atualização. Confira a internet e tente de novo na próxima abertura.');
      }
      return;
    }
    // O instalador assume daqui: mostra o progresso e pede a permissão
    // do Windows (UAC). O app fecha para não travar os arquivos.
    await Process.start('msiexec', ['/i', path, '/passive']);
    await Future.delayed(const Duration(seconds: 2));
    exit(0);
  }
}
