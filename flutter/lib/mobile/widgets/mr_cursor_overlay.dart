// Caminho no repositório: flutter/lib/mobile/widgets/mr_cursor_overlay.dart
// Cursor visível do cliente — MR Acesso Remoto (build 30;
// tamanho proporcional à imagem na build 33).
// NADA com o nome do aplicativo original aparece em nenhum texto
// visível deste arquivo.
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../common.dart';
import '../../models/platform_model.dart';
import '../../models/model.dart';

/// Seta de cursor desenhada por cima da imagem remota (quad e grade
/// DVR). Antes nenhuma célula desenhava cursor: o técnico arrastava
/// o dedo sem ver onde o mouse do cliente estava, e o arrasto virava
/// seleção de texto na tela do cliente.
///
/// A posição vem, nesta ordem: (1) posição local que a célula acabou
/// de mandar (resposta imediata ao dedo, sem esperar o cliente
/// devolver a posição); (2) posição que o cliente reporta
/// (`cursorModel.offset`). O desenho usa o MESMO retângulo de
/// enquadramento da imagem e do toque, então a ponta da seta é o
/// ponto clicado. Seta própria (vetor), branca com contorno escuro e
/// brilho ciano: visível em tela clara e escura, sem depender da
/// imagem de cursor que o cliente manda (que nem sempre vem).
///
/// Build 33: o tamanho acompanha o retângulo da imagem (antes era
/// fixo em 26 px e no quadrado pequeno do quad ficava grandão,
/// print do Rogério em 19/12): altura = 2,8% da largura da imagem,
/// entre 14 (quadrado pequeno) e 22 (tela cheia) px lógicos.
/// Build 39: tamanho do mouse escolhido pelo tecnico (maior/menor),
/// guardado no aparelho, valendo em quad, DVR e tela grande.
class MrCursorPrefs {
  MrCursorPrefs._();
  // Build 42: chave NOVA (v2). A antiga guardava ate 2,2x sobre
  // base de 22 px = seta de 48 px, o "mouse monstro" do teste
  // dele. A v2 ignora o valor antigo (reseta), nasce menor
  // (0,85) e o teto e 1,6. Maior/menor guarda na v2.
  static const String _key = 'mr-cursor-scale-v2';
  static const double defaultScale = 0.85;
  static const double minScale = 0.5;
  static const double maxScale = 1.6;
  static final ValueNotifier<double> scale = ValueNotifier<double>(_load());
  static double _load() {
    try {
      final v = double.tryParse(bind.mainGetLocalOption(key: _key));
      if (v != null) return v.clamp(minScale, maxScale).toDouble();
    } catch (_) {}
    return defaultScale;
  }
  static void setScale(double v) {
    scale.value = v.clamp(minScale, maxScale).toDouble();
    try { bind.mainSetLocalOption(key: _key, value: scale.value.toString()); } catch (_) {}
  }
  // Build 43 (teste dele 24/12): o mouse fica NUM CANTO,
  // deslocado do dedo — dedo num lugar, cursor visivel
  // acima/esquerda dele, nunca embaixo do dedo atrapalhando
  // a visao. O ponto do cursor (ponta da seta) e o ponto
  // clicado: toque e dois toques clicam onde ele esta vendo
  // o mouse, nao embaixo do dedo.
  static const Offset fingerOffset = Offset(-64, -84);
  // Build 44 (teste dele 25/12): a ponta alcanca QUALQUER ponto,
  // inclusive topo, cantos e barra de tarefas. Perto da borda
  // direita/de baixo o deslocamento DIMINUI aos poucos (ultimos
  // 160 px) ate zerar na borda: dedo na borda = ponta na borda,
  // sem parar antes. Longe das bordas o deslocamento cheio
  // (-64,-84) mantem o mouse fora do dedo, como aprovado.
  // No topo/esquerda a ponta encosta em 0 (antes parava em 4 e,
  // com o cover cortando a imagem, nunca chegava na pasta).
  static Offset cursorLocalFor(Offset finger, Size body) {
    double fade(double pos, double extent) {
      if (extent <= 0) return 0;
      final rest = extent - pos;
      if (rest >= 160) return 1;
      if (rest <= 0) return 0;
      return rest / 160;
    }
    final p = Offset(
      finger.dx + fingerOffset.dx * fade(finger.dx, body.width),
      finger.dy + fingerOffset.dy * fade(finger.dy, body.height),
    );
    return Offset(
      p.dx.clamp(0.0, body.width).toDouble(),
      p.dy.clamp(0.0, body.height).toDouble(),
    );
  }
  static void bigger() => setScale(scale.value + 0.15);
  static void smaller() => setScale(scale.value - 0.15);
}

class MrCursorOverlay extends StatelessWidget {
  final FFI ffi;

  /// Tamanho atual do corpo da célula (área da imagem).
  final Size bodySize;

  /// Retângulo onde a imagem remota aparece dentro da célula
  /// (o mesmo `_fitRect` do desenho e do toque).
  final Rect? Function(Size box, ui.Image image) fitRect;
  /// Build 39: mesmo retangulo por tamanho, p/ cursor nascer visivel.
  final Rect? Function(Size box, Size remote)? fitRectSize;

  /// Última posição remota mandada pelo dedo nesta célula
  /// (coordenada absoluta da tela do cliente), ou null.
  final ValueListenable<Offset?> localRemotePos;

