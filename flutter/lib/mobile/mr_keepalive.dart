// Caminho no repositório: flutter/lib/mobile/mr_keepalive.dart
// MR Acesso Remoto — serviço de segundo plano com contagem (build 21).
import '../common.dart';
import '../models/model.dart';

/// Segura o serviço de segundo plano (foreground service + wake lock)
/// enquanto houver pelo menos uma sessão aberta no celular: a sessão
/// única e/ou a grade DVR. Só liga na borda 0→1 e só desliga na borda
/// 1→0 — fechar um quadro da grade não mata o serviço dos outros.
class MrKeepalive {
  MrKeepalive._();

  static int _refs = 0;

  static void acquire({String peerId = ''}) {
    if (!isAndroid) return;
    _refs++;
    if (_refs == 1) {
      gFFI.invokeMethod('start_session_keepalive', {'peerId': peerId});
    }
  }

  static void release() {
    if (!isAndroid) return;
    if (_refs > 0) _refs--;
    if (_refs == 0) {
      gFFI.invokeMethod('stop_session_keepalive');
    }
  }
}
