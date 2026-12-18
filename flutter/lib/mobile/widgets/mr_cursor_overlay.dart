// Caminho no repositório: flutter/lib/mobile/widgets/mr_cursor_overlay.dart
// Cursor visível do cliente — MR Acesso Remoto (build 30).
// NADA com o nome do aplicativo original aparece em nenhum texto
// visível deste arquivo.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../common.dart';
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
class MrCursorOverlay extends StatelessWidget {
  final FFI ffi;

  /// Tamanho atual do corpo da célula (área da imagem).
  final Size bodySize;

  /// Retângulo onde a imagem remota aparece dentro da célula
  /// (o mesmo `_fitRect` do desenho e do toque).
  final Rect? Function(Size box, ui.Image image) fitRect;

  /// Última posição remota mandada pelo dedo nesta célula
  /// (coordenada absoluta da tela do cliente), ou null.
  final ValueListenable<Offset?> localRemotePos;

  const MrCursorOverlay({
    Key? key,
    required this.ffi,
    required this.bodySize,
    required this.fitRect,
    required this.localRemotePos,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: Listenable.merge([ffi.cursorModel, ffi.imageModel]),
        builder: (context, _) {
          return ValueListenableBuilder<Offset?>(
            valueListenable: localRemotePos,
            builder: (context, localPos, __) {
              final image = ffi.imageModel.image;
              if (image == null || bodySize.isEmpty) {
                return const SizedBox.shrink();
              }
              final fit = fitRect(bodySize, image);
              if (fit == null || fit.isEmpty) {
                return const SizedBox.shrink();
              }
              final rect = ffi.ffiModel.rect;
              final originX = rect?.left ?? 0;
              final originY = rect?.top ?? 0;
              final remoteW = rect?.width ?? image.width.toDouble();
              final remoteH = rect?.height ?? image.height.toDouble();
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
                  painter: _MrCursorPainter(tip: local),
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

  const _MrCursorPainter({required this.tip});

  @override
  void paint(Canvas canvas, Size size) {
    // Tamanho fixo em px lógicos: legível no quadrado pequeno e na
    // tela cheia, sem crescer junto com o zoom da imagem.
    const h = 26.0;
    const w = 17.0;
    final path = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo(tip.dx, tip.dy + h)
      ..lineTo(tip.dx + w * 0.42, tip.dy + h * 0.72)
      ..lineTo(tip.dx + w * 0.62, tip.dy + h * 1.02)
      ..lineTo(tip.dx + w * 0.82, tip.dy + h * 0.92)
      ..lineTo(tip.dx + w * 0.60, tip.dy + h * 0.64)
      ..lineTo(tip.dx + w, tip.dy + h * 0.64)
      ..close();
    // Build 31: sem brilho com blur (MaskFilter a cada movimento
    // do cursor, em cada quadrado, era custo puro). Halo ciano é
    // só um traço largo translúcido atrás da seta.
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..strokeJoin = StrokeJoin.round
        ..color = MyTheme.hudCyan.withOpacity(0.35),
    );
    canvas.drawPath(path, Paint()..color = Colors.white);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeJoin = StrokeJoin.round
        ..color = const Color(0xFF0B1220),
    );
    // Ponto exato do clique na ponta.
    canvas.drawCircle(
      tip,
      math.max(1.6, h * 0.07),
      Paint()..color = MyTheme.hudCyan,
    );
  }

  @override
  bool shouldRepaint(_MrCursorPainter oldDelegate) => oldDelegate.tip != tip;
}
