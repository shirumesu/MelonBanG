extension WebAddress on Uri {
  /// Links from feeds, posts and source rules must pass this before they open:
  /// the system hands any other scheme (file://, custom protocols) to whatever
  /// program claims it.
  bool get isWebAddress =>
      (isScheme('http') || isScheme('https')) && host.isNotEmpty;
}
