#!/usr/bin/env bash
#
# Sync-proof privacy lint (#99, #149, #482).
#
# Static checks that keep user data out of logs and stored diagnostics:
#
#   1. The sync-path check (RelaySyncPathCheck.swift) stays a passive core:
#      no persistence, relay, logging or write dependency (decision 020).
#   2. RelayService never turns a request or response body into text, and
#      never logs or stores one.
#   3. The app's log lines (ios/VaultSync, ios/VaultSyncWidget): every
#      interpolated value carries `privacy: .private` (or `.sensitive`),
#      unless it is a count, a nil check, or on the reviewed list below.
#      Credentials are never logged, marked or not, and NSLog/os_log are not
#      used. The functions in LOG_FUNNELS log their whole text `.public`, so
#      every value interpolated into a call of theirs is checked the same way.
#   4. The bridge silences embedded Syncthing's own logging.
#   5. The helper's logs (notify/*.go) carry no identifier, path, marker or
#      raw error field. Each `slog` call is read to its closing parenthesis.
#   6. The helper's dependency errors keep no raw endpoint or response body:
#      no `io.ReadAll` call of a response body and no `HTTPStatusError`
#      literal or type with a URL or body field, each read to its closing
#      bracket.
#   7. PRIVACY.md carries no stale diagnostics release-status wording (#149).
#
# Every rule runs, so one finding does not hide the next. A tool or file the
# lint cannot read stops it with exit 2: a rule that cannot run never passes.
# Needs bash, grep and perl, which macOS and the CI runner both have.
#
# Usage: ios/scripts/sync-proof-privacy-lint.sh
#   exit 0 = clean, 1 = a finding, 2 = the lint could not run

set -uo pipefail

for tool in dirname grep perl find sort; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "❌ The privacy lint could not run: $tool not found" >&2
    exit 2
  fi
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CHECK_CORE="$ROOT/ios/VaultSync/Services/RelaySyncPathCheck.swift"
RELAY_SERVICE="$ROOT/ios/VaultSync/Services/RelayService.swift"
BRIDGE_ENGINE="$ROOT/go/bridge/syncthing.go"
PRIVACY_POLICY="$ROOT/PRIVACY.md"
APP_SOURCE_DIRS=("$ROOT/ios/VaultSync" "$ROOT/ios/VaultSyncWidget")

# Functions that log their argument as `.public` text. A call of one is
# checked like a log line in which nothing is marked private.
LOG_FUNNELS='trace stopEngineIfBackgroundOwned'

