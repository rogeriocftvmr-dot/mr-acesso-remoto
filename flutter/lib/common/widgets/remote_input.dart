import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';

import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/input_model.dart';

import './gestures.dart';

class RawKeyFocusScope extends StatelessWidget {
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChange;
  final InputModel inputModel;
  final Widget child;

  // Build 27: quadrado embutido do quad desktop NAO rouba o foco
  // ao montar. Eram 3 quadrados + sessao principal com autofocus:
  // o ultimo a montar ficava com o teclado (sessao ainda em
  // Conectando) e nao dava para escrever nada. Quem foca e o
  // quadrado onde o mouse esta/clicou. Padrao true: celular e
  // sessao normal iguais.
  final bool autofocus;

  RawKeyFocusScope({
    this.focusNode,
    this.onFocusChange,
    required this.inputModel,
    required this.child,
    this.autofocus = true,
  });

  @override
  Widget build(BuildContext context) {
    // https://github.com/flutter/flutter/issues/154053
    final useRawKeyEvents = isLinux && !isWeb;
    // FIXME: On Windows, `AltGr` will generate `Alt` and `Control` key events,
    // while `Alt` and `Control` are separated key events for en-US input method.
    return FocusScope(
        autofocus: autofocus,
        child: Focus(
            autofocus: autofocus,
            canRequestFocus: true,
            focusNode: focusNode,
            onFocusChange: onFocusChange,
            onKey: useRawKeyEvents
                ? (FocusNode data, RawKeyEvent event) =>
                    inputModel.handleRawKeyEvent(event)
                : null,
            onKeyEvent: useRawKeyEvents
                ? null
                : (FocusNode node, KeyEvent event) =>
                    inputModel.handleKeyEvent(event),
            child: child));
  }
}

// For virtual mouse when using the mouse mode on mobile.
// Special hold-drag mode: one finger holds a button (left/right button), another finger pans.
// This flag is to override the scale gesture to a pan gesture.
bool isSpecialHoldDragActive = false;
// Cache the last focal point to calculate deltas in special hold-drag mode.
Offset _lastSpecialHoldDragFocalPoint = Offset.zero;

class RawTouchGestureDetectorRegion extends StatefulWidget {
  final Widget child;
  final FFI ffi;
  final bool isCamera;
  late final InputModel inputModel = ffi.inputModel;
  late final FfiModel ffiModel = ffi.ffiModel;

  RawTouchGestureDetectorRegion({
    required this.child,
    required this.ffi,
    this.isCamera = false,
  });

  @override
  State<RawTouchGestureDetectorRegion> createState() =>
      _RawTouchGestureDetectorRegionState();
}

