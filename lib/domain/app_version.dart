/// The app's versions and what each release changed.
library;

/// `major.minor.patch[-prerelease]`, ordered by Semantic Versioning 2.0.
class SemanticVersion implements Comparable<SemanticVersion> {
  const SemanticVersion._(this.text, this.core, this.identifiers);
  final String text;
  final List<int> core;
  final List<String> identifiers;
  bool get prerelease => identifiers.isNotEmpty;

  static final _pattern = RegExp(
    r'^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$',
  );

  static SemanticVersion? tryParse(String text) {
    final match = _pattern.firstMatch(text);
    if (match == null) return null;
    return SemanticVersion._(text.split('+').first, [
      for (var i = 1; i <= 3; i++) int.parse(match[i]!),
    ], match[4]?.split('.') ?? const []);
  }

  static SemanticVersion parse(String text) =>
      tryParse(text) ?? (throw FormatException('无效的版本号', text));

  @override
  int compareTo(SemanticVersion other) {
    for (var i = 0; i < 3; i++) {
      if (core[i] != other.core[i]) return core[i].compareTo(other.core[i]);
    }
    if (prerelease != other.prerelease) return prerelease ? -1 : 1;
    for (var i = 0; i < identifiers.length; i++) {
      if (i >= other.identifiers.length) return 1;
      final a = identifiers[i];
      final b = other.identifiers[i];
      final x = int.tryParse(a);
      final y = int.tryParse(b);
      final order = x != null && y != null
          ? x.compareTo(y)
          : x != null
          ? -1
          : y != null
          ? 1
          : a.compareTo(b);
      if (order != 0) return order;
    }
    return identifiers.length.compareTo(other.identifiers.length);
  }

  @override
  String toString() => text;
}

/// CHANGELOG.md: the heading `# MelonBanG <version>`, then one
/// `## <version>` section per release of the current cycle, newest first,
/// each with `### 功能`, `### 优化` and `### 修复`; `## Unreleased` sits on
/// top while changes wait for a release. Release CI checks this shape
/// before publishing.
class Changelog {
  Changelog._(this.sections);

  factory Changelog.parse(String text) => Changelog._([
    for (final part in text.split(RegExp('^(?=## )', multiLine: true)).skip(1))
      ChangelogSection._parse(part),
  ]);

  final List<ChangelogSection> sections;

  /// The sections of the releases after [after] up to [through], newest
  /// first, as Markdown.
  String notes({SemanticVersion? after, required SemanticVersion through}) => [
    for (final section in sections)
      if (section.version case final version?
          when version.compareTo(through) <= 0 &&
              (after == null || version.compareTo(after) > 0))
        section.text,
  ].join('\n\n');
}

class ChangelogSection {
  const ChangelogSection._(this.version, this.text);

  factory ChangelogSection._parse(String text) {
    final end = text.indexOf('\n');
    final heading = text.substring(3, end < 0 ? null : end).trim();
    final version = heading == unreleased
        ? null
        : SemanticVersion.tryParse(heading) ??
              (throw FormatException('更新日志的分段标题不是版本号', heading));
    return ChangelogSection._(version, text.trim());
  }

  static const unreleased = 'Unreleased';

  /// Null for the changes not released yet.
  final SemanticVersion? version;

  /// The section as Markdown, its `## ` heading included.
  final String text;
}