# The values a log line may show without `privacy: .private`, each reviewed:
# the file, the interpolated expression as written, and why it carries no
# user data. A value that is a vault or device name, a path or URL, an
# address, a label, a message or error text, or anything else a person or a
# peer chose takes `privacy: .private` instead of a line here. Counts
# (`….count`) and nil checks (`… != nil`) pass anywhere.
# shellcheck disable=SC2016 # the backticks quote Swift, nothing expands
LOG_REVIEWED_VALUES='
AppDelegate.swift              `first`                              a boolean
AppDelegate.swift              `result.rawValue`                    a fixed result kind
BackgroundSyncService.swift    `appRefreshRegistered`               a boolean
BackgroundSyncService.swift    `processingRegistered`               a boolean
BackgroundSyncService.swift    `continuedProcessingRegistered`      a boolean
BackgroundSyncService.swift    `newID.rawValue`                     a background task number
BackgroundSyncService.swift    `previous.rawValue`                  a background task number
BackgroundSyncService.swift    `context`                            a fixed text: every stopEngineIfBackgroundOwned caller passes a literal, checked as a funnel
BackgroundSyncService.swift    `stopError`                          the bridge stop timeout text, fixed in go/bridge
BackgroundSyncService.swift    `reason`                             a fixed trigger kind: app-refresh, processing, silent-push
BackgroundSyncService.swift    `Int(maxDuration)`                   a duration
BackgroundSyncService.swift    `leaderResult.rawValue`              a fixed result kind
BackgroundSyncService.swift    `alreadyRunning`                     a boolean
BackgroundSyncService.swift    `rescanCount`                        a count
BackgroundSyncService.swift    `ownership.foregroundOwns`           a boolean
BackgroundSyncService.swift    `ownsLifecycle`                      a boolean
BackgroundSyncService.swift    `folderAvailability`                 a case of FolderAvailability, no payload
BackgroundSyncService.swift    `recoveredFolders`                   a case of FolderAvailability, no payload
BackgroundSyncService.swift    `sawWakeEvidence`                    a boolean
BackgroundSyncService.swift    `idle`                               a boolean
BackgroundSyncService.swift    `hasPeer`                            a boolean
BackgroundSyncService.swift    `completion.logValue`                a fixed result kind
BackgroundSyncService.swift    `result.rawValue`                    a fixed result kind
BackgroundSyncService.swift    `action == .alert ? "posted" : "updated quietly"`   a fixed text
BackgroundSyncService.swift    `count`                              a count
BackgroundSyncService.swift    `label`                              a fixed text: every traceFolderStatuses and traceRelevantBridgeEvents caller passes a literal
BackgroundSyncService.swift    `idleCount`                          a count
BackgroundSyncService.swift    `activeCount`                        a count
BackgroundSyncService.swift    `errorCount`                         a count
BackgroundSyncService.swift    `foldersWithPendingWork`             a count
BackgroundSyncService.swift    `decodeFailureCount`                 a count
BackgroundSyncService.swift    `summary`                            event categories and their counts, or a fixed text
BackgroundSyncService.swift    `message`                            the trace funnel itself: its callers are checked through LOG_FUNNELS
DiagnosticsCredentialStore.swift `status`                           a Keychain status code
HubPairingModel.swift          `failure.kind.rawValue`              a fixed failure kind
HubPairingModel.swift          `fromLink ? "link" : "search"`       a fixed text
KeychainService.swift          `updateStatus`                       a Keychain status code
KeychainService.swift          `addStatus`                          a Keychain status code
KeychainService.swift          `retryStatus`                        a Keychain status code
RelayService.swift             `http.statusCode`                    an HTTP status code
RelayService.swift             `action`                             a fixed request kind
SubscriptionManager.swift      `self.isRelaySubscribed ? "active" : "inactive"`   a fixed text
SyncthingManager.swift         `stopError`                          the bridge stop timeout text, fixed in go/bridge
SyncthingManager.swift         `restartAllowed`                     a boolean
TipJarManager.swift            `product.id`                         a product ID of this app, fixed in App Store Connect
VaultManager.swift             `advisory.pickedFolderIsVault`       a boolean
VaultManager.swift             `rootIsVault`                        a boolean
VaultManager.swift             `holdsFiles`                         a boolean
VaultSyncApp.swift             `RelayService.relayURL`              the fixed address of the relay
VaultSyncApp.swift             `SyncBridgeService.ping()`           the fixed answer of the bridge
VaultSyncApp.swift             `SyncBridgeService.goVersion()`      a version
VaultSyncApp.swift             `SyncBridgeService.syncthingVersion()`   a version
'

failures=0

fail() {
  echo "❌ $*"
  failures=$((failures + 1))
}

cannot_run() {
  echo "❌ The privacy lint could not run: $*" >&2
  exit 2
}

