import 'package:cupertino_ui/cupertino_ui.dart';

/// Returns [Duration.zero] when macOS "Reduce Motion" is enabled
/// ([MediaQuery.disableAnimationsOf]), otherwise [normal].
Duration adaptiveDuration(BuildContext context, Duration normal) {
  return MediaQuery.disableAnimationsOf(context) ? Duration.zero : normal;
}

/// Returns true when macOS "Increase Contrast" is enabled
/// ([MediaQuery.highContrastOf]).
bool isHighContrast(BuildContext context) {
  return MediaQuery.highContrastOf(context);
}
