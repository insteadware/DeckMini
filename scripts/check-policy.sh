#!/bin/bash
# Static policy check: fails if source or the built binary contains APIs DeckMini forbids
# (network clients, shell/process execution, input simulation, Accessibility, audio recording,
# plugin loading, telemetry), or if the app gained other entitlements, or lost the hardened runtime or Enhanced Security.
# build-app.sh runs it on every build:  scripts/check-policy.sh [path/to/DeckMini binary]
#
# A pattern check catches mistakes, not someone hiding a call on purpose. The binary's imported
# symbols are the stronger half: they show what is linked however the source is written.
set -uo pipefail
cd "$(dirname "$0")/.."
fail=0
bad() { echo "✗ $1"; fail=1; }
ok() { echo "✓ $1"; }

[[ -d Sources/DeckCore && -d Sources/DeckHID && -d Sources/DeckMac ]] || { bad "Sources not found"; exit 1; }

# All our sources.
PATTERN='URLSession|NWConnection|NWListener|CFSocket|CFStream|getaddrinfo|import (Network|WebKit|AVFoundation|AVFAudio|Speech)\b|WKWebView|contentsOf: *URL\(string|[^.[:alnum:]](socket|connect)\(|Darwin\.(socket|connect|system)'
PATTERN+='|\bProcess\b *(\(|\.)|NSTask|NSUser(Unix|AppleScript|Automator)?(Task|ScriptTask)|posix_spawn|execv|[^.[:alnum:]]system\(|popen|NSAppleScript|OSAScript|NSAppleEventDescriptor'
PATTERN+='|CGEvent|AXUIElement|AXIsProcessTrusted|addGlobalMonitorForEvents|IOHIDRequestAccess'
PATTERN+='|AVAudioRecorder|AVCapture|AudioDeviceCreateIOProcID|AudioQueueNewInput'
PATTERN+='|dlopen|NSBundle\(path|Bundle\((path|url):.*\.load|SMAppService|SMJobBless|AuthorizationCreate|Sparkle|Firebase|Crashlytics|Sentry|Analytics|Telemetry'
if grep -rnE "$PATTERN" Sources --include='*.swift' --include='*.m' --include='*.mm' --include='*.c' --include='*.h'; then
  bad "forbidden API referenced in sources (see above)"
else
  ok "sources: no network, process, input, recording, plugin or telemetry APIs"
fi

BIN="${1:-dist/DeckMini.app/Contents/MacOS/DeckMini}"
if [[ ! -f "$BIN" ]]; then
  [[ $# -gt 0 ]] && { bad "binary not found: $BIN"; exit 1; }
  echo "(binary not built; skipped binary checks)"
  exit $fail
fi

# Library lines are indented; the others are headers, one per architecture in a universal binary.
if ! LIBS="$(otool -L "$BIN" 2>/dev/null | awk '/^[[:space:]]/ {print $1}')" || [[ -z "$LIBS" ]]; then
  bad "could not read the binary's libraries"
else
  # Only these may be linked; anything new needs a decision here and in docs/PLAN.md.
  ALLOWED='^/usr/lib/(swift/libswift[A-Za-z_]+|libobjc\.A|libSystem\.B|libsqlite3|libc\+\+\.1)\.dylib$|^/System/Library/Frameworks/(CoreAudio|AppKit|IOKit|CoreFoundation|Foundation|CoreGraphics|CoreTransferable|ImageIO|SwiftUI|SwiftUICore|UniformTypeIdentifiers)\.framework/'
  if grep -vE "$ALLOWED" <<<"$LIBS"; then bad "binary links an unexpected library (see above)"; else ok "binary links only expected system libraries"; fi
fi

if ! SYMS="$(nm -u "$BIN" 2>/dev/null)" || [[ -z "$SYMS" ]]; then
  bad "could not read the binary's symbols"
else
  FORBIDDEN='_(socket|connect|getaddrinfo|posix_spawnp?|execv[eP]?|execvp|fork|vfork|system|popen|dlopen|AudioDeviceCreateIOProcID(WithBlock)?|AudioQueueNewInput|IOHIDRequestAccess)$|_AX[A-Z]|_CGEvent|_AuthorizationCreate|_OBJC_CLASS_\$_(NSTask|NSUser[A-Za-z]*Task|NSURLSession|NSURLConnection|NSAppleScript|OSAScript|WK|AVAudioRecorder|AVCapture|SMAppService)'
  if grep -E "$FORBIDDEN" <<<"$SYMS"; then bad "binary imports forbidden symbols (see above)"; else ok "binary imports no socket, exec, input, Accessibility or recording symbols"; fi
  if nm "$BIN" 2>/dev/null | grep -E ' _hid_[a-z]'; then bad "binary contains HIDAPI, which was removed in 1.0.2 (see above)"; else ok "binary contains no HIDAPI code"; fi
fi

APP="$(dirname "$BIN")/../.."
if ! codesign --verify --strict "$APP" 2>/dev/null; then
  bad "app signature is missing or invalid"
else
  # Captured first: with pipefail, grep -q closing the pipe early would look like a failure.
  INFO="$(codesign -d --verbose=2 "$APP" 2>&1)"
  if grep -qE 'flags=.*runtime' <<<"$INFO"; then ok "hardened runtime is on"; else bad "hardened runtime is off"; fi
  ENT="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null | tr -d '\n')"
  # Only Apple's Enhanced Security keys, which add restrictions. Anything else would give the app new access.
  EXTRA="$(grep -oE '<key>[^<]*</key>' <<<"$ENT" | grep -vE '<key>com\.apple\.security\.hardened-process(\.(enhanced-security-version-string|hardened-heap|dyld-ro|platform-restrictions-string))?</key>')"
  if [[ -n "$EXTRA" ]]; then bad "app has an unapproved entitlement: $EXTRA"; else ok "app has no entitlements that give it access to anything"; fi
  MISSING=""
  for want in '<true/>' '.enhanced-security-version-string:<string>2</string>' '.hardened-heap:<true/>' '.dyld-ro:<true/>' '.platform-restrictions-string:<string>2</string>'; do
    name="${want%%:*}"; [[ "$want" == *:* ]] || name=""
    grep -qF "<key>com.apple.security.hardened-process$name</key>${want#*:}" <<<"$(tr -d '[:space:]' <<<"$ENT")" || MISSING+=" hardened-process$name"
  done
  if [[ -n "$MISSING" ]]; then bad "Enhanced Security is incomplete:$MISSING"; else ok "Enhanced Security is on"; fi
  ARCHS=" $(lipo -archs "$BIN" 2>/dev/null) "
  if [[ "$ARCHS" == *" arm64 "* && "$ARCHS" != *" arm64e "* ]]; then bad "no pointer authentication (arm64e) build"; else ok "architectures:$ARCHS"; fi
  if plutil -p "$APP/Contents/Info.plist" | grep -E 'UsageDescription|CFBundleURLTypes'; then bad "Info.plist asks for a permission or URL scheme (see above)"; else ok "no permission prompts or URL schemes declared"; fi
fi
exit $fail
