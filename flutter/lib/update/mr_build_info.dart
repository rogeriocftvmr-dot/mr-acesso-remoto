// MR Acesso Remoto — números das builds, fonte da comparação do sistema
// de atualização (ver updates/version.json).
//
// Atualizar AQUI a cada build nova: o número tem que ser igual ao `build`
// da plataforma no version.json que anuncia essa build.
// A última build antes deste sistema foi a 16 (Android) e a 10 (Windows).
import 'dart:io';

class MrBuildInfo {
  MrBuildInfo._();

  /// Build do APK Android.
  static const int androidBuild = 18;

  /// Build do programa Windows.
  static const int windowsBuild = 12;

  /// Build da plataforma atual (Android ou Windows).
  static int get currentBuild =>
      Platform.isAndroid ? androidBuild : windowsBuild;
}
