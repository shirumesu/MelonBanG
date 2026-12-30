import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'cancellation.dart';
import 'error_message.dart';

/// How much a log entry matters; [label] is its name in the file.
enum LogLevel {
  /// Something the app did, such as starting.
  info('信息'),

  /// A failure the app went on from without telling the user.
  warning('提醒'),

  /// A failure the user was told of, or that nothing handled.
  error('错误');

  const LogLevel(this.label);
  final String label;
}

/// What happened at [time] in one line, and in [detail] what the interface
/// leaves out: the raw error and where in the code it came from.
class LogEntry {
  const LogEntry(this.time, this.level, this.text, [this.detail = '']);
  final DateTime time;
  final LogLevel level;
  final String text;
  final String detail;

  static const _indent = '    ';
  static final _header = RegExp(
    r'^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3}) '
    '(${LogLevel.values.map((level) => level.label).join('|')}) (.*)\$',
  );

  /// The entry as the file holds it, each line of [detail] indented.
  @override
  String toString() => [
    '${'$time'.substring(0, 23)} ${level.label} $text',
    if (detail.isNotEmpty)
      for (final line in const LineSplitter().convert(detail)) '$_indent$line',
  ].join('\n');

  /// The entries [text] holds, as [toString] wrote them.
  static List<LogEntry> parse(String text) {
    final entries = <LogEntry>[];
    RegExpMatch? header;
    final detail = <String>[];
    void end() {
      if (header case final match?) {
        entries.add(
          LogEntry(
            DateTime.parse(match[1]!),
            LogLevel.values.firstWhere((level) => level.label == match[2]),
            match[3]!,
            detail.join('\n'),
          ),
        );
      }
      detail.clear();
    }

    for (final line in const LineSplitter().convert(text)) {
      if (_header.firstMatch(line) case final match?) {
        end();
        header = match;
      } else {
        detail.add(
          line.startsWith(_indent) ? line.substring(_indent.length) : line,
        );
      }
    }
    end();
    return entries;
  }
}

/// The app's log. Code all over the app writes to it, some of it before any
/// service exists, so it is one object for the process.
final appLog = AppLog();

/// Keeps what went wrong in two text files, the newer one [_fileLimit] long
/// at most, without anything that signs in to an account.
///
/// What a failure means goes to the user as [errorMessage] says it; what it
/// was in technical terms goes here only.
class AppLog {
  static const int _fileLimit = 512 * 1024;
  static const _name = 'melonbang.log';
  static const _olderName = 'melonbang.old.log';

  /// How long the same entry again is only counted: a failure in every frame
  /// or every retry would push out all others.
  static const _quiet = Duration(minutes: 1);

  /// How many entries are remembered for that: a count is told when its
  /// entry comes again, which it may never do.
  static const _recentLimit = 1000;
  static const _stackLines = 24;
  static const _unsavedLimit = 200;

  /// Latin text and numbers stand apart from the Chinese after them.
  static final _endsPlain = RegExp(r'[!-~]$');

  /// Where the files are, null until [open].
  String? get folder => _folder;
  String? _folder;

  /// Why entries do not reach the file; null while they do. They are kept in
  /// memory then, with what the system said among them.
  String? get issue => _folder == null ? '还没有找到数据文件夹' : _issue;
  String? _issue;

  final _unsaved = <LogEntry>[];
  final Map<String, ({DateTime at, int skipped})> _recent = {};

  /// Saves entries in [folder] from now on, first those made before.
  void open(String folder) {
    _folder = folder;
    _save();
  }

  /// Records what the app did.
  void note(String text, [String detail = '']) =>
      _add(LogLevel.info, text, detail);

  /// Records a failure known only by the words a library gave it, such as a
  /// line of mpv's.
  void warn(String text, [String detail = '']) =>
      _add(LogLevel.warning, text, detail);

  /// Records that [doing], such as 读取弹幕, failed with [error] and the user
  /// is told; returns what to tell them.
  String failed(String doing, Object error, [StackTrace? stack]) =>
      record(LogLevel.error, doing, error, stack: stack);

  /// Records that [doing] failed with [error], which the user is not told of
  /// because the app does without it.
  void ignored(String doing, Object error, [StackTrace? stack]) =>
      record(LogLevel.warning, doing, error, stack: stack);

  /// Records at [level] that [doing] failed with [error], with [more] about
  /// it in the detail; returns what to tell the user. A request given up on
  /// purpose is no failure.
  String record(
    LogLevel level,
    String doing,
    Object error, {
    StackTrace? stack,
    String? more,
  }) {
    final message = errorMessage(error);
    if (error is! RequestCancelled && error is! http.RequestAbortedException) {
      final gap = _endsPlain.hasMatch(doing) ? ' ' : '';
      _add(level, '$doing$gap失败：$message', _describe(error, more, stack));
    }
    return message;
  }