/// touchMode only:
///   LongPress -> right click
///   OneFingerPan -> start/end -> left down start/end
///   onDoubleTapDown -> move to
///   onLongPressDown => move to
///
/// mouseMode only:
///   DoubleFiner -> right click
///   HoldDrag -> left drag
class _RawTouchGestureDetectorRegionState
    extends State<RawTouchGestureDetectorRegion> {
  Offset _cacheLongPressPosition = Offset(0, 0);
  // Timestamp of the last long press event.
  int _cacheLongPressPositionTs = 0;
  double _mouseScrollIntegral = 0; // mouse scroll speed controller
  double _scale = 1;

  // Workaround tap down event when two fingers are used to scale(mobile)
  TapDownDetails? _lastTapDownDetails;

  PointerDeviceKind? lastDeviceKind;

  // For touch mode, onDoubleTap
  // `onDoubleTap()` does not provide the position of the tap event.
  Offset _lastPosOfDoubleTapDown = Offset.zero;
  bool _touchModePanStarted = false;
  Offset _doubleFinerTapPosition = Offset.zero;

  // For mouse mode, we need to block the events when the cursor is in a blocked area.
  // So we need to cache the last tap down position.
  Offset? _lastTapDownPositionForMouseMode;
  // Build 42: quando o dedo encostou (p/ segurar-e-arrastar
  // intencional no toque direto) e se o arrasto atual apertou
  // o botao. Arrastar direto nunca aperta: selecionar so
  // segurando parado antes de mexer.
  DateTime? _tapDownAt;
  bool _touchDragPressed = false;
  // Build 47 (video dele 27/12, mesma regra do quad/DVR na
  // sessao unica): segurar parado ARMA o direito e ele so sai
  // ao SOLTAR parado (menu de copiar exato na setinha); se
  // arrastar depois de segurar, cancela o direito e vira
  // selecionar/arrastar pasta com o esquerdo apertado — tambem
  // no modo mouse, onde selecionar exigia gesto escondido
  // (dois toques segurando) e o segurar virava direito em
  // 500 ms antes de dar tempo de selecionar.
  bool _rightArmed = false;
  bool _mouseDragPressed = false;
  // Build 47: botao exato na setinha = sincronizar a posicao
  // (esperando chegar) antes de apertar/soltar, porque o
  // clique do nucleo vai sem posicao.
  Future<void> _tapExactAtCursor(MouseButtons button) async {
    await ffi.cursorModel.syncCursorPosition();
    await inputModel.tap(button);
  }
  // Cache global position for onTap (which lacks position info).
  Offset? _lastTapDownGlobalPosition;

  FFI get ffi => widget.ffi;
  FfiModel get ffiModel => widget.ffiModel;
  InputModel get inputModel => widget.inputModel;
  bool get handleTouch => (isDesktop || isWebDesktop) || ffiModel.touchMode;
  SessionID get sessionId => ffi.sessionId;
  bool get canvasLocked => isMobile && ffi.canvasModel.locked;

  @override
  Widget build(BuildContext context) {
    return RawGestureDetector(
      child: widget.child,
      gestures: makeGestures(context),
    );
  }

  bool isNotTouchBasedDevice() {
    return !kTouchBasedDeviceKinds.contains(lastDeviceKind);
  }

  // Mobile, mouse mode.
  // Check if should block the mouse tap event (`_lastTapDownPositionForMouseMode`).
  bool shouldBlockMouseModeEvent() {
    return _lastTapDownPositionForMouseMode != null &&
        ffi.cursorModel.shouldBlock(_lastTapDownPositionForMouseMode!.dx,
            _lastTapDownPositionForMouseMode!.dy);
  }

  // Build 43 (teste dele 24/12): cursor deslocado do dedo
  // (acima/esquerda, num canto visivel), nunca embaixo do
  // dedo. Toque/dois toques clicam no cursor visivel.
  // Mesmo deslocamento das celulas (MrCursorPrefs.fingerOffset).
  Offset _cursorPosFor(Offset finger) {
    if (!isMobile) return finger;
    // Build 44: perto da borda direita/de baixo o deslocamento
    // diminui ate zerar na borda — a ponta alcanca topo, cantos
    // e barra de tarefas, sem parar antes (mesma regra do quad).
    // Build 46 (video dele 27/12, sessao unica: "nao consegue
    // chegar la embaixo, tinha resolvido isso, ai voltou"): a
    // conta da 44 usava o tamanho da TELA INTEIRA, mas o dedo
    // anda na area do corpo (sem barra de funcoes/area segura)
    // e a imagem enquadrada nem encosta nas bordas da tela em
    // pe. Resultado: na base da imagem o deslocamento continuava
    // cheio (-84) e a ponta parava bem acima da barra de
    // tarefas. Agora fade e limite sao no retangulo da IMAGEM
    // (canvas x/y/escala, o mesmo do desenho): dedo na base da
    // imagem = ponta na base; longe das bordas, deslocamento
    // cheio mantem o mouse fora do dedo, como aprovado.
    final c = ffi.canvasModel;
    final imgW = c.getDisplayWidth() * c.scale;
    final imgH = c.getDisplayHeight() * c.scale;
    if (imgW <= 0 || imgH <= 0) return finger;
    final left = c.x;
    final top = c.y + c.getAdjustY();
    final right = left + imgW;
    final bottom = top + imgH;
    double fade(double pos, double edge) {
      final rest = edge - pos;
      if (rest >= 160) return 1;
      if (rest <= 0) return 0;
      return rest / 160;
    }
    final p = Offset(
      finger.dx - 64 * fade(finger.dx, right),
      finger.dy - 84 * fade(finger.dy, bottom),
    );
    // Direita/base param meio pixel antes da borda: a borda
    // exata cai fora do retangulo remoto (contains exclui
    // direita/base) e o movimento/clique era recusado bem na
    // barra de tarefas. Topo/esquerda encostam na borda.
    return Offset(
      p.dx.clamp(left, right - 0.5).toDouble(),
      p.dy.clamp(top, bottom - 0.5).toDouble(),
    );
  }
  Future<void> _moveCursorToFinger(Offset finger) async {
    final p = _cursorPosFor(finger);
    await ffi.cursorModel.move(p.dx, p.dy);
  }

  onTapDown(TapDownDetails d) async {
    lastDeviceKind = d.kind;
    _tapDownAt = DateTime.now();
    _lastTapDownGlobalPosition = d.globalPosition;
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (handleTouch) {
      _lastPosOfDoubleTapDown = d.localPosition;
      // Desktop or mobile "Touch mode"
      _lastTapDownDetails = d;
    } else {
      _lastTapDownPositionForMouseMode = d.localPosition;
    }
  }

  onTapUp(TapUpDetails d) async {
    final TapDownDetails? lastTapDownDetails = _lastTapDownDetails;
    _lastTapDownDetails = null;
    if (isNotTouchBasedDevice()) {
      return;
    }
    // Filter duplicate touch tap events on iOS (Magic Mouse issue).
    if (inputModel.shouldIgnoreTouchTap(d.globalPosition)) {
      return;
    }
    if (handleTouch) {
      final cp = _cursorPosFor(d.localPosition);
      final isMoved = await ffi.cursorModel.move(cp.dx, cp.dy);
      if (isMoved) {
        // If pan already handled 'down', don't send it again.
        if (lastTapDownDetails != null && !_touchModePanStarted) {
          await inputModel.tapDown(MouseButtons.left);
        }
        await inputModel.tapUp(MouseButtons.left);
      }
    }
  }

  onTap() async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    // Filter duplicate touch tap events on iOS (Magic Mouse issue).
    final lastPos = _lastTapDownGlobalPosition;
    if (lastPos != null && inputModel.shouldIgnoreTouchTap(lastPos)) {
      return;
    }
    if (!handleTouch) {
      // Cannot use `_lastTapDownDetails` because Flutter calls `onTapUp` before `onTap`, clearing the cached details.
      // Using `_lastTapDownPositionForMouseMode` instead.
      if (shouldBlockMouseModeEvent()) {
        return;
      }
      // Build 46 (mesma receita do quad na 45, cobrada por ele
      // na sessao unica): no modo mouse o cursor CONTINUA onde
      // esta e o toque clica nele; o dedo so movimenta. Quem
      // quer clicar onde toca usa o toque direto. (A regra da
      // 42, clicar onde o dedo tocou, segue valendo no toque
      // direto, via onTapUp.)
      // Build 47: esquerdo exato onde a setinha esta.
      await _tapExactAtCursor(MouseButtons.left);
    }
  }

  onDoubleTapDown(TapDownDetails d) async {
    lastDeviceKind = d.kind;
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (handleTouch) {
      _lastPosOfDoubleTapDown = d.localPosition;
      await _moveCursorToFinger(d.localPosition);
    } else {
      _lastTapDownPositionForMouseMode = d.localPosition;
    }
  }

  onDoubleTap() async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    // Build 40: dois toques = clique duplo SEMPRE, tambem em
    // pe (o zoom de dois toques da build 32 roubava o clique
    // duplo e a pasta nao abria na tela sozinha). Zoom agora e
    // so pinca, igual AnyDesk/TeamViewer.
    if (ffiModel.touchMode && ffi.cursorModel.lastIsBlocked) {
      return;
    }
    if (handleTouch &&
        !ffi.cursorModel.isInRemoteRect(_lastPosOfDoubleTapDown)) {
      return;
    }
    // Check if the position is in a blocked area when using the mouse mode.
    if (!handleTouch) {
      if (shouldBlockMouseModeEvent()) {
        return;
      }
      // Build 46: dois toques = clique duplo onde o MOUSE esta
      // (levar o mouse ate a pasta e dois toques abrem), igual
      // ao quad na 45. No toque direto segue onde tocou.
    }
    // Build 47: dois cliques colados e exatos na setinha.
    await ffi.cursorModel.syncCursorPosition();
    await inputModel.tap(MouseButtons.left);
    await inputModel.tap(MouseButtons.left);
  }

  onLongPressDown(LongPressDownDetails d) async {
    lastDeviceKind = d.kind;
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (handleTouch) {
      _lastPosOfDoubleTapDown = d.localPosition;
      _cacheLongPressPosition = d.localPosition;
      if (!ffi.cursorModel.isInRemoteRect(d.localPosition)) {
        return;
      }
      _cacheLongPressPositionTs = DateTime.now().millisecondsSinceEpoch;
      if (ffiModel.isPeerMobile) {
        await _moveCursorToFinger(_cacheLongPressPosition);
        await inputModel.tapDown(MouseButtons.left);
      }
    } else {
      _lastTapDownPositionForMouseMode = d.localPosition;
    }
  }

  onLongPressUp() async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (_rightArmed && !_touchDragPressed && !_mouseDragPressed) {
      _rightArmed = false;
      if (handleTouch) {
        await _moveCursorToFinger(_cacheLongPressPosition);
      }
      // Build 47: direito exato na setinha, abre o menu.
      await _tapExactAtCursor(MouseButtons.right);
      return;
    }
    _rightArmed = false;
    if (handleTouch && ffiModel.isPeerMobile) {
      await inputModel.tapUp(MouseButtons.left);
    }
  }

  // for mobiles
  onLongPress() async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (!ffi.ffiModel.isPeerMobile) {
      if (handleTouch) {
        final cp = _cursorPosFor(_cacheLongPressPosition);
        final isMoved = await ffi.cursorModel.move(cp.dx, cp.dy);
        if (!isMoved) {
          return;
        }
      } else {
        if (shouldBlockMouseModeEvent()) {
          return;
        }
      }
      // Build 47: so arma; soltar parado dispara o direito
      // exato (onLongPressUp), arrastar vira selecionar.
      _rightArmed = true;
    } else {
      // It's better to send a message to tell the controlled device that the long press event is triggered.
      // We're now using a `TimerTask` in `InputService.kt` to decide whether to trigger the long press event.
      // It's not accurate and it's better to use the same detection logic in the controlling side.
    }
  }

  onLongPressMoveUpdate(LongPressMoveUpdateDetails d) async {
    if (!ffiModel.isPeerMobile || isNotTouchBasedDevice()) {
      return;
    }
    if (handleTouch) {
      if (!ffi.cursorModel.isInRemoteRect(d.localPosition)) {
        return;
      }
      await _moveCursorToFinger(d.localPosition);
    }
  }

  onDoubleFinerTapDown(TapDownDetails d) async {
    lastDeviceKind = d.kind;
    if (isNotTouchBasedDevice()) {
      return;
    }
    _doubleFinerTapPosition = d.localPosition;
    // ignore for desktop and mobile
  }

  onDoubleFinerTap(TapDownDetails d) async {
    lastDeviceKind = d.kind;
    if (isNotTouchBasedDevice()) {
      return;
    }

    // mobile mouse mode or desktop touch screen
    final isMobileMouseMode = isMobile && !ffiModel.touchMode;
    // We can't use `d.localPosition` here because it's always (0, 0) on desktop.
    final isDesktopInRemoteRect = (isDesktop || isWebDesktop) &&
        ffi.cursorModel.isInRemoteRect(_doubleFinerTapPosition);
    if (isMobileMouseMode || isDesktopInRemoteRect) {
      await _tapExactAtCursor(MouseButtons.right);
    }
  }

  onHoldDragStart(DragStartDetails d) async {
    lastDeviceKind = d.kind;
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (!handleTouch) {
      if (isSpecialHoldDragActive) return;
      await ffi.cursorModel.syncCursorPosition();
      await inputModel.sendMouse('down', MouseButtons.left);
    }
  }

  onHoldDragUpdate(DragUpdateDetails d) async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (!handleTouch) {
      if (isSpecialHoldDragActive) return;
      await ffi.cursorModel.updatePan(d.delta, _cursorPosFor(d.localPosition), handleTouch);
    }
  }

  onHoldDragEnd(DragEndDetails d) async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (!handleTouch) {
      await inputModel.sendMouse('up', MouseButtons.left);
    }
  }

  onOneFingerPanStart(BuildContext context, DragStartDetails d) async {
    final TapDownDetails? lastTapDownDetails = _lastTapDownDetails;
    _lastTapDownDetails = null;
    lastDeviceKind = d.kind ?? lastDeviceKind;
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (handleTouch) {
      if (lastTapDownDetails != null) {
        await _moveCursorToFinger(lastTapDownDetails.localPosition);
      }
      if (ffi.cursorModel.shouldBlock(d.localPosition.dx, d.localPosition.dy)) {
        return;
      }
      if (!ffi.cursorModel.isInRemoteRect(d.localPosition)) {
        return;
      }

      _touchModePanStarted = true;
      if (isDesktop || isWebDesktop) {
        ffi.cursorModel.trySetRemoteWindowCoords();
      }

      // Workaround for the issue that the first pan event is sent a long time after the start event.
      // If the time interval between the start event and the first pan event is less than 500ms,
      // we consider to use the long press position as the start position.
      //
      // TODO: We should find a better way to send the first pan event as soon as possible.
      if (DateTime.now().millisecondsSinceEpoch - _cacheLongPressPositionTs <
          500) {
        await _moveCursorToFinger(_cacheLongPressPosition);
      }
      // Build 42: arrastar direto no toque direto so move o
      // mouse, SEM apertar botao (era down imediato: arrastar
      // selecionava icones/texto sozinho). So aperta quem
      // segurou o dedo parado ~650 ms antes de mexer (o pan
      // so comeca depois da folga; encostar e ja arrastar
      // comeca bem antes dos 650 ms).
      _touchDragPressed = _tapDownAt != null &&
          DateTime.now().difference(_tapDownAt!) >=
              const Duration(milliseconds: 650);
      if (_touchDragPressed && !inputModel.relativeMouseMode.value) {
        // Build 47: arrastou depois de segurar = selecionar;
        // direito armado cancela e o esquerdo aperta exato
        // onde a setinha esta (posicao do encostar deslocada).
        _rightArmed = false;
        await _moveCursorToFinger(lastTapDownDetails?.localPosition ??
            d.localPosition);
        await ffi.cursorModel.syncCursorPosition();
        await inputModel.sendMouse('down', MouseButtons.left);
      }
      await _moveCursorToFinger(d.localPosition);
    } else {
      // Build 46: encostar/arrastar no modo mouse NAO pula o
      // cursor para o dedo (era o "mouse puxado onde esta o
      // dedo" do video da 44, ainda vivo na sessao unica). O
      // cursor continua onde esta e anda pelo deslocamento do
      // dedo (onOneFingerPanUpdate). So nasce no centro se
      // ainda nao ha posicao conhecida/visivel.
      // Build 48 (video dele 28/12: apertar de novo o mouse
      // voltava para outro canto): posicao conhecida NUNCA
      // pula, nem se estiver fora do retangulo visivel no
      // zoom — arrastar anda relativo de onde ela esta e a
      // tela acompanha. So sem posicao nenhuma (cliente nunca
      // reportou) nasce no centro, onde a seta ja e desenhada.
      final offset = ffi.cursorModel.offset;
      if (offset.dx < -9000 || offset.dy < -9000) {
        final size = MediaQueryData.fromView(View.of(context)).size;
        await ffi.cursorModel.move(size.width / 2, size.height / 2);
      }
      // Build 47: modo mouse igual ao quad — segurou parado
      // 650 ms e arrastou = esquerdo apertado exato na setinha
      // (selecionar caixa/arrastar pasta). Arrastar direto
      // segue so movimentando, sem selecionar (build 38/42).
      _mouseDragPressed = isMobile &&
          _tapDownAt != null &&
          DateTime.now().difference(_tapDownAt!) >=
              const Duration(milliseconds: 650);
      if (_mouseDragPressed) {
        _rightArmed = false;
        await ffi.cursorModel.syncCursorPosition();
        await inputModel.sendMouse('down', MouseButtons.left);
      }
    }
  }

  onOneFingerPanUpdate(DragUpdateDetails d) async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (ffi.cursorModel.shouldBlock(d.localPosition.dx, d.localPosition.dy)) {
      return;
    }
    if (handleTouch && !_touchModePanStarted) {
      return;
    }
    // In relative mouse mode, send delta directly without position tracking.
    if (inputModel.relativeMouseMode.value) {
      await inputModel.sendMobileRelativeMouseMove(d.delta.dx, d.delta.dy);
    } else if (isMobile && ffiModel.touchMode) {
      // Build 46: toque direto absoluto deslocado do dedo, 1:1,
      // com o fade na imagem: arrastar ate a base/topo/cantos
      // leva a ponta ate la (antes era so o deslocamento a
      // partir do encostar, e a ponta parava antes da base).
      // Arrastar direto segue sem apertar botao; selecionar so
      // segurando parado 650 ms (build 42, intacto).
      await _moveCursorToFinger(d.localPosition);
    } else if (isMobile && !handleTouch) {
      // Build 46: modo mouse relativo com o mesmo ganho do
      // quad/DVR (2,4 + aceleracao pela velocidade do dedo):
      // atravessa a tela e chega embaixo sem varios arrastos,
      // e a tela acompanha o mouse na borda (updatePan).
      final speed = d.delta.distance;
      // Build 47: selecionando/arrastando pasta, ganho 1:1
      // exato; sem botao, rapido para atravessar (build 46).
      final gain = _mouseDragPressed
          ? 1.0
          : 2.4 + (speed > 18 ? 1.2 : (speed > 8 ? 0.6 : 0.0));
      await ffi.cursorModel
          .updatePan(d.delta * gain, d.localPosition, handleTouch);
    } else {
      await ffi.cursorModel.updatePan(d.delta, d.localPosition, handleTouch);
    }
  }

  onOneFingerPanEnd(DragEndDetails d) async {
    _touchModePanStarted = false;
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (isDesktop || isWebDesktop) {
      ffi.cursorModel.clearRemoteWindowCoords();
    }
    if (handleTouch) {
      // Build 42: solta so se apertou (segurar-e-arrastar).
      if (_touchDragPressed && !inputModel.relativeMouseMode.value) {
        await ffi.cursorModel.syncCursorPosition();
        await inputModel.sendMouse('up', MouseButtons.left);
      }
      _touchDragPressed = false;
    } else if (_mouseDragPressed) {
      // Build 47: soltar exato no ponto final da selecao/pasta.
      await ffi.cursorModel.syncCursorPosition();
      await inputModel.sendMouse('up', MouseButtons.left);
      _mouseDragPressed = false;
    }
    _rightArmed = false;
  }

  // Reset `_touchModePanStarted` if the one-finger pan gesture is cancelled
  // or rejected by the gesture arena. Without this, the flag can remain
  // stuck in the "started" state and cause issues such as the Magic Mouse
  // double-click problem on iPad with magic mouse.
  onOneFingerPanCancel() {
    _touchModePanStarted = false;
    _rightArmed = false;
    if (_mouseDragPressed || _touchDragPressed) {
      inputModel.sendMouse('up', MouseButtons.left);
      _mouseDragPressed = false;
      _touchDragPressed = false;
    }
  }

  // scale + pan event
  onTwoFingerScaleStart(ScaleStartDetails d) {
    _lastTapDownDetails = null;
    if (isNotTouchBasedDevice()) {
      return;
    }
    if (isSpecialHoldDragActive) {
      // Initialize the last focal point to calculate deltas manually.
      _lastSpecialHoldDragFocalPoint = d.focalPoint;
    }
  }

  onTwoFingerScaleUpdate(ScaleUpdateDetails d) async {
    if (isNotTouchBasedDevice()) {
      return;
    }

    // If in special drag mode, perform a pan instead of a scale.
    if (isSpecialHoldDragActive) {
      // Calculate delta manually to avoid the jumpy behavior.
      final delta = d.focalPoint - _lastSpecialHoldDragFocalPoint;
      _lastSpecialHoldDragFocalPoint = d.focalPoint;
      await ffi.cursorModel.updatePan(delta * 2.0, d.focalPoint, handleTouch);
      return;
    }

    if (canvasLocked) return;

    if ((isDesktop || isWebDesktop)) {
      final scale = ((d.scale - _scale) * 1000).toInt();
      _scale = d.scale;

      if (scale != 0) {
        if (widget.isCamera) return;
        await bind.sessionSendPointer(
            sessionId: sessionId,
            msg: json.encode(
                PointerEventToRust(kPointerEventKindTouch, 'scale', scale)
                    .toJson()));
      }
    } else {
      // mobile — Build 40: dois dedos deslizando juntos sem
      // pinçar = rolagem (roda do mouse); pinçando = zoom e
      // arrastar navega no zoom (pan).
      // Build 44: limiar menor e _scale sempre atualizado —
      // comecar deslizando e depois pincar vira zoom sem salto,
      // e afastar volta ate o enquadramento inteiro.
      // Build 46 (video dele: "mesmo dando zoom nao vai, nao
      // consegue chegar embaixo"): ampliado, dois dedos
      // deslizando PASSEIAM a imagem para cima/baixo/lados ate
      // a barra de tarefas, igual ao quad na 45. Antes era
      // sempre rolagem, mesmo ampliado, e a base ficava fora
      // do visivel sem caminho para descer ate ela. Sem zoom,
      // dois dedos seguem rolagem.
      if ((d.scale - 1).abs() < 0.02 &&
          d.focalPointDelta.distance > 0.5) {
        _scale = d.scale;
        if (ffi.canvasModel.isMobileZoomedAboveFit) {
          ffi.canvasModel.panX(d.focalPointDelta.dx);
          ffi.canvasModel.panY(d.focalPointDelta.dy);
        } else {
          _mouseScrollIntegral += d.focalPointDelta.dy / 16;
          while (_mouseScrollIntegral.abs() >= 1) {
            final step = _mouseScrollIntegral > 0 ? 1 : -1;
            inputModel.scroll(step);
            _mouseScrollIntegral -= step;
          }
        }
      } else {
        ffi.canvasModel.updateScale(d.scale / _scale, d.focalPoint);
        _scale = d.scale;
        ffi.canvasModel.panX(d.focalPointDelta.dx);
        ffi.canvasModel.panY(d.focalPointDelta.dy);
      }
    }
  }

  onTwoFingerScaleEnd(ScaleEndDetails d) async {
    if (isNotTouchBasedDevice()) {
      return;
    }
    if ((isDesktop || isWebDesktop)) {
      if (widget.isCamera) return;
      await bind.sessionSendPointer(
          sessionId: sessionId,
          msg: json.encode(
              PointerEventToRust(kPointerEventKindTouch, 'scale', 0).toJson()));
    } else {
      // mobile
      _scale = 1;
      // No idea why we need to set the view style to "" here.
      // bind.sessionSetViewStyle(sessionId: sessionId, value: "");
    }
    if (!isSpecialHoldDragActive) {
      await inputModel.sendMouse('up', MouseButtons.left);
    }
  }

  get onHoldDragCancel => null;
  get onThreeFingerVerticalDragUpdate => ffi.ffiModel.isPeerAndroid
      ? null
      : (d) {
          _mouseScrollIntegral += d.delta.dy / 4;
          if (_mouseScrollIntegral > 1) {
            inputModel.scroll(1);
            _mouseScrollIntegral = 0;
          } else if (_mouseScrollIntegral < -1) {
            inputModel.scroll(-1);
            _mouseScrollIntegral = 0;
          }
        };

  makeGestures(BuildContext context) {
    return <Type, GestureRecognizerFactory>{
      // Official
      TapGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
              () => TapGestureRecognizer(), (instance) {
        instance
          ..onTapDown = onTapDown
          ..onTapUp = onTapUp
          ..onTap = onTap;
      }),
      DoubleTapGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<DoubleTapGestureRecognizer>(
              () => DoubleTapGestureRecognizer(), (instance) {
        instance
          ..onDoubleTapDown = onDoubleTapDown
          ..onDoubleTap = onDoubleTap;
      }),
      LongPressGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
              () => LongPressGestureRecognizer(), (instance) {
        instance
          ..onLongPressDown = onLongPressDown
          ..onLongPressUp = onLongPressUp
          ..onLongPress = onLongPress
          ..onLongPressMoveUpdate = onLongPressMoveUpdate;
      }),
      // Customized
      HoldTapMoveGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<HoldTapMoveGestureRecognizer>(
              () => HoldTapMoveGestureRecognizer(),
              (instance) => instance
                ..onHoldDragStart = onHoldDragStart
                ..onHoldDragUpdate = onHoldDragUpdate
                ..onHoldDragCancel = onHoldDragCancel
                ..onHoldDragEnd = onHoldDragEnd),
      DoubleFinerTapGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<DoubleFinerTapGestureRecognizer>(
              () => DoubleFinerTapGestureRecognizer(), (instance) {
        instance
          ..onDoubleFinerTap = onDoubleFinerTap
          ..onDoubleFinerTapDown = onDoubleFinerTapDown;
      }),
      CustomTouchGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
              () => CustomTouchGestureRecognizer(), (instance) {
        instance.onOneFingerPanStart =
            (DragStartDetails d) => onOneFingerPanStart(context, d);
        instance
          ..onOneFingerPanUpdate = onOneFingerPanUpdate
          ..onOneFingerPanEnd = onOneFingerPanEnd
          ..onOneFingerPanCancel = onOneFingerPanCancel
          ..onTwoFingerScaleStart = onTwoFingerScaleStart
          ..onTwoFingerScaleUpdate = onTwoFingerScaleUpdate
          ..onTwoFingerScaleEnd = onTwoFingerScaleEnd
          ..onThreeFingerVerticalDragUpdate = onThreeFingerVerticalDragUpdate;
      }),
    };
  }
}

