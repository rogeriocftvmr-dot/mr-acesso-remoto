import 'package:flutter/material.dart';
import 'package:flutter_gpu_texture_renderer/flutter_gpu_texture_renderer.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:get/get.dart';

import '../../common.dart';
import './platform_model.dart';

import 'package:texture_rgba_renderer/texture_rgba_renderer.dart'
    if (dart.library.html) 'package:flutter_hbb/web/texture_rgba_renderer.dart';

class _PixelbufferTexture {
  int _textureKey = -1;
  int _display = 0;
  SessionID? _sessionId;
  bool _destroying = false;
  int? _id;
  // Build 26: quando a criacao comecou, para saber se ela morreu
  // (id nunca chegou) sem atropelar criacao em andamento.
  DateTime? _createdAt;
  // Build 27: morta so quando a criacao FALHOU de verdade
  // (callback voltou -1). Antes "id ainda nao chegou ha 3 s"
  // contava como morta: mrEnsureTexture era chamado a cada
  // build e destruia/recriava a textura em ciclo, desregistrando
  // do nucleo (registerPixelbufferTexture 0) — quadrado preso em
  // Conectando e programa pesado. Criacao pendente nao e morta.
  bool _createFailed = false;
  bool _registered = false;
  bool _destroyed = false;
  // Build 29: pendente para sempre tambem e morta. A 27/28 so
  // recriavam falha explicita; criacao cujo callback nunca
  // volta (textura nascida no pre-aquecimento, sem quadrado
  // montado) parecia "criando" eternamente e o quadrado ficava
  // em Conectando. Prazo largo (6 s) e garantia repetida so
  // enquanto nao ha imagem (pool), sem ciclo a cada build.
  bool get mrDead =>
      _createFailed ||
      (!_registered &&
          _createdAt != null &&
          DateTime.now().difference(_createdAt!) >
              const Duration(seconds: 6));
  bool get mrAlive => _registered && _id != null && _id != -1;

  final textureRenderer = TextureRgbaRenderer();

  int get display => _display;

  create(int d, SessionID sessionId, FFI ffi) {
    _display = d;
    _textureKey = bind.getNextTextureKey();
    _sessionId = sessionId;
    _createdAt = DateTime.now();
    _destroyed = false;
    _registered = false;

    textureRenderer.createTexture(_textureKey).then((id) async {
      // Build 29: callback atrasado de textura ja destruida nao
      // ressuscita registro por cima da textura nova.
      if (_destroyed) return;
      _id = id;
      if (id == -1) _createFailed = true;
      if (id != -1) {
        ffi.textureModel.setRgbaTextureId(display: d, id: id);
        final ptr = await textureRenderer.getTexturePtr(_textureKey);
        // Build 28: ptr 0 nao registra nada no nucleo; sem marcar
        // falha, a textura parecia viva e o quadrado ficava em
        // Conectando para sempre.
        if (ptr == 0) {
          _createFailed = true;
          return;
        }
        if (_destroyed) return;
        platformFFI.registerPixelbufferTexture(sessionId, display, ptr);
        _registered = true;
        debugPrint(
            "create pixelbuffer texture: peerId: ${ffi.id} display:$_display, textureId:$id, texturePtr:$ptr");
      }
    }, onError: (err) {
      // Build 28: erro na criacao tambem e falha explicita.
      _createFailed = true;
      debugPrint("Failed to create pixelbuffer texture:$err");
    });
  }

  destroy(bool unregisterTexture, FFI ffi) async {
    _destroyed = true;
    if (!_destroying && _textureKey != -1 && _sessionId != null) {
      _destroying = true;
      if (unregisterTexture) {
        platformFFI.registerPixelbufferTexture(_sessionId!, display, 0);
        // sleep for a while to avoid the texture is used after it's unregistered.
        await Future.delayed(Duration(milliseconds: 100));
      }
      await textureRenderer.closeTexture(_textureKey);
      _textureKey = -1;
      _destroying = false;
      debugPrint(
          "destroy pixelbuffer texture: peerId: ${ffi.id} display:$_display, textureId:$_id");
    }
  }
}

class _GpuTexture {
  int _textureId = -1;
  SessionID? _sessionId;
  final support = bind.mainHasGpuTextureRender();
  bool _destroying = false;
  int _display = 0;
  int? _id;
  int? _output;
  DateTime? _createdAt;
  // Build 27: idem pixelbuffer — output ainda null NAO e textura
  // morta. Era o ciclo destruir/recriar a cada build depois de
  // 3 s: registerGpuTexture(0) derrubava o stream, a primeira
  // imagem nunca pousava e o quad ficava so carregando, pesado.
  bool _createFailed = false;
  bool _registered = false;
  bool _destroyed = false;
  // Build 29: idem pixelbuffer — pendente ha mais de 6 s sem
  // registrar no nucleo e morta e recria na garantia do pool.
  bool get mrDead =>
      support &&
      (_createFailed ||
          (!_registered &&
              _createdAt != null &&
              DateTime.now().difference(_createdAt!) >
                  const Duration(seconds: 6)));
  bool get mrAlive => _registered && _id != null;