  void _add(LogLevel level, String text, String detail) {
    final line = redact(text).replaceAll(RegExp(r'\s*\n\s*'), ' ');
    final rest = redact(detail).trimRight();
    final now = DateTime.now();
    final key = '$line\n${rest.split('\n').first}';
    final last = _recent[key];
    if (last != null && now.difference(last.at) < _quiet) {
      _recent[key] = (at: last.at, skipped: last.skipped + 1);
      return;
    }
    _recent
      ..remove(key)
      ..removeWhere(
        (_, seen) => seen.skipped == 0 && now.difference(seen.at) >= _quiet,
      )
      ..[key] = (at: now, skipped: 0);
    if (_recent.length > _recentLimit) _recent.remove(_recent.keys.first);
    final again = last == null || last.skipped == 0
        ? ''
        : '（此前又出现 ${last.skipped} 次）';
    _unsaved.add(LogEntry(now, level, '$line$again', rest));
    _save();
  }

  /// Written at once and in place, so that the entry is there even when the
  /// app goes down right after.
  void _save() {
    final folder = _folder;
    if (_unsaved.isEmpty) return;
    try {
      if (folder != null) {
        final file = File(p.join(folder, _name));
        if (!file.existsSync()) {
          file.parent.createSync(recursive: true);
        } else if (file.lengthSync() > _fileLimit) {
          file.renameSync(p.join(folder, _olderName));
        }
        file.writeAsStringSync(
          '${_unsaved.join('\n')}\n',
          mode: FileMode.append,
        );
        _unsaved.clear();
        _issue = null;
      }
    } on FileSystemException catch (error, stack) {
      final issue = errorMessage(error);
      if (_issue == null) {
        _unsaved.add(
          LogEntry(
            DateTime.now(),
            LogLevel.error,
            '写入软件日志失败：$issue',
            redact(_describe(error, null, stack)),
          ),
        );
      }
      _issue = issue;
    }
    if (_unsaved.length > _unsavedLimit) _unsaved.removeAt(0);
  }

  /// Every entry there is, the latest first.
  List<LogEntry> read() {
    final text = StringBuffer();
    for (final file in _files) {
      if (!file.existsSync()) continue;
      text.write(utf8.decode(file.readAsBytesSync(), allowMalformed: true));
    }
    return [...LogEntry.parse('$text'), ..._unsaved].reversed.toList();
  }

  /// What the entries take, or those before [before].
  int usage({DateTime? before}) {
    var bytes = 0;
    for (final entry in read()) {
      if (before == null || entry.time.isBefore(before)) {
        bytes += utf8.encode('$entry\n').length;
      }
    }
    return bytes;
  }

  /// Removes what [usage] counts.
  void clear({DateTime? before}) {
    final kept = [
      if (before != null)
        for (final entry in read().reversed)
          if (!entry.time.isBefore(before)) entry,
    ];
    for (final file in _files) {
      if (file.existsSync()) file.deleteSync();
    }
    _recent.clear();
    _unsaved
      ..clear()
      ..addAll(kept);
    _save();
  }

  /// The older file first.
  List<File> get _files => [
    if (_folder case final folder?)
      for (final name in const [_olderName, _name]) File(p.join(folder, name)),
  ];

  static String _describe(Object error, String? more, StackTrace? stack) {
    if (error is String) return more ?? '';
    final type = '${error.runtimeType}';
    final text = '$error';
    // Only an Error keeps where it was thrown.
    final trace = stack ?? (error is Error ? error.stackTrace : null);
    return [
      if (text.startsWith(type)) text else '$type: $text',
      ?more,
      if (trace != null)
        ...const LineSplitter()
            .convert('$trace')
            .where(
              (line) =>
                  line.isNotEmpty &&
                  !line.contains('(dart:async') &&
                  line != '<asynchronous suspension>',
            )
            .take(_stackLines),
    ].join('\n');
  }

  static final String? _home =
      Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'];
  static final _magnet = RegExp(r'magnet:\?\S*?(btih:\w+)\S*');
  static final _query = RegExp(r'''\?[\w%.~\-\[\]]+=[^\s"'<>（）)]*''');
  static final _userInfo = RegExp(r'://[^\s/@]+@');
  static final _bearer = RegExp(
    r'\b(Bearer|Basic)\s+\S+',
    caseSensitive: false,
  );
  static final _secret = RegExp(
    r'''((?:access_?|refresh_?|captcha_?)?token|passw(?:or)?d|secret|cookie|'''
    r'''sessdata|bili_jct|authorization)(["']?\s*[:=]\s*["']?)[^\s"',;&}]+''',
    caseSensitive: false,
  );

  /// [text] without what signs in to an account, what a web address asks
  /// for, and the user's name in a path: a log gets sent to others.
  static String redact(String text) {
    var safe = text
        .replaceAllMapped(_magnet, (match) => 'magnet:${match[1]}')
        .replaceAll(_query, '?…')
        .replaceAll(_userInfo, '://…@')
        .replaceAllMapped(_bearer, (match) => '${match[1]} …')
        .replaceAllMapped(_secret, (match) => '${match[1]}${match[2]}…');
    if (_home case final home? when home.length > 1) {
      safe = safe.replaceAll(home, '~');
    }
    return safe;
  }
}