NOTIFY_SOURCES=()
for file in "$ROOT"/notify/*.go; do
  case "$file" in *_test.go) continue ;; esac
  [ -f "$file" ] && NOTIFY_SOURCES+=("$file")
done
[ "${#NOTIFY_SOURCES[@]}" -gt 0 ] || cannot_run "no helper sources in $ROOT/notify"

for file in "$CHECK_CORE" "$RELAY_SERVICE" "$BRIDGE_ENGINE" "$PRIVACY_POLICY"; do
  [ -f "$file" ] || cannot_run "$file is missing"
done
for dir in "${APP_SOURCE_DIRS[@]}"; do
  [ -d "$dir" ] || cannot_run "$dir is missing"
done

# grep_hits PATTERN FILE…: prints file:line:text for each line matching the
# extended regular expression. Returns 0 on a hit, 1 on none; any other
# status of grep stops the lint.
grep_hits() {
  local pattern=$1 status=0
  shift
  grep -nHE -- "$pattern" "$@" || status=$?
  case "$status" in
    0 | 1) return "$status" ;;
    *) cannot_run "grep exited $status on $*" ;;
  esac
}

# text_hits PERL-REGEX FILE…: like grep_hits, but a match may span lines.
# Prints file:line of each match with the match's first line.
text_hits() {
  local pattern=$1 status=0
  shift
  LINT_PATTERN=$pattern perl -0777 -ne '
    BEGIN { $re = qr/$ENV{LINT_PATTERN}/; $found = 0 }
    while (/$re/g) {
      my $line = 1 + (substr($_, 0, $-[0]) =~ tr/\n//);
      my ($first) = $& =~ /^([^\n]*)/;
      print "$ARGV:$line:$first\n";
      $found = 1;
    }
    END { exit($found ? 0 : 1) }
  ' -- "$@" || status=$?
  case "$status" in
    0 | 1) return "$status" ;;
    *) cannot_run "perl exited $status on $*" ;;
  esac
}

# go_call_hits START INSIDE FILE…: for each match of the Perl regex START,
# which ends at an opening bracket, reads Go source to the bracket that
# closes it and prints file:line:text of the match's line when the Perl
# regex INSIDE matches that span. Strings, runes and comments count for no
# bracket, and comments for no match. Returns 0 on a hit, 1 on none.
go_call_hits() {
  local start=$1 inside=$2 status=0
  shift 2
  LINT_START=$start LINT_INSIDE=$inside perl -0777 -ne '
    BEGIN { $start = qr/$ENV{LINT_START}/; $inside = qr/$ENV{LINT_INSIDE}/; $found = 0 }
    my $src = $_;
    my $n = length $src;
    # The index after the string or rune literal that opens at $i.
    my $literal_end = sub {
      my ($i) = @_;
      my $quote = substr($src, $i, 1);
      if ($quote eq "`") {
        my $j = index($src, "`", $i + 1);
        return $j < 0 ? $n : $j + 1;
      }
      for ($i++; $i < $n; $i++) {
        my $c = substr($src, $i, 1);
        if ($c eq "\\") { $i++; next }
        return $i + 1 if $c eq $quote || $c eq "\n";
      }
      return $n;
    };
    # The source with every comment blanked, line breaks kept.
    my $code = "";
    for (my $i = 0; $i < $n;) {
      my $c = substr($src, $i, 1);
      my $two = substr($src, $i, 2);
      if ($two eq "//" || $two eq "/*") {
        my $j = $two eq "//" ? index($src, "\n", $i) : index($src, "*/", $i + 2);
        $j = $j < 0 ? $n : ($two eq "//" ? $j : $j + 2);
        (my $blank = substr($src, $i, $j - $i)) =~ s/[^\n]/ /g;
        $code .= $blank;
        $i = $j;
      } elsif ($c eq "\"" || $c eq "\x27" || $c eq "`") {
        my $j = $literal_end->($i);
        $code .= substr($src, $i, $j - $i);
        $i = $j;
      } else {
        $code .= $c;
        $i++;
      }
    }
    while ($code =~ /$start/g) {
      my ($at, $i, $depth) = ($-[0], pos($code) - 1, 0);
      my $close = $n;
      while ($i < $n) {
        my $c = substr($code, $i, 1);
        if ($c eq "\"" || $c eq "\x27" || $c eq "`") { $i = $literal_end->($i); next }
        if ($c =~ /[(\[{]/) { $depth++ }
        elsif ($c =~ /[)\]}]/) { $depth--; if ($depth == 0) { $close = $i; last } }
        $i++;
      }
      my $open = pos($code) - 1;
      next unless substr($code, $open, $close - $open + 1) =~ $inside;
      my $line = 1 + (substr($src, 0, $at) =~ tr/\n//);
      my $line_start = rindex($src, "\n", $at) + 1;
      my ($text) = substr($src, $line_start) =~ /^([^\n]*)/;
      print "$ARGV:$line:$text\n";
      $found = 1;
    }
    END { exit($found ? 0 : 1) }
  ' -- "$@" || status=$?
  case "$status" in
    0 | 1) return "$status" ;;
    *) cannot_run "perl exited $status on $*" ;;
  esac
}

