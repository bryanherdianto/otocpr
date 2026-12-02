import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

const _modelName = 'gemma-4-text-only.litertlm';
const _androidImporter = MethodChannel('otocpr/local_ai_model');
const _magic = 'LITERTLM';

Future<File> _installedFile() async {
  final storage = await getApplicationSupportDirectory();
  return File.fromUri(storage.uri.resolve('local-ai/$_modelName'));
}

Future<String?> installedModelPath() async {
  final file = await _installedFile();
  return await file.exists() ? file.path : null;
}

Future<bool> pickAndImportLocalAiModel() async {
  if (Platform.isAndroid) {
    return await _androidImporter.invokeMethod<bool>('importModel') ?? false;
  }
  final selected = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(label: 'LiteRT-LM', extensions: ['litertlm']),
    ],
  );
  if (selected == null) return false;
  return importLocalAiModelFile(selected.path);
}

Future<bool> importLocalAiModelFile(String path) async {
  final source = File(path);
  final handle = await source.open();
  try {
    final header = await handle.read(_magic.length);
    if (ascii.decode(header, allowInvalid: true) != _magic) {
      throw const FormatException('File bukan model LiteRT-LM yang valid.');
    }
  } finally {
    await handle.close();
  }

  final target = await _installedFile();
  if (await target.exists() &&
      await FileSystemEntity.identical(path, target.path)) {
    return true;
  }
  await target.parent.create(recursive: true);
  final partial = File('${target.path}.partial');
  try {
    await source.openRead().pipe(partial.openWrite());
    if (await partial.length() != await source.length()) {
      throw const FileSystemException('Salinan model tidak lengkap.');
    }
    await partial.rename(target.path);
    return true;
  } finally {
    if (await partial.exists()) await partial.delete();
  }
}
