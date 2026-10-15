/// Preserves user expressions and only normalizes the documented quoted alias
/// form `namespace:"first | alias"`. Bare pipes/extra colons stay literal.
String normalizeEhSearchAliases(String keyword) => keyword.replaceAllMapped(
      RegExp(r'''([a-zA-Z]+):(["'])([^"']* \| [^"']*)\2'''),
      (match) => '${match[1]}:"${match[3]!.split(' | ').first}\$"',
    );

Uri buildEhSearchUri(String base, String keyword,
        {int? fCats,
        int? startPages,
        int? endPages,
        int? minStars,
        int? expunged}) =>
    Uri.parse(base).replace(path: '/', queryParameters: {
      'f_search': normalizeEhSearchAliases(keyword),
      if (fCats != null) 'f_cats': '$fCats',
      if (startPages != null) 'f_spf': '$startPages',
      if (endPages != null) 'f_spt': '$endPages',
      if (minStars != null) 'f_srdd': '$minStars',
      if (expunged == 1) 'f_sh': 'on',
    });