# --- 1. The sync-path check stays passive ---------------------------------
if grep_hits 'UserDefaults|KeychainService|FileManager|Logger\(|RelayService|SubscriptionManager|RelayProvisionStatusStore|RelayTriggerStore|Bridge(Add|Remove|Set|Rescan)' \
  "$CHECK_CORE"; then
  fail "Sync-path check gained a persistence, relay, logging, or write dependency."
fi

# --- 2. No raw relay body becomes text, a log line or a stored value -------
if text_hits 'String(?:\.init)?\s*\(\s*(?:data|bytes|decoding)\s*:' "$RELAY_SERVICE"; then
  fail "Relay diagnostics can turn a raw response/request body into text."
fi
if grep_hits '(responseBody|requestBody|httpBody).*(logger|recordLastError|UserDefaults)|(logger|recordLastError|UserDefaults).*(responseBody|requestBody|httpBody)' \
  "$RELAY_SERVICE"; then
  fail "Relay diagnostics can log or persist a raw response/request body."
fi

# --- 3. The app's log lines -------------------------------------------------
app_sources=()
while IFS= read -r file; do
  app_sources+=("$file")
done < <(find "${APP_SOURCE_DIRS[@]}" -type f -name '*.swift' | LC_ALL=C sort)
[ "${#app_sources[@]}" -gt 0 ] || cannot_run "no Swift sources under ${APP_SOURCE_DIRS[*]}"

log_status=0
LOG_FUNNELS=$LOG_FUNNELS LOG_REVIEWED_VALUES=$LOG_REVIEWED_VALUES perl -e '
use strict;
use warnings;