  const MrCursorOverlay({
    Key? key,
    required this.ffi,
    required this.bodySize,
    required this.fitRect,
    this.fitRectSize,
    required this.localRemotePos,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedBuilder(
        // Build 39: NAO escuta imageModel (reconstruir a seta a cada
        // quadro atrasava o cursor e pesava a volta ao quad).
        animation: Listenable.merge([ffi.cursorModel, MrCursorPrefs.scale]),
        builder: (context, _) {
          return ValueListenableBuilder<Offset?>(
            valueListenable: localRemotePos,
            builder: (context, localPos, __) {
              if (bodySize.isEmpty) return const SizedBox.shrink();
              final image = ffi.imageModel.image;
              final Rect? fit;
              if (image != null) {
                fit = fitRect(bodySize, image);
              } else if (fitRectSize != null && ffi.ffiModel.rect != null) {
                fit = fitRectSize!(bodySize,
                    Size(ffi.ffiModel.rect!.width, ffi.ffiModel.rect!.height));
              } else {
                return const SizedBox.shrink();
              }
              if (fit == null || fit.isEmpty) {
                return const SizedBox.shrink();
              }
              final rect = ffi.ffiModel.rect;
              final originX = rect?.left ?? 0;
              final originY = rect?.top ?? 0;
              final remoteW = rect?.width ?? image?.width.toDouble() ?? fit.width;
              final remoteH = rect?.height ?? image?.height.toDouble() ?? fit.height;
              if (remoteW <= 0 || remoteH <= 0) {
                return const SizedBox.shrink();
              }
              var remote = localPos;
              if (remote == null) {
                final reported = ffi.cursorModel.offset;
                // -10000 = cliente ainda não reportou posição:
                // nasce no centro da tela, visível desde a abertura.
                remote = (reported.dx < -9000 || reported.dy < -9000)
                    ? Offset(originX + remoteW / 2, originY + remoteH / 2)
                    : reported;
              }
              final local = Offset(
                fit.left +
                    ((remote.dx - originX) / remoteW).clamp(0.0, 1.0) *
                        fit.width,
                fit.top +
                    ((remote.dy - originY) / remoteH).clamp(0.0, 1.0) *
                        fit.height,
              );
              return RepaintBoundary(
                child: CustomPaint(
                  size: bodySize,
                  painter: _MrCursorPainter(
                    tip: local,
                    // Proporcional à imagem exibida, com piso e
                    // teto legíveis (build 33).
                    // Build 42: base menor (12-18 px) x escala
                    // v2 (nasce 0,85): seta de ~15 px em tela
                    // cheia, teto de 29 px no maior de todos.
                    height: ((fit.width * 0.022).clamp(12.0, 18.0) * MrCursorPrefs.scale.value)
                      .clamp(8.0, 29.0).toDouble(),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// Seta clássica de mouse, ponta no ponto clicado.
class _MrCursorPainter extends CustomPainter {
  final Offset tip;

  /// Altura da seta em px lógicos, já proporcional à imagem
  /// (14 no quadrado pequeno, até 22 em tela cheia — build 33).
  final double height;

  const _MrCursorPainter({required this.tip, required this.height});

  @override
  void paint(Canvas canvas, Size size) {
    final h = height;
    // Largura na mesma proporção da seta original (17/26).
    final w = h * 17 / 26;
    // Build 39: seta DESLOCADA do dedo (corpo acima/esquerda),
    // linha fina ate o ponto exato do clique. So o desenho anda.
    final o = Offset(tip.dx - w * 0.55, tip.dy - h * 1.35);
    final path = Path()
      ..moveTo(o.dx, o.dy)
      ..lineTo(o.dx, o.dy + h)
      ..lineTo(o.dx + w * 0.42, o.dy + h * 0.72)
      ..lineTo(o.dx + w * 0.62, o.dy + h * 1.02)
      ..lineTo(o.dx + w * 0.82, o.dy + h * 0.92)
      ..lineTo(o.dx + w * 0.60, o.dy + h * 0.64)
      ..lineTo(o.dx + w, o.dy + h * 0.64)
      ..close();
    canvas.drawLine(o, tip,
        Paint()..strokeWidth = 1.2..color = MyTheme.hudCyan.withOpacity(0.8));
    // Build 31: sem brilho com blur (MaskFilter a cada movimento
    // do cursor, em cada quadrado, era custo puro). Halo ciano é
    // só um traço largo translúcido atrás da seta. Build 33: halo,
    // contorno e ponto da ponta acompanham o tamanho da seta
    // (antes fixos para a seta de 26 px).
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (h * 0.15).clamp(2.0, 3.4).toDouble()
        ..strokeJoin = StrokeJoin.round
        ..color = MyTheme.hudCyan.withOpacity(0.35),
    );
    canvas.drawPath(path, Paint()..color = Colors.white);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (h * 0.062).clamp(1.0, 1.4).toDouble()
        ..strokeJoin = StrokeJoin.round
        ..color = const Color(0xFF0B1220),
    );
    // Ponto exato do clique na ponta.
    canvas.drawCircle(
      tip,
      (h * 0.07).clamp(1.1, 1.6).toDouble(),
      Paint()..color = MyTheme.hudCyan,
    );
  }

  @override
  bool shouldRepaint(_MrCursorPainter oldDelegate) =>
      oldDelegate.tip != tip || oldDelegate.height != height;
}
