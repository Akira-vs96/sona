import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sona/core/audio/stream_diagnostics_log.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sona/core/models/sona_models.dart';
import 'package:sona/core/platform/android_media_store.dart';
import 'package:sona/core/platform/android_permissions.dart';
import 'package:sona/core/providers/sona_providers.dart';
import 'package:sona/core/theme/sona_theme.dart';
import 'package:sona/l10n/app_localizations.dart';
import 'package:sona/core/update/app_updater.dart';
import 'package:sona/core/utils/ru_plurals.dart';
import 'package:sona/shared/widgets/eq_panel.dart';
import 'package:sona/shared/widgets/multi_select_bar.dart';
import 'package:sona/shared/widgets/playlist_import_dialog.dart';
import 'package:sona/shared/widgets/sona_artwork.dart';
import 'package:sona/shared/widgets/studio_badges.dart';
import 'package:sona/shared/widgets/track_context_menu.dart';
import 'package:sona/shared/widgets/update_banner.dart';


part 'mobile_home_screen.dart';
part 'mobile_search_screen.dart';
part 'mobile_library_screen.dart';
part 'mobile_detail_screens.dart';
part 'mobile_settings_screen.dart';
