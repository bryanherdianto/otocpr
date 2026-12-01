import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/local_ai_engine.dart';
import '../services/local_ai_references.dart';
import '../theme/app_theme.dart';

class LocalAiChatScreen extends StatefulWidget {
  const LocalAiChatScreen({super.key, this.engine});

  final LocalAiEngine? engine;

  @override
  State<LocalAiChatScreen> createState() => _LocalAiChatScreenState();
}

class _LocalAiChatScreenState extends State<LocalAiChatScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _messages = <_ChatMessage>[];
  late final LocalAiEngine _engine = widget.engine ?? GemmaLocalAiEngine();
  bool _checking = true;
  bool _ready = false;
  bool _importing = false;
  bool _generating = false;
  bool _stopping = false;
  bool _scrollScheduled = false;
  String? _message;
  String? _previousQuestion;

  @override
  void initState() {
    super.initState();
    unawaited(_checkModel());
  }

  Future<void> _checkModel() async {
    try {
      final ready = await _engine.hasModel();
      if (!mounted) return;
      setState(() {
        _ready = ready;
        _checking = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _message = _readableError(error, 'Status model tidak dapat diperiksa.');
      });
    }
  }

  Future<void> _importModel() async {
    if (_importing || _generating) return;
    setState(() {
      _message = null;
      _importing = true;
    });
    try {
      final imported = await _engine.importModel();
      if (!mounted) return;
      if (imported) setState(() => _ready = true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _message = _readableError(error, 'Impor model gagal.'));
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _send(String text) async {
    final question = text.trim();
    if (question.isEmpty || _generating || _importing) return;

    if (isEmergencyQuestion(question)) {
      setState(() {
        _messages.add(_ChatMessage(question, isUser: true));
        _messages.add(
          const _ChatMessage(emergencyAnswer, references: [emergencyReference]),
        );
        _input.clear();
      });
      _revealLatest(force: true);
      return;
    }
    if (!_ready) return;

    final references = retrieveLocalAiReferences(
      question,
      previousQuestion: _previousQuestion,
    );
    final prompt = buildLocalAiPrompt(
      question,
      references,
      previousQuestion: _previousQuestion,
    );
    setState(() {
      _message = null;
      _generating = true;
      _messages.add(_ChatMessage(question, isUser: true));
      _messages.add(_ChatMessage('', references: references));
      _input.clear();
    });
    _revealLatest(force: true);

    final reply = StringBuffer();
    try {
      await for (final text in _engine.generate(prompt)) {
        if (!mounted) break;
        reply.write(text);
        setState(
          () => _messages.last = _ChatMessage(
            reply.toString(),
            references: references,
          ),
        );
        _revealLatest();
      }
      if (!mounted) return;
      if (reply.toString().trim().isEmpty) {
        setState(
          () => _messages.last = _ChatMessage(
            _stopping
                ? 'Jawaban dihentikan.'
                : 'Model tidak menghasilkan jawaban. Coba pertanyaan yang lebih singkat.',
          ),
        );
      } else if (!_stopping) {
        _previousQuestion = question;
      }
    } catch (error) {
      if (!mounted) return;
      final status = _stopping
          ? 'Jawaban dihentikan.'
          : _readableError(
              error,
              'Model tidak bisa menjawab. Coba impor ulang file atau tutup aplikasi lain.',
            );
      setState(
        () => _messages.last = _ChatMessage(
          reply.isEmpty ? status : '$reply\n\n$status',
          references: reply.isEmpty ? const [] : references,
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _generating = false;
          _stopping = false;
        });
        _revealLatest();
      }
    }
  }

  Future<void> _stop() async {
    setState(() => _stopping = true);
    try {
      await _engine.stop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _stopping = false;
        _message = _readableError(error, 'Sesi belum bisa dihentikan.');
      });
    }
  }

  String _readableError(Object error, String fallback) {
    debugPrint('Local AI: $error');
    if (error is FormatException) return error.message;
    if (error is PlatformException && error.message != null) {
      return error.message!;
    }
    return fallback;
  }

  void _revealLatest({bool force = false}) {
    if (_scrollScheduled) return;
    if (!force && _scroll.hasClients && _scroll.position.extentAfter > 100) {
      return;
    }
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (mounted && _scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  void _showReferences(List<LocalAiReference> references) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF171324),
      builder: (context) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: 0.75,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Rujukan',
                      style: AppTypography.sans(
                        fontSize: 21,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Tutup rujukan',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              for (final reference in references) ...[
                const SizedBox(height: 16),
                Text(
                  '[${reference.id}] ${reference.title}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 5),
                Text(
                  reference.summary,
                  style: const TextStyle(color: AppColors.gray, height: 1.45),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    label: const Text('Buka sumber'),
                    onPressed: () async {
                      final url = Uri.parse(reference.url);
                      var opened = false;
                      try {
                        opened = await launchUrl(
                          url,
                          mode: LaunchMode.externalApplication,
                        );
                      } catch (error) {
                        debugPrint('Local AI reference: $error');
                      }
                      if (opened || !context.mounted) return;
                      await Clipboard.setData(
                        ClipboardData(text: reference.url),
                      );
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Tautan disalin.')),
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    unawaited(
      _engine.close().catchError((Object error) {
        debugPrint('Local AI shutdown: $error');
      }),
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppColors.background,
      child: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Local AI Chat',
                      style: AppTypography.sans(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Rujukan',
                    onPressed: () => _showReferences(localAiReferences),
                    icon: const Icon(Icons.menu_book_rounded),
                  ),
                  if (_engine.supported)
                    IconButton(
                      tooltip: 'Impor model',
                      onPressed: _importing || _generating || _checking
                          ? null
                          : _importModel,
                      icon: const Icon(Icons.folder_open_rounded),
                    ),
                  if (_messages.isNotEmpty)
                    IconButton(
                      tooltip: 'Chat baru',
                      onPressed: _generating || _importing
                          ? null
                          : () => setState(() {
                              _messages.clear();
                              _previousQuestion = null;
                              _message = null;
                            }),
                      icon: const Icon(Icons.add_comment_outlined),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                'Untuk edukasi dan pengujian prototipe. Untuk darurat medis di Indonesia, telepon 119.',
                style: AppTypography.sans(color: AppColors.gray, fontSize: 12),
              ),
            ),
            const Divider(height: 1, color: Color(0xFF292333)),
            Expanded(
              child: ListView.builder(
                controller: _scroll,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 16,
                ),
                itemCount: _messages.isEmpty ? 1 : _messages.length,
                itemBuilder: (context, index) =>
                    _messages.isEmpty ? _intro() : _bubble(_messages[index]),
              ),
            ),
            if (_importing || _generating)
              const LinearProgressIndicator(minHeight: 2),
            if (_message != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  _message!,
                  style: const TextStyle(color: Colors.amberAccent),
                ),
              ),
            if (_ready && !_importing)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _input,
                        enabled: !_generating,
                        maxLength: 900,
                        textInputAction: TextInputAction.send,
                        onSubmitted: _send,
                        minLines: 1,
                        maxLines: 4,
                        decoration: InputDecoration(
                          hintText: 'Tanya tentang OtoCPR atau CPR pediatrik…',
                          counterText: '',
                          filled: true,
                          fillColor: const Color(0xFF191528),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton.filled(
                      tooltip: _generating ? 'Hentikan jawaban' : 'Kirim',
                      onPressed: _generating
                          ? (_stopping ? null : _stop)
                          : () => _send(_input.text),
                      icon: Icon(
                        _generating
                            ? Icons.stop_rounded
                            : Icons.arrow_upward_rounded,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _intro() {
    if (_checking) {
      return const Center(child: CircularProgressIndicator());
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!_ready) ...[
          Text(
            _importing
                ? 'Menyalin model ke penyimpanan aplikasi…'
                : _engine.supported
                ? 'Impor Gemma 4 untuk mulai'
                : 'Inferensi lokal tidak tersedia di platform ini.',
            style: AppTypography.sans(
              fontSize: 19,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Pilih file gemma-4-text-only.litertlm (2,26 GB). Setelah diimpor, model menjawab tanpa internet.',
            style: TextStyle(color: AppColors.gray),
          ),
          if (_engine.supported) ...[
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _importing ? null : _importModel,
              label: const Text('Pilih file model'),
              icon: const Icon(Icons.folder_open_rounded),
            ),
          ],
        ] else ...[
          Text(
            'Tanya Gemma 4',
            style: AppTypography.sans(
              fontSize: 19,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Model dan konteks rujukan berjalan di perangkat ini.',
            style: TextStyle(color: AppColors.gray),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              for (final question in const [
                'Apa saja data telemetry OtoCPR?',
                'Apa perbedaan Pediatric BLS dan resusitasi neonatal?',
                'Bagaimana membaca nilai HX711?',
              ])
                ActionChip(
                  label: Text(question),
                  onPressed: _importing || _generating
                      ? null
                      : () => _send(question),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _bubble(_ChatMessage message) {
    return Align(
      alignment: message.isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 630),
        margin: EdgeInsets.only(
          bottom: 12,
          left: message.isUser ? 24 : 0,
          right: message.isUser ? 0 : 24,
        ),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: message.isUser
              ? const Color(0xFF362450)
              : const Color(0xFF1D192C),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(
              message.text.isEmpty ? 'Menyiapkan jawaban…' : message.text,
              style: const TextStyle(height: 1.45),
            ),
            if (message.text.isNotEmpty && message.references.isNotEmpty)
              TextButton.icon(
                onPressed: () => _showReferences(message.references),
                icon: const Icon(Icons.menu_book_outlined, size: 17),
                label: Text('Rujukan (${message.references.length})'),
              ),
          ],
        ),
      ),
    );
  }
}

class _ChatMessage {
  final String text;
  final bool isUser;
  final List<LocalAiReference> references;

  const _ChatMessage(
    this.text, {
    this.isUser = false,
    this.references = const [],
  });
}