  int get display => _display;

  final gpuTextureRenderer = FlutterGpuTextureRenderer();

  _GpuTexture();

  create(int d, SessionID sessionId, FFI ffi) {
    if (support) {
      _sessionId = sessionId;
      _display = d;
      _createdAt = DateTime.now();
      _destroyed = false;
      _registered = false;

      gpuTextureRenderer.registerTexture().then((id) async {
        if (_destroyed) return;
        _id = id;
        if (id == null) _createFailed = true;
        if (id != null) {
          _textureId = id;
          ffi.textureModel.setGpuTextureId(display: d, id: id);
          final output = await gpuTextureRenderer.output(id);
          _output = output;
          if (output != null) {
            if (_destroyed) return;
            platformFFI.registerGpuTexture(sessionId, d, output);
            _registered = true;
          } else {
            // Build 28: id chegou mas output null = nunca registra
            // no nucleo. Antes parecia viva (mrAlive) e nunca
            // recriava: Conectando eterno sem ciclo de destruicao.
            _createFailed = true;
          }
          debugPrint(
              "create gpu texture: peerId: ${ffi.id} display:$_display, textureId:$id, output:$output");
        }
      }, onError: (err) {
        _createFailed = true;
        debugPrint("Failed to register gpu texture:$err");
      });
    }
  }

  destroy(bool unregisterTexture, FFI ffi) async {
    _destroyed = true;
    // must stop texture render, render unregistered texture cause crash
    if (!_destroying && support && _sessionId != null && _textureId != -1) {
      _destroying = true;
      if (unregisterTexture) {
        platformFFI.registerGpuTexture(_sessionId!, _display, 0);
        // sleep for a while to avoid the texture is used after it's unregistered.
        await Future.delayed(Duration(milliseconds: 100));
      }
      await gpuTextureRenderer.unregisterTexture(_textureId);
      _textureId = -1;
      _destroying = false;
      debugPrint(
          "destroy gpu texture: peerId: ${ffi.id} display:$_display, textureId:$_id, output:$_output");
    }
  }
}

class _Control {
  RxInt textureID = (-1).obs;

  int _rgbaTextureId = -1;
  int get rgbaTextureId => _rgbaTextureId;
  int _gpuTextureId = -1;
  int get gpuTextureId => _gpuTextureId;
  bool _isGpuTexture = false;
  bool get isGpuTexture => _isGpuTexture;

  setTextureType({bool gpuTexture = false}) {
    _isGpuTexture = gpuTexture;
    textureID.value = _isGpuTexture ? gpuTextureId : rgbaTextureId;
  }

  setRgbaTextureId(int id) {
    _rgbaTextureId = id;
    textureID.value = _isGpuTexture ? gpuTextureId : rgbaTextureId;
  }

  setGpuTextureId(int id) {
    _gpuTextureId = id;
    textureID.value = _isGpuTexture ? gpuTextureId : rgbaTextureId;
  }
}

class TextureModel {
  final WeakReference<FFI> parent;
  final Map<int, _Control> _control = {};
  final Map<int, _PixelbufferTexture> _pixelbufferRenderTextures = {};
  final Map<int, _GpuTexture> _gpuRenderTextures = {};

  TextureModel(this.parent);

  setTextureType({required int display, required bool gpuTexture}) {
    debugPrint("setTextureType: display=$display, isGpuTexture=$gpuTexture");
    ensureControl(display);
    _control[display]?.setTextureType(gpuTexture: gpuTexture);
    // For versions that do not support multiple displays, the display parameter is always 0, need set type of current display
    final ffi = parent.target;
    if (ffi == null) return;
    if (!ffi.ffiModel.pi.isSupportMultiDisplay) {
      final currentDisplay = CurrentDisplayState.find(ffi.id).value;
      if (currentDisplay != display) {
        debugPrint(
            "setTextureType: currentDisplay=$currentDisplay, isGpuTexture=$gpuTexture");
        ensureControl(currentDisplay);
        _control[currentDisplay]?.setTextureType(gpuTexture: gpuTexture);
      }
    }
  }

  setRgbaTextureId({required int display, required int id}) {
    ensureControl(display);
    _control[display]?.setRgbaTextureId(id);
  }

  setGpuTextureId({required int display, required int id}) {
    ensureControl(display);
    _control[display]?.setGpuTextureId(id);
  }

  RxInt getTextureId(int display) {
    ensureControl(display);
    return _control[display]!.textureID;
  }

