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
last_body=''
notify-send() { sent=$((sent + 1)); last_app="$2"; last_summary="$5"; last_body="$6"; }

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

[[ "$(search_for_identifier 'Example Sender (they) (#channel-a)')" == 'Canonical Sender:test-icon' ]]
[[ "$(search_for_identifier 'Example Sender (THEY/THEM)')" == 'Canonical Sender:test-icon' ]]
[[ "$(normalize_comparison_text $' \u2068@group\u2069\r\ntext \r\n')" == $'@group\ntext' ]]
[[ "$(normalize_comparison_text 'literal\ntext')" == 'literal\ntext' ]]
[[ "$(normalize_comparison_text $'\U0001f642\u200d\u2195\ufe0f')" == $'\U0001f642\u200d\u2195\ufe0f' ]]

# Keep the real substitutions while redirecting all configuration to a fixture.
source <(sed -n '/^function loud()/,/^# Main/{ /^# Main/!p; }' "${SCRIPT_DIR}/runner.sh")
generate_avatar() { printf 'test-icon\n'; }
SCRIPT_DIR="$TEST_DIR"
printf '%s\n' 'channel_whitelist:#channel-a,#channel-b' \
    'sub:picture:? [[:alnum:]_.-]+\.jpg,? [[:alnum:]_.-]+\.png,Sent a picture' \
    'sub:reacted laugh to your photo:laughed at your photo' > "$TEST_DIR/dpp.env"
sent=0
chat_apps Beeper 'Example Sender (they)' $' \u2068@group\u2069\r\nmessage ' ''
[[ "$last_body" == $' \u2068@group\u2069\r\nmessage ' ]]
chat_apps gomuks 'Example Sender' $'@group\nmessage' ''
[[ "$sent" == 1 ]]
chat_apps gomuks 'Example Sender' 'first.jpg' ''
chat_apps gomuks 'Example Sender' 'second.jpg' ''
chat_apps Beeper 'Example Sender' 'first.jpg' ''
[[ "$sent" == 3 ]]
chat_apps gomuks 'Example Sender' 'image.jpg' ''
chat_apps gomuks 'Example Sender' 'image.jpg' ''
chat_apps Beeper 'Example Sender' 'Sent a picture' ''
chat_apps Beeper 'Example Sender' 'Sent a picture' ''
[[ "$sent" == 5 ]]
chat_apps Beeper 'Example Sender' 'Sent a picture' ''
chat_apps gomuks 'Example Sender' 'image.jpg' ''
[[ "$sent" == 6 ]]
chat_apps gomuks 'Example Sender' 'reacted laugh to "first.jpg"' ''
chat_apps Beeper 'Example Sender' 'reacted laugh to "second.jpg"' ''
chat_apps Beeper 'Example Sender' 'reacted laugh to "first.jpg"' ''
[[ "$sent" == 8 ]]
chat_apps gomuks 'Example Sender' 'laughed at your photo' ''
chat_apps Beeper 'Example Sender' 'reacted laugh to your photo' ''
[[ "$sent" == 9 ]]
chat_apps gomuks 'Example Sender (#channel-a)' 'room message' ''
chat_apps gomuks 'Example Sender (#channel-b)' 'room message' ''
chat_apps equibop 'Example Sender (#channel-a, channel-a)' 'room message' ''
[[ "$sent" == 11 ]]

chat_search_for_prior 30 ab c gomuks ''
chat_search_for_prior 30 a bc gomuks ''
chat_search_for_prior 30 telemetry 'time=1 pressure=980' profanity '#weather'
chat_search_for_prior 30 telemetry 'time=2 pressure=981' profanity '#weather'

# Independent processes must elect exactly one first arrival, even during trim.
pids=()
for i in {1..20}; do
    (
        if chat_search_for_prior 30 parallel 'concurrent body' gomuks ''; then
            printf 'sent\n' > "$TEST_DIR/winner-$i"
        else
            [[ "$?" == 99 ]]
        fi
        trim_history
    ) &
    pids+=("$!")
