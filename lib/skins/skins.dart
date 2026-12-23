import '../ui/core/skin.dart';
import 'christmas/christmas.dart';

/// Every skin the app offers, in the order settings shows them. A skin is a
/// folder beside this file with its pictures in a folder of `assets/skins`,
/// which `pubspec.yaml` names. Listing it here is all the code needs, and
/// nothing else may import it.
final skins = <SkinLook>[christmas];
