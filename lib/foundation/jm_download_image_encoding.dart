/// Download storage only. Reader/cache restoration keeps its lossless default.
const jmDownloadImageEncodingSettingIndex = 172;

enum JmDownloadImageEncoding {
  losslessPng('png-lossless'),
  legacyJpeg('jpeg-original100');

  const JmDownloadImageEncoding(this.value);
  final String value;

  static JmDownloadImageEncoding parse(Object? value) =>
      value == legacyJpeg.value ? legacyJpeg : losslessPng;
}

String normalizeJmDownloadImageEncoding(Object? value) =>
    JmDownloadImageEncoding.parse(value).value;

JmDownloadImageEncoding readJmDownloadImageEncoding(List<String> settings) =>
    JmDownloadImageEncoding.parse(
        settings.length > jmDownloadImageEncodingSettingIndex
            ? settings[jmDownloadImageEncodingSettingIndex]
            : null);