done
for pid in "${pids[@]}"; do wait "$pid"; done
shopt -s nullglob
winners=("$TEST_DIR"/winner-*)
[[ "${#winners[@]}" == 1 ]]

# Cleanup must retain all active entries, including bursts larger than 300.
now=$(date +%s)
for i in {1..305}; do printf '%s:fixture-%s:app:-\n' "$now" "$i"; done > "$MESSAGE_CACHE_FILE"
printf '%s:expired:app:-\n' "$((now - HISTORY_TIME - 1))" >> "$MESSAGE_CACHE_FILE"
trim_history
[[ "$(wc -l < "$MESSAGE_CACHE_FILE")" == 305 ]]
! grep -q ':expired:' "$MESSAGE_CACHE_FILE"
printf 'PASS: comparison text, pronouns, attachments, reactions, room scope, field boundaries, telemetry, and concurrent cache access\n'

sent=0
chat_apps gomuks 'Example Sender (Example Group)' 'group first' ''
chat_apps Beeper 'Example Group' 'Example Sender: group first' ''
[[ "$sent" == 1 ]]
chat_apps Beeper 'Example Group' 'Example Sender: reverse group' ''
chat_apps gomuks 'Example Sender (Example Group)' 'reverse group' ''
[[ "$sent" == 2 ]]
chat_apps gomuks 'Example Sender (Other Group)' 'reverse group' ''
[[ "$sent" == 3 ]]
chat_apps Beeper 'Example Sender' 'Note: not a group message' ''
[[ "$last_body" == 'Note: not a group message' ]]

printf -v padding '%0400d' 0
prefix=$'Long message with multiple lines\n'"$padding"
prefix="${prefix:0:350}"
short="$prefix […]"
full="$prefix continued to the end."
sent=0
chat_apps gomuks 'Example Sender' "$short" ''
chat_apps Beeper 'Example Sender' "$full" ''
[[ "$sent" == 1 ]]
# A shared opening does not identify two different full messages.
chat_apps Beeper 'Example Sender' "$prefix a different ending." ''
[[ "$sent" == 2 ]]
chat_apps gomuks 'Example Sender (Example Group)' "$short" ''
chat_apps Beeper 'Example Group' "Example Sender: $full" ''
[[ "$sent" == 3 ]]
chat_apps Beeper 'Reverse Group' "Example Sender: $full" ''
chat_apps gomuks 'Example Sender (Reverse Group)' "$short" ''
[[ "$sent" == 4 ]]
chat_apps Beeper 'Example Sender' "reverse $full" ''
reverse_prefix="reverse $full"
chat_apps gomuks 'Example Sender' "${reverse_prefix:0:350} […]" ''
[[ "$sent" == 5 ]]

# Prefix matching requires a marked gomuks preview, another app, and equal scope.
MESSAGE_CACHE_FILE="$TEST_DIR/negative-messages"
chat_apps gomuks 'Example Sender (Same App)' "$short" ''
chat_apps gomuks 'Example Sender (Same App)' "$full" ''
[[ "$sent" == 7 ]]
chat_apps gomuks 'Example Sender (Scope A)' "$short" ''
chat_apps Beeper 'Scope B' "Example Sender: $full" ''
[[ "$sent" == 9 ]]
chat_apps gomuks 'Example Sender' 'short prefix […]' ''
chat_apps Beeper 'Example Sender' 'short prefix and more text' ''
[[ "$sent" == 11 ]]
chat_apps gomuks 'Example Sender' "unmarked $prefix" ''
chat_apps Beeper 'Example Sender' "unmarked $prefix extra" ''
[[ "$sent" == 13 ]]
printf 'PASS: named groups, marked truncation in both arrival orders, and prefix false-positive guards\n'
