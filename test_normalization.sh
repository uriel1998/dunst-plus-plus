#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Load helpers without running the notification entry point or initialization.
source <(sed -n '/^function loud()/,/^# Main/{ /^# Main/!p; }' "${SCRIPT_DIR}/runner.sh")
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "${TEST_DIR}"' EXIT
CONFIGSTORE="${TEST_DIR}/configstore"
MESSAGE_CACHE_FILE="${TEST_DIR}/messages"
ICON_CACHE="${TEST_DIR}/icons"
HISTORY_TIME=30
LOUD=0

# No network, real icons, live configuration, or desktop notifications.
generate_avatar() { printf 'test-icon\n'; }
apply_message_substitutions() { printf '%s\n' "$1"; }
dpp_get_list() {
    case "$1" in
        channel_whitelist) printf '#channel-a\n' ;;
        keywords_exclude) printf 'excluded\n' ;;
    esac
}
sent=0
last_app=''
last_summary=''
notify-send() { sent=$((sent + 1)); last_app="$2"; last_summary="$5"; }

for summary in 'Example Sender' '(A) Example Sender' '(U) Example Sender' \
    $'\u2068Example Sender\u2069 (\u2068#channel-a\u2069, \u2068channel-a\u2069)'; do
    [[ "$(search_for_identifier "$summary")" == 'Example Sender:test-icon' ]]
done
[[ "$(search_for_identifier 'Example Sender (team)')" == 'Example Sender (team):test-icon' ]]
[[ "$(normalize_chat_summary '(Team) Example Sender')" == '(Team) Example Sender' ]]

chat_apps gomuks '(A) Example Sender' 'same body' ''
chat_apps Beeper '(U) Example Sender' 'same body' ''
chat_apps gomuks $'\u2068Example Sender\u2069 (\u2068#channel-a\u2069, \u2068channel-a\u2069)' 'same body' ''
[[ "$sent" == 1 ]]
chat_apps gomuks $'\u2068Example Sender\u2069 (\u2068#channel-a\u2069, \u2068channel-a\u2069)' 'new body' ''
[[ "$sent" == 2 && "$last_app" == visible-chat-high ]]
chat_apps gomuks 'Example Sender (#unlisted, unlisted)' 'unlisted body' ''
chat_apps gomuks '(A) Example Sender' 'excluded body' ''
[[ "$sent" == 2 ]]
chat_apps Beeper 'Different Sender' 'same body' ''
[[ "$sent" == 3 ]]

chat_apps gomuks 'example sender' 'case test one' ''
[[ "$sent" == 4 && "$last_summary" == 'example sender (gomuks)' ]]
chat_apps gomuks '(A) Example Sender (#channel-a, channel-a)' 'case test one' ''
[[ "$sent" == 4 ]]
chat_apps gomuks '(U) EXAMPLE SENDER (#channel-a, channel-a)' 'case test two' ''
[[ "$sent" == 5 && "$last_summary" == 'EXAMPLE SENDER (gomuks)' ]]
chat_apps Beeper 'example sender' 'case test two' ''
[[ "$sent" == 5 ]]
chat_apps Beeper 'example sender' 'CASE test two' ''
[[ "$sent" == 6 ]]

printf 'Canonical Sender:test-icon:Example Sender\n' > "$CONFIGSTORE"
[[ "$(search_for_identifier '(U) Example Sender')" == 'Canonical Sender:test-icon' ]]
[[ "$(search_for_identifier '(A) EXAMPLE SENDER')" == 'Canonical Sender:test-icon' ]]
printf 'PASS: sender normalization, aliases, cross-app duplicates, channel routing, and exclusions\n'
