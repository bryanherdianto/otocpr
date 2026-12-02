import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_edge_ai_litertlm/flutter_edge_ai_litertlm.dart';

import 'local_ai_model_storage.dart';
import 'local_ai_references.dart';

abstract interface class LocalAiEngine {
  bool get supported;
  Future<bool> hasModel();
  Future<bool> importModel();
  Stream<String> generate(String prompt);
  Future<void> stop();
  Future<void> close();
}

class GemmaLocalAiEngine implements LocalAiEngine {
  InferenceModel? _model;
  InferenceChat? _chat;
  Future<void>? _initialize;
  Future<void>? _generation;
  bool _disposed = false;
  bool _stopRequested = false;

  @override
  bool get supported =>
      !kIsWeb &&
      const {
        TargetPlatform.android,
        TargetPlatform.windows,
        TargetPlatform.macOS,
        TargetPlatform.linux,
        TargetPlatform.iOS,
      }.contains(defaultTargetPlatform);

  @override
  Future<bool> hasModel() async =>
      supported && await installedModelPath() != null;

  @override
  Future<bool> importModel() async {
    if (!supported) return false;
    await _releaseModel();
    return pickAndImportLocalAiModel();
  }

  Future<InferenceModel> _load() async {
    final loaded = _model;
    if (loaded != null) return loaded;
    final path = await installedModelPath();
    if (path == null) throw StateError('Model Gemma 4 belum diimpor.');

    await (_initialize ??= _initializeRuntime());
    await FlutterEdgeAi.installModel(
      modelType: ModelType.gemma4,
      fileType: ModelFileType.litertlm,
    ).fromFile(path).install();
    final model = await FlutterEdgeAi.getActiveModel(
      maxTokens: 2048,
      preferredBackend: PreferredBackend.cpu,
      supportImage: false,
      supportAudio: false,
      enableSpeculativeDecoding: false,
    );
    _model = model;
    return model;
  }

  Future<void> _initializeRuntime() async {
    try {
      await FlutterEdgeAi.initialize(
        inferenceEngines: const [LiteRtLmEngine()],
      );
    } catch (_) {
      _initialize = null;
      rethrow;
    }
  }

  @override
  Stream<String> generate(String prompt) async* {
    if (_disposed || _generation != null) {
      throw StateError('Sesi model sedang dipakai.');
    }
    _stopRequested = false;
    final finished = Completer<void>();
    _generation = finished.future;
    try {
      final model = await _load();
      if (_disposed || _stopRequested) return;
      final chat = await model.openChat(
        modelType: ModelType.gemma4,
        systemInstruction: localAiSystemInstruction,
        temperature: 0.2,
        maxOutputTokens: 360,
        enableThinking: false,
      );
      _chat = chat;
      try {
        if (_disposed || _stopRequested) return;
        await chat.addQueryChunk(Message.text(text: prompt, isUser: true));
        await for (final part in chat.generateChatResponseAsync()) {
          if (_disposed || _stopRequested) break;
          if (part is TextResponse && part.token.isNotEmpty) yield part.token;
        }
      } finally {
        _chat = null;
        await chat.close();
      }
    } finally {
      _generation = null;
      finished.complete();
    }
  }

  @override
  Future<void> stop() async {
    _stopRequested = true;
    await _chat?.stopGeneration();
  }

  Future<void> _releaseModel() async {
    final model = _model;
    _model = null;
    if (model != null) await model.close();
  }

  @override
  Future<void> close() async {
    _disposed = true;
    try {
      await stop();
    } finally {
      await _generation;
      await _releaseModel();
    }
  }
}