class RawPointerMouseRegion extends StatelessWidget {
  final InputModel inputModel;
  final Widget child;
  final MouseCursor? cursor;
  final PointerEnterEventListener? onEnter;
  final PointerExitEventListener? onExit;
  final PointerDownEventListener? onPointerDown;
  final PointerUpEventListener? onPointerUp;

  RawPointerMouseRegion({
    this.onEnter,
    this.onExit,
    this.cursor,
    this.onPointerDown,
    this.onPointerUp,
    required this.inputModel,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerHover: inputModel.onPointHoverImage,
      onPointerDown: (evt) {
        onPointerDown?.call(evt);
        inputModel.onPointDownImage(evt);
      },
      onPointerUp: (evt) {
        onPointerUp?.call(evt);
        inputModel.onPointUpImage(evt);
      },
      onPointerMove: inputModel.onPointMoveImage,
      onPointerSignal: inputModel.onPointerSignalImage,
      onPointerPanZoomStart: inputModel.onPointerPanZoomStart,
      onPointerPanZoomUpdate: inputModel.onPointerPanZoomUpdate,
      onPointerPanZoomEnd: inputModel.onPointerPanZoomEnd,
      child: MouseRegion(
        cursor: inputModel.isViewOnly
            ? MouseCursor.defer
            : (cursor ?? MouseCursor.defer),
        onEnter: onEnter,
        onExit: onExit,
        child: child,
      ),
    );
  }
}

class CameraRawPointerMouseRegion extends StatelessWidget {
  final InputModel inputModel;
  final Widget child;
  final PointerEnterEventListener? onEnter;
  final PointerExitEventListener? onExit;
  final PointerDownEventListener? onPointerDown;
  final PointerUpEventListener? onPointerUp;

  CameraRawPointerMouseRegion({
    this.onEnter,
    this.onExit,
    this.onPointerDown,
    this.onPointerUp,
    required this.inputModel,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerHover: (evt) {
        final offset = evt.position;
        double x = offset.dx;
        double y = max(0.0, offset.dy);
        inputModel.handlePointerDevicePos(
            kPointerEventKindMouse, x, y, true, kMouseEventTypeDefault);
      },
      onPointerDown: (evt) {
        onPointerDown?.call(evt);
      },
      onPointerUp: (evt) {
        onPointerUp?.call(evt);
      },
      child: MouseRegion(
        cursor: MouseCursor.defer,
        onEnter: onEnter,
        onExit: onExit,
        child: child,
      ),
    );
  }
}
