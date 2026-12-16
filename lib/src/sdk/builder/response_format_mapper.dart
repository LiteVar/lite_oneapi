import 'package:dart_openai_sdk/dart_openai_sdk.dart'
    show ObjectSchemaExtension;
import 'package:ovo/ovo.dart' as ovo;

class LiteOneApiResponseFormatMapper {
  const LiteOneApiResponseFormatMapper._();

  static Object? map(Object? responseFormat) {
    if (responseFormat == null) {
      return null;
    }
    if (responseFormat is ovo.Object) {
      return responseFormat.formatJsonData();
    }
    return responseFormat;
  }
}
