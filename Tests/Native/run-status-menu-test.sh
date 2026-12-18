#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
source "$root/Tests/Native/common.sh"
build_cached_probe "status-menu" -D PISA_STATUS_MENU_PROBE -- \
  "$root/Sources/PisaCore/AppAppearance.swift" \
  "$root/Sources/PisaCore/Localization.swift" \
  "$root/Sources/PisaCore/Models.swift" \
  "$root/Sources/PisaCore/MeetingTitles.swift" \
  "$root/Sources/PisaCore/LiveTranscriptionSchedule.swift" \
  "$root/Sources/Pisa/Appearance.swift" \
  "$root/Sources/Pisa/AppTypography.swift" \
  "$root/Sources/Pisa/LocalizationHelpers.swift" \
  "$root/Sources/Pisa/ScreenTypography.swift" \
  "$root/Sources/Pisa/SlimScrollbars.swift" \
  "$root/Sources/Pisa/LaunchAtLogin.swift" \
  "$root/Sources/Pisa/StatusBarController.swift" \
  "$root/Tests/Native/StatusBarMenuProbe.swift"
"$PROBE_BINARY" "$@"