  updateCurrentDisplay(int curDisplay) {
    if (isWeb) return;
    final ffi = parent.target;
    if (ffi == null) return;
    tryCreateTexture(int idx) {
      if (!_pixelbufferRenderTextures.containsKey(idx)) {
        final renderTexture = _PixelbufferTexture();
        _pixelbufferRenderTextures[idx] = renderTexture;
        renderTexture.create(idx, ffi.sessionId, ffi);
      }
      if (!_gpuRenderTextures.containsKey(idx)) {
        final renderTexture = _GpuTexture();
        _gpuRenderTextures[idx] = renderTexture;
        renderTexture.create(idx, ffi.sessionId, ffi);
      }
    }

    tryRemoveTexture(int idx) {
      _control.remove(idx);
      if (_pixelbufferRenderTextures.containsKey(idx)) {
        _pixelbufferRenderTextures[idx]!.destroy(true, ffi);
        _pixelbufferRenderTextures.remove(idx);
      }
      if (_gpuRenderTextures.containsKey(idx)) {
        _gpuRenderTextures[idx]!.destroy(true, ffi);
        _gpuRenderTextures.remove(idx);
      }
    }

    if (curDisplay == kAllDisplayValue) {
      final displays = ffi.ffiModel.pi.getCurDisplays();
      for (var i = 0; i < displays.length; i++) {
        tryCreateTexture(i);
      }
    } else {
      tryCreateTexture(curDisplay);
      for (var i = 0; i < ffi.ffiModel.pi.displays.length; i++) {
        if (i != curDisplay) {
          tryRemoveTexture(i);
        }
      }
    }
  }

  /// Build 26: garante textura viva deste monitor. Antes,
  /// updateCurrentDisplay so criava se nao existisse no mapa:
  /// criacao que falhou (id -1/nunca chegou, sessao aquecida sem
  /// widget montado) deixava objeto morto no mapa e reabrir o
  /// quad nunca recriava — quadrado sem telinha para sempre no
  /// notebook/PC, enquanto o celular (rgba, sem textura) abria
  /// vivo. Morta ha mais de 3 s: destroi, tira do mapa e cria
  /// de novo; registrar de novo tambem rearma o aviso de
  /// primeira imagem no nucleo.
  // Build 27: ultima garantia por monitor, para nao repetir
  // trabalho a cada build/chamada (pool + pagina + quadrado
  // chamavam os tres na abertura).
  final Map<int, DateTime> _mrEnsuredAt = {};

  void mrEnsureTexture(int display) {
    if (isWeb) return;
    final ffi = parent.target;
    if (ffi == null) return;
    final pixel = _pixelbufferRenderTextures[display];
    final gpu = _gpuRenderTextures[display];
    // Textura viva ou criando: nao mexe. Destruir/recriar aqui
    // desregistra do nucleo e mata o stream do quadrado.
    // Build 28: cada tipo garante a si mesmo. Antes era OU: pixel
    // falho + gpu criando (ou o contrario) retornava aqui e o tipo
    // falho nunca recriava, mesmo sendo o que o nucleo usa.
    final pixelOk = pixel != null && !pixel.mrDead;
    final gpuOk = gpu != null && !gpu.mrDead;
    if (pixelOk && gpuOk) return;
    final last = _mrEnsuredAt[display];
    if (last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 2)) {
      return;
    }
    _mrEnsuredAt[display] = DateTime.now();
    if (pixel != null && pixel.mrDead) {
      pixel.destroy(true, ffi);
      _pixelbufferRenderTextures.remove(display);
      // Build 28: control guarda o id dos dois tipos; so sai se
      // nenhum tipo vivo/criando resta neste monitor.
      if (!gpuOk) _control.remove(display);
    }
    if (gpu != null && gpu.mrDead) {
      gpu.destroy(true, ffi);
      _gpuRenderTextures.remove(display);
    }
    // Cria so a deste monitor, sem updateCurrentDisplay: ele
    // removia as texturas dos outros monitores a cada chamada.
    if (!_pixelbufferRenderTextures.containsKey(display)) {
      final renderTexture = _PixelbufferTexture();
      _pixelbufferRenderTextures[display] = renderTexture;
      renderTexture.create(display, ffi.sessionId, ffi);
    }
    if (!_gpuRenderTextures.containsKey(display)) {
      final renderTexture = _GpuTexture();
      _gpuRenderTextures[display] = renderTexture;
      renderTexture.create(display, ffi.sessionId, ffi);
    }
  }

  onRemotePageDispose(bool closeSession) async {
    final ffi = parent.target;
    if (ffi == null) return;
    for (final texture in _pixelbufferRenderTextures.values) {
      await texture.destroy(closeSession, ffi);
    }
    for (final texture in _gpuRenderTextures.values) {
      await texture.destroy(closeSession, ffi);
    }
  }

  onViewCameraPageDispose(bool closeSession) async {
    final ffi = parent.target;
    if (ffi == null) return;
    for (final texture in _pixelbufferRenderTextures.values) {
      await texture.destroy(closeSession, ffi);
    }
    for (final texture in _gpuRenderTextures.values) {
      await texture.destroy(closeSession, ffi);
    }
  }

  ensureControl(int display) {
    var ctl = _control[display];
    if (ctl == null) {
      ctl = _Control();
      _control[display] = ctl;
    }
  }
}
