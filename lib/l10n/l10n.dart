import 'package:material_ui/material_ui.dart'
    show BuildContext, GlobalMaterialLocalizations, LocalizationsDelegate;
import 'package:mneme/l10n/gen/app_localizations.dart';

export 'package:mneme/l10n/gen/app_localizations.dart';

/// Localizations delegates combining [AppLocalizations.delegate] with the
/// `material_ui` Material, Cupertino, and Widgets delegates.
const List<LocalizationsDelegate<dynamic>> appLocalizationsDelegates =
    <LocalizationsDelegate<dynamic>>[
      AppLocalizations.delegate,
      ...GlobalMaterialLocalizations.delegates,
    ];

extension AppLocalizationsX on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);
}