my %reviewed;
for my $row (split /\n/, $ENV{LOG_REVIEWED_VALUES}) {
  next unless $row =~ /\S/;
  my ($file, $expr) = $row =~ /^\s*(\S+)\s+`([^`]+)`\s+\S/
    or die "unreadable line in LOG_REVIEWED_VALUES: $row\n";
  $reviewed{"$file\t" . squeeze($expr)} = 1;
}
my @funnels = split " ", $ENV{LOG_FUNNELS};
my $funnel_names = join "|", map { quotemeta } @funnels;

# Never logged, not even marked private.
my $credential = qr/\b(?:signedTransaction|transactionID|apnsToken|deviceToken|jwsRepresentation|apiKey)\b/;

my ($src, $path, $base);
my $findings = 0;
my %used;

sub squeeze { my ($s) = @_; $s =~ s/\s+/ /g; $s =~ s/^ | $//g; return $s }
sub line_at { my ($pos) = @_; return 1 + (substr($src, 0, $pos) =~ tr/\n//) }
sub report {
  my ($pos, $text) = @_;
  printf "%s:%d: %s\n", $path, line_at($pos), $text;
  $findings++;
}

# Parse a string literal that opens at $i. Returns the index after it and
# collects the top-level interpolations into @$interps when given.
sub parse_string {
  my ($i, $interps) = @_;
  my $len = length $src;
  my $triple = substr($src, $i, 3) eq q{"""};
  $i += $triple ? 3 : 1;
  while ($i < $len) {
    my $c = substr($src, $i, 1);
    if ($c eq "\\") {
      if (substr($src, $i + 1, 1) eq "(") {
        my $start = $i + 2;
        my $end = parse_expression($start);
        push @$interps, [substr($src, $start, $end - $start), $start] if $interps;
        $i = $end + 1;
        next;
      }
      $i += 2;
      next;
    }
    if ($triple) {
      return $i + 3 if substr($src, $i, 3) eq q{"""};
    } elsif ($c eq q{"} || $c eq "\n") {
      return $i + 1;
    }
    $i++;
  }
  return $len;
}

# Read an expression from $i up to the parenthesis that closes it. Returns
# the index of that parenthesis (or the end of the file).
sub parse_expression {
  my ($i) = @_;
  my $len = length $src;
  my $depth = 0;
  while ($i < $len) {
    my $c = substr($src, $i, 1);
    if ($c eq q{"}) { $i = parse_string($i, undef); next }
    if ($c eq "(" || $c eq "[" || $c eq "{") { $depth++ }
    elsif ($c eq ")" || $c eq "]" || $c eq "}") {
      return $i if $depth == 0;
      $depth--;
    }
    $i++;
  }
  return $len;
}

# Split an interpolation body at its top-level commas.
sub split_arguments {
  my ($body) = @_;
  my @parts;
  my ($depth, $current, $in_string) = (0, "", 0);
  for (my $i = 0; $i < length $body; $i++) {
    my $c = substr($body, $i, 1);
    if ($in_string) {
      $current .= $c;
      if ($c eq "\\") { $current .= substr($body, ++$i, 1); next }
      $in_string = 0 if $c eq q{"};
      next;
    }
    if ($c eq q{"}) { $in_string = 1 }
    elsif ($c =~ /[(\[{]/) { $depth++ }
    elsif ($c =~ /[)\]}]/) { $depth-- }
    elsif ($c eq "," && $depth == 0) { push @parts, $current; $current = ""; next }
    $current .= $c;
  }
  push @parts, $current;
  return map { squeeze($_) } @parts;
}

sub check_value {
  my ($expr, $pos, $marked_private, $where) = @_;
  if ($expr =~ $credential) {
    report($pos, "a credential is logged ($where): \\($expr)");
    return;
  }
  return if $marked_private;
  return if $expr =~ /\.count$/ || $expr =~ /\s!=\s*nil$/;
  if ($reviewed{"$base\t$expr"}) { $used{"$base\t$expr"} = 1; return }
  report($pos, "\\($expr) is logged without privacy: .private ($where) and is not on the reviewed list");
}

for my $file (@ARGV) {
  $path = $file;
  open my $fh, "<", $path or die "cannot read $path: $!\n";
  local $/;
  $src = <$fh>;
  close $fh;
  ($base) = $path =~ m{([^/]+)$};

  while ($src =~ /(?<![\w.])(?:NSLog|os_log)\s*\(/g) {
    report($-[0], "NSLog/os_log logs without privacy markers; use Logger");
  }

  # Logger calls: a value marked .private or .sensitive passes.
  while ($src =~ /\b\w*[Ll]ogger\s*\.\s*(?:debug|info|notice|warning|error|fault|critical|log|trace)\s*\(/g) {
    my $resume = pos($src);
    my $close = parse_expression($resume);
    my @interps;
    for (my $i = $resume; $i < $close; ) {
      if (substr($src, $i, 1) eq q{"}) { $i = parse_string($i, \@interps); next }
      $i++;
    }
    for my $interp (@interps) {
      my ($value, @options) = split_arguments($interp->[0]);
      my $private = grep { /^privacy:\s*\.(?:private|sensitive)\b/ } @options;
      check_value($value, $interp->[1], $private, "log line");
    }
    pos($src) = $resume;
  }

  # Funnels: their text is logged .public, so nothing in it is private.
  next unless $funnel_names;
  while ($src =~ /(?<![\w.])(?<!func )($funnel_names)\s*\(/g) {
    my ($name, $call) = ($1, $-[0]);
    my $resume = pos($src);
    my $close = parse_expression($resume);
    my $argument = squeeze(substr($src, $resume, $close - $resume));
    $argument =~ s/^\w+:\s*//;
    if ($argument !~ /^"/) {
      check_value($argument, $call, 0, "through $name");
    } else {
      my @interps;
      for (my $i = $resume; $i < $close; ) {
        if (substr($src, $i, 1) eq q{"}) { $i = parse_string($i, \@interps); next }
        $i++;
      }
      check_value(squeeze($_->[0]), $_->[1], 0, "through $name") for @interps;
    }
    pos($src) = $resume;
  }
}

# A reviewed value no log line shows anymore is taken off the list, so the
# list stays the set of values someone actually checked.
for my $key (sort keys %reviewed) {
  next if $used{$key};
  my ($file, $expr) = split /\t/, $key;
  print "LOG_REVIEWED_VALUES: $file `$expr` is no longer logged; remove its line\n";
  $findings++;
}
exit($findings ? 1 : 0);
' -- "${app_sources[@]}" || log_status=$?
case "$log_status" in
  0) ;;
  1) fail "Application logs show a value that is not marked privacy: .private and not reviewed, or a credential." ;;
  *) cannot_run "the log line check exited $log_status" ;;
esac

# --- 4. The bridge silences embedded Syncthing's logging --------------------
if ! grep_hits 'slog\.SetDefault\(.*io\.Discard' "$BRIDGE_ENGINE" >/dev/null; then
  fail "go/bridge/syncthing.go no longer sends the engine's slog output to io.Discard."
fi
if ! grep_hits 'log\.SetOutput\(io\.Discard' "$BRIDGE_ENGINE" >/dev/null; then
  fail "go/bridge/syncthing.go no longer sends the engine's log output to io.Discard."
fi

# --- 5. The helper's logs carry no identifier field --------------------------
if go_call_hits 'slog\.(?:Debug|Info|Warn|Error)\(' \
  '"(?:device_id|device|folder|marker|syncthing_url|relay_url|source|error|warning)"\s*,' \
  "${NOTIFY_SOURCES[@]}"; then
  fail "Notify logs contain a forbidden identifier, path, marker, or raw error field."
fi

# --- 6. The helper's dependency errors keep no raw endpoint or body ----------
raw_dependency=0
go_call_hits 'io\.ReadAll\(' 'resp\.Body' "${NOTIFY_SOURCES[@]}" && raw_dependency=1
go_call_hits '\bHTTPStatusError(?:\s+struct)?\s*\{' 'URL|Body' "${NOTIFY_SOURCES[@]}" && raw_dependency=1
grep_hits 'readBodySnippet' "${NOTIFY_SOURCES[@]}" && raw_dependency=1
if [ "$raw_dependency" = 1 ]; then
  fail "Notify dependency errors can retain a raw endpoint or response body."
fi

# --- 7. #149: no stale Controlled Diagnostics release-status wording ---------
if text_hits '(?i)currently[[:space:]]+released[[:space:]]+app[[:space:]]+does[[:space:]]+not[[:space:]]+call[[:space:]]+it|unreleased[[:space:]]+app[[:space:]]+source|not[[:space:]]+yet[[:space:]]+the[[:space:]]+publicly[[:space:]]+released[[:space:]]+app|Explicit[[:space:]]+Foreground[[:space:]]+Upload[[:space:]]+Check[[:space:]]*\([[:space:]]*Unreleased[[:space:]]+Source[[:space:]]*\)' \
  "$PRIVACY_POLICY"; then
  fail "#149: PRIVACY.md still describes shipped Controlled Diagnostics behavior as unreleased."
fi

if [ "$failures" -gt 0 ]; then
  echo "❌ Sync-proof privacy lint failed: $failures rule(s) above."
  exit 1
fi
echo "✅ Sync-proof privacy lint passed — passive core, structured diagnostics, sanitized logs."
