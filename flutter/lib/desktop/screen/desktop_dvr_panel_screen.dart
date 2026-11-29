// Caminho no repositório: flutter/lib/desktop/screen/desktop_dvr_panel_screen.dart
// Painel DVR do MR Acesso Remoto — fase 1.
import 'package:flutter/material.dart';
import 'package:flutter_hbb/desktop/pages/dvr_panel_page.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';

/// Tela raiz da janela do painel DVR.
///
/// Espelha a [DesktopRemoteScreen]: recebe os argumentos da janela e cria
/// o conteúdo. Cada quadro cria a sua própria sessão, então não há
/// MultiProvider aqui — só a inicialização da fonte de entrada do teclado,
/// igual à da tela de sessão.
class DesktopDvrPanelScreen extends StatelessWidget {
  final Map<String, dynamic> params;

  DesktopDvrPanelScreen({Key? key, required this.params}) : super(key: key) {
    bind.mainInitInputSource();
    stateGlobal.getInputSource(force: true);
  }

  @override
  Widget build(BuildContext context) {
    return DvrPanelPage(params: params);
  }
}
