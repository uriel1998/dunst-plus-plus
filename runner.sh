#!/usr/bin/env bash

################################################################################
#  dunst_plusplus
#
#  to take dunst (or any) notifications, process them, and re-issue to dunst.
#  runner.sh -> what calls the submodules
#
#  by Steven Saus
###############################################################################

set -euo pipefail

# Resolve the real script path once so preview and helper subprocesses can
# re-enter this same file no matter where the user launched it from.


LOUD=0
SCRIPT_DIR="$( cd "$(dirname $(readlink -f "${0}"))" ; pwd -P )"
SCRIPT_PATH="$(readlink -f "${0}")"
SCRIPT_NAME="$(basename "${0}")"
mkdir -p "${SCRIPT_DIR}/cache"
notification_appname=""
notification_summary=""
notification_body=""
notification_icon=""
notification_time=""
MESSAGE_CACHE_FILE="${SCRIPT_DIR}/cache/messages"
ICON_CACHE="${SCRIPT_DIR}/cache/icons"
CONFIGSTORE="${SCRIPT_DIR}/configstore"
HISTORY_TIME=30 #this is in seconds, not lines or entries.

function loud() {
##############################################################################
# loud outputs on stderr
##############################################################################
    if [ $LOUD -eq 1 ];then
        echo "$@" 1>&2
    fi
}

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

# Built-in CLI help for normal users. Internal preview helper arguments are
# intentionally omitted because they are implementation details.
show_help() {
  cat <<'EOF'
Usage
  runner.sh [--loud] appname summary body icon
  runner.sh --help

Description
  Accept a notification payload, normalize sender identifiers, suppress
  duplicates, and re-send the notification under the `visible-chat` app name.
  This is intended to be called from a hidden dunst rule and then displayed
  again by a second dunst rule.

Arguments
  appname    Original app name received from dunst.
  summary    Sender or summary text.
  body       Notification body.
  icon       Original icon path or icon name.

Options
  --help, -h Show this help text and exit.
  --loud     Emit diagnostic messages on stderr.

Files
  ./configstore      Optional identifier map in `name:value:aliases` format.
  ./dpp.env          Optional channel, keyword, exclusion, and `sub:` rewrite rules.
  ./cache/messages   Duplicate cache keyed by normalized sender plus body hash.
  ./cache/icons      Generated or converted icon cache.

`dpp.env` notes
  `sub:replacement:pattern1,pattern2` rewrites the normalized body before
  exclusion, routing, and duplicate checks. Prefix a pattern with `? ` to
  treat it as a regex. Regex patterns cannot contain literal commas.

Routing
  Unmatched gomuks direct messages use `visible-chat`; unmatched gomuks
  channel messages are suppressed. Keyword exclusions apply to all chat apps.
  After filtering, the first eligible notification passes through; copies with
  the same normalized sender and body within 30 seconds are suppressed across
  supported chat apps.

Examples
  runner.sh gomuks "1-937-555-1212" "hello there" dialog-information
  runner.sh --loud beeper "Alice" "test message" /path/to/icon.jpg

EOF
}


function require_command() {
    command -v "$1" >/dev/null 2>&1 || die "Missing required command: $1"
}

copy_icon_as_png() {
    local source_path="${1:?copy_icon_as_png: source path required}"
    local dest_path="${2:?copy_icon_as_png: destination path required}"

    if command -v magick >/dev/null 2>&1; then
        magick "${source_path}" "${dest_path}"
        return 0
    fi

    if command -v convert >/dev/null 2>&1; then
        convert "${source_path}" "${dest_path}"
        return 0
    fi

    die "Missing required command: magick or convert"
}



function clean_phone_number() {
    # parse for standardization
    # derived from https://www.kodikra.com/2026/04/phone-number-in-bash-complete-solution.html
        local input="${1:-}"
        local result
        local correct_pattern='^1?[2-9][0-9]{2}[2-9][0-9]{6}$'

        # Require exactly one non-empty argument.
        if [[ $# -ne 1 || -z "$input" ]]; then
            printf 'clean_phone_number: requires one phone number\n' >&2
            return 1
        fi

        # Remove everything except digits.
        result="${input//[^0-9]/}"

        # Validate as NANP: optional leading 1, then NXX-NXX-XXXX.
        if [[ ! "$result" =~ $correct_pattern ]]; then
            printf 'clean_phone_number: invalid NANP number: %s\n' "$input" >&2
            return 1
        fi

        # Always return the final 10 digits, stripping country code 1 if present.
        printf '%s\n' "${result: -10}"
    }


function phone_needs_standardization() {
        local input="${1:-}"
        local cleaned

        [[ $# -eq 1 && -n "$input" ]] || return 1

        # Must first be a valid NANP phone number.
        cleaned="$(clean_phone_number "$input" 2>/dev/null)" || return 1

        # Return success only if the original differs from canonical form.
        [[ "$input" != "$cleaned" ]]
    }

function is_phone_number() {
        clean_phone_number "$1" >/dev/null 2>&1
    }

function pretty_phone_number() {
        local cleaned="${1:-}"

        [[ $# -eq 1 && "${cleaned}" =~ ^[0-9]{10}$ ]] || return 1

        printf '(%s) %s-%s\n' "${cleaned:0:3}" "${cleaned:3:3}" "${cleaned:6:4}"
    }

function normalize_notification_body() {
        local input_body="${1:-}"

        [[ $# -eq 1 ]] || return 1

        if [[ "${input_body}" =~ ^image\.(jpg|jpeg|png|gif|webp|heic)$ ]]; then
            printf 'Sent a picture\n'
            return 0
        fi

        printf '%s\n' "${input_body}"
    }

function dpp_get_list() {
        local key="${1:?dpp_get_list: key required}"
        local env_file="${SCRIPT_DIR}/dpp.env"

        [[ -f "${env_file}" ]] || return 0

        awk -F ':' -v wanted="${key}" '
            $1 == wanted {
                sub(/^[^:]*:/, "", $0)
                print $0
                exit
            }
        ' "${env_file}"
    }

function dpp_get_substitutions() {
        local env_file="${SCRIPT_DIR}/dpp.env"

        [[ -f "${env_file}" ]] || return 0

        awk -F ':' '
            $1 == "sub" {
                sub(/^[^:]*:/, "", $0)
                print $0
            }
        ' "${env_file}"
    }

function apply_regex_substitution() {
        local input_text="${1:-}"
        local regex="${2:-}"
        local replacement="${3:-}"

        [[ $# -eq 3 ]] || return 1

        # Attachment rules in dpp.env are intended to replace filename tokens
        # inside a sentence, not consume all preceding text on the line.
        if [[ "${regex}" =~ ^\.\*\\\.(jpe?g|gif|png|webp)$ ]]; then
            printf '%s\n' "${input_text}" | sed -E "s/[^,[:space:]]+\\.${BASH_REMATCH[1]}/${replacement}/gI"
            return 0
        fi

        printf '%s\n' "${input_text}" | sed -E "s/${regex}/${replacement}/g"
    }

function apply_message_substitutions() {
        local input_body="${1:-}"
        local output_body=""
        local rule=""
        local replacement=""
        local patterns_csv=""
        local pattern=""
        local regex=""

        [[ $# -eq 1 ]] || return 1

        output_body="${input_body}"

        while IFS= read -r rule || [[ -n "${rule}" ]]; do
            [[ -n "${rule}" ]] || continue

            IFS=: read -r replacement patterns_csv <<< "${rule}"
            [[ -n "${replacement}" && -n "${patterns_csv}" ]] || continue

            IFS=',' read -ra patterns <<< "${patterns_csv}"
            for pattern in "${patterns[@]}"; do
                pattern="${pattern#"${pattern%%[![:space:]]*}"}"
                pattern="${pattern%"${pattern##*[![:space:]]}"}"
                [[ -n "${pattern}" ]] || continue

                if [[ "${pattern}" == \?\ * ]]; then
                    regex="${pattern#\? }"
                    output_body="$(apply_regex_substitution "${output_body}" "${regex}" "${replacement}")"
                else
                    output_body="${output_body//"${pattern}"/"${replacement}"}"
                fi
            done
        done < <(dpp_get_substitutions)

        printf '%s\n' "${output_body}"
    }

function csv_list_has_exact() {
        local csv_list="${1:-}"
        local wanted="${2:-}"
        local item=""

        [[ -n "${csv_list}" && -n "${wanted}" ]] || return 1

        IFS=',' read -ra items <<< "${csv_list}"
        for item in "${items[@]}"; do
            item="${item#"${item%%[![:space:]]*}"}"
            item="${item%"${item##*[![:space:]]}"}"
            [[ "${item}" == "${wanted}" ]] && return 0
        done

        return 1
    }

function csv_list_has_substring_ci() {
        local csv_list="${1:-}"
        local haystack="${2:-}"
        local item=""
        local lower_haystack=""
        local lower_item=""

        [[ -n "${csv_list}" && -n "${haystack}" ]] || return 1

        lower_haystack="${haystack,,}"
        IFS=',' read -ra items <<< "${csv_list}"
        for item in "${items[@]}"; do
            item="${item#"${item%%[![:space:]]*}"}"
            item="${item%"${item##*[![:space:]]}"}"
            lower_item="${item,,}"
            [[ -n "${lower_item}" && "${lower_haystack}" == *"${lower_item}"* ]] && return 0
        done

        return 1
    }


function normalize_comparison_text(){
    local summary="${1}"
    local marker=""

    # Directional formatting is presentation, not part of a sender or channel.
    for marker in $'\u200e' $'\u200f' $'\u202a' $'\u202b' $'\u202c' $'\u202d' $'\u202e' $'\u2066' $'\u2067' $'\u2068' $'\u2069'; do
        summary="${summary//"${marker}"/}"
    done
    summary="${summary//$'\r\n'/$'\n'}"
    summary="${summary//$'\r'/$'\n'}"
    summary="${summary#"${summary%%[![:space:]]*}"}"
    summary="${summary%"${summary##*[![:space:]]}"}"
    printf '%s\n' "${summary}"
}

function normalize_chat_summary(){
    local summary=""
    summary="$(normalize_comparison_text "${1}")"
    if [[ "${summary}" =~ ^\([AU]\)[[:space:]]+(.+)$ ]]; then
        summary="${BASH_REMATCH[1]}"
    fi
    printf '%s\n' "${summary}"
}

function search_for_identifier(){
     # take in identifier
    # search in ${CONFIGSTORE} (already defined)
    # look in first and third field for any item between commas that matches
        # found match? check second field
        # get EITHER filename or shasum.
        # if filename, call generate_avatar
            # it will return a shasum
            # replace the file path line in the configstore with the shasum version
    # if neither, create an icon with a shasum of the ID passed in
    # return shasum


    local identifier="${1:?search_for_identifier: identifier required}"
    local line field1 field2 field3 item
    local sha new_line
    local compare_field1=""
    local compare_item=""
    local display_field1=""
    local default_display_field1=""
    local match_identifier=""

    identifier="$(normalize_chat_summary "${identifier}")"

    # Strip gomuks-style room suffixes from summaries before matching.
    if [[ "${identifier}" =~ ^(.*)\ \(#.*\)$ ]]; then
        identifier="${BASH_REMATCH[1]}"
    fi
    # Only recognized pronoun suffixes, not arbitrary parenthesized names.
    if [[ "${identifier,,}" =~ \ \((they|they/them|she/her|he/him|she/they|he/they)\)$ ]]; then
        identifier="${identifier% (*}"
    fi

    #standardize phone numbers
    # does the identifier look like a phone number?
        # if so, pass it to standardize_phone
        # and then make that the identifier
        if is_phone_number "${identifier}"; then               # valid NANP number?
            if phone_needs_standardization "${identifier}"; then   # valid NANP AND not already 10 digits?
                identifier=$(clean_phone_number "${identifier}")   # return canonical 10-digit version
            fi
        fi
        match_identifier="${identifier,,}"
        default_display_field1="${identifier}"
        if [[ "${identifier}" =~ ^[0-9]{10}$ ]]; then
            default_display_field1="$(pretty_phone_number "${identifier}")"
            match_identifier="${identifier}"
        fi



    if [[ -z "${CONFIGSTORE:-}" || ! -f "${CONFIGSTORE}" ]]; then
        sha="$(generate_avatar "${identifier}")" || return 1
        printf '%s:%s\n' "${default_display_field1}" "${sha}"
        return 0
    fi

    while IFS= read -r line || [[ -n "${line}" ]]; do
        # Ignore blank lines and comments.
        [[ -z "${line}" || "${line}" == \#* ]] && continue

        IFS=: read -r field1 field2 field3 <<< "${line}"
        compare_field1="${field1}"
        display_field1="${field1}"

        if is_phone_number "${field1}"; then
            compare_field1="$(clean_phone_number "${field1}")"
            display_field1="$(pretty_phone_number "${compare_field1}")"
        else
            compare_field1="${field1,,}"
        fi

        # Does identifier match field 1?
        if [[ "${compare_field1}" != "${match_identifier}" ]]; then
            # If not, check each comma-separated alias in field 3.
            local matched=false

            IFS=',' read -ra aliases <<< "${field3}"
            for item in "${aliases[@]}"; do
                # Trim leading/trailing whitespace.
                item="${item#"${item%%[![:space:]]*}"}"
                item="${item%"${item##*[![:space:]]}"}"
                compare_item="${item}"

                if is_phone_number "${item}"; then
                    compare_item="$(clean_phone_number "${item}")"
                else
                    compare_item="${item,,}"
                fi

                if [[ "${compare_item}" == "${match_identifier}" ]]; then
                    matched=true
                    break
                fi
            done

            "${matched}" || continue
        fi

        #
        # We found the identifier.
        #

        if [[ -f "${field2}" ]]; then
            # Field 2 is a bootstrap image path. Cache it under the identifier SHA.
            sha="$(printf '%s\n' "${field1}" | /usr/bin/shasum | awk '{print $1}')" || return 1
            mkdir -p "${ICON_CACHE}"
            copy_icon_as_png "${field2}" "${ICON_CACHE}/${sha}.png" || return 1

            # Replace only this exact config line, preserving fields 1 and 3.
            new_line="${field1}:${sha}:${field3}"

            awk -v old="${line}" -v new="${new_line}" '
                $0 == old && !done {
                    print new
                    done=1
                    next
                }
                { print }
            ' "${CONFIGSTORE}" > "${CONFIGSTORE}.tmp" || {
                rm -f "${CONFIGSTORE}.tmp"
                return 1
            }

            mv "${CONFIGSTORE}.tmp" "${CONFIGSTORE}" || return 1

            printf '%s:%s\n' "${display_field1}" "${sha}"
            return 0
        fi

        # Field 2 wasn't a filename, so assume it is already the SHA.
        printf '%s:%s\n' "${display_field1}" "${field2}"
        return 0
    done < "${CONFIGSTORE}"

    #
    # No existing identifier was found.
    # Generate a deterministic SHA from the identifier itself.
    #
    sha="$(generate_avatar "${identifier}")" || return 1
    printf '%s:%s\n' "${default_display_field1}" "${sha}"

}



function is_configured_sender(){
    local wanted="${1,,}" line name icon aliases item
    local -a entries
    [[ -f "${CONFIGSTORE:-}" ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" && "$line" != \#* ]] || continue
        IFS=: read -r name icon aliases <<< "$line"
        IFS=',' read -ra entries <<< "$aliases"
        entries+=("$name")
        for item in "${entries[@]}"; do
            item="$(normalize_chat_summary "$item")"
            [[ "${item,,}" == "$wanted" ]] && return 0
        done
    done < "$CONFIGSTORE"
    return 1
}

function chat_search_for_prior()(
    #take in message and time.
    #check cache file for message within TIME period of TIME
    #return 0 (good) or 1 (error) or 99 (prior found)
    # shasum here allows us to compare, but not have to care about spaces, etc.
    local time_diff="${1}"
    local msg_to_test="${2}"
    local teststring=""
    local nowtime=""
    local app_hash channel_hash lock_fd matched tempfile
    local generic="${6:-0}"
    local preview="${7:-}" prefix_hash="-" truncated=0

    mkdir -p "$(dirname "${MESSAGE_CACHE_FILE}")" || return 1
    exec {lock_fd}>"${MESSAGE_CACHE_FILE}.lock" || return 1
    flock -x "$lock_fd" || return 1
    touch "${MESSAGE_CACHE_FILE}" || return 1

    nowtime=$(date +%s) || return 1
    teststring=$(printf '%s\0%s' "${msg_to_test}" "${3:-}" | /usr/bin/shasum | awk '{print $1}') || return 1
    local app="${4:-}"
    app_hash=$(printf '%s' "${app,,}" | /usr/bin/shasum | awk '{print $1}')
    # Only the observed gomuks 350-character preview, not arbitrary ellipses.
    if [[ "${app,,}" == gomuks && "$preview" == *' […]' && ${#preview} == 354 ]]; then
        truncated=1
        preview="${preview:0:350}"
    fi
    if [[ "$generic" == 0 ]] && { [[ "$truncated" == 1 ]] || [[ ${#preview} -gt 350 ]]; }; then
        prefix_hash=$(printf '%s\0%s' "$msg_to_test" "${preview:0:350}" | /usr/bin/shasum | awk '{print $1}') || return 1
    fi
    channel_hash="-"
    if [[ -n "${5:-}" ]]; then
        channel_hash=$(printf '%s' "$5" | /usr/bin/shasum | awk '{print $1}')
    fi
    matched=$(awk -F ':' -v hash="$teststring" -v app="$app_hash" -v channel="$channel_hash" \
        -v prefix="$prefix_hash" -v truncated="$truncated" \
        -v generic="$generic" -v now="$nowtime" -v window="$time_diff" '
        now >= $1 && now - $1 < window {
            if ($2 == hash && ($4 == channel || $4 == "-" || channel == "-") &&
                (!generic || $3 != app)) { print NR; exit }
            if (!generic && prefix != "-" && $5 == prefix && $3 != app &&
                $4 == channel && $6 != truncated &&
                (truncated || $7 == "-" || $7 == hash)) { print NR; exit }
        }
    ' "$MESSAGE_CACHE_FILE") || return 1

    if [[ -n "$matched" ]]; then
        # Generic photos have no identity: pair one event per source, not a burst.
        if [[ "$generic" == 1 ]]; then
            tempfile=$(mktemp "${MESSAGE_CACHE_FILE}.XXXXXX") || return 1
            awk -v matched="$matched" 'NR != matched' "$MESSAGE_CACHE_FILE" > "$tempfile" || return 1
            mv "$tempfile" "$MESSAGE_CACHE_FILE" || return 1
        elif [[ "$truncated" == 0 && "$prefix_hash" != "-" ]]; then
            # Bind a truncated record to its first full counterpart.
            tempfile=$(mktemp "${MESSAGE_CACHE_FILE}.XXXXXX") || return 1
            awk -F ':' -v OFS=':' -v matched="$matched" -v hash="$teststring" \
                'NR == matched && $6 == 1 { $7=hash } { print }' "$MESSAGE_CACHE_FILE" > "$tempfile" || return 1
            mv "$tempfile" "$MESSAGE_CACHE_FILE" || return 1
        fi
        loud "[warn] found duplicate"
        return 99
    fi

    printf '%s:%s:%s:%s:%s:%s:-\n' "$nowtime" "$teststring" "$app_hash" "$channel_hash" "$prefix_hash" "$truncated" >> "$MESSAGE_CACHE_FILE" || return 1
    return 0
)

function trim_history () (
    local tempfile=""
    local lock_fd nowtime

    mkdir -p "$(dirname "${MESSAGE_CACHE_FILE}")"
    exec {lock_fd}>"${MESSAGE_CACHE_FILE}.lock"
    flock -x "$lock_fd" || return 1
    touch "${MESSAGE_CACHE_FILE}"
    tempfile=$(mktemp "${MESSAGE_CACHE_FILE}.XXXXXX")
    nowtime=$(date +%s)
    awk -F ':' -v now="$nowtime" -v window="$HISTORY_TIME" 'now >= $1 && now - $1 < window' "$MESSAGE_CACHE_FILE" > "$tempfile"
    mv "$tempfile" "$MESSAGE_CACHE_FILE"
)


function chat_apps(){
    #these are global, but wth.
    local n_appname="${1}" # app
    local n_summary="${2}" # name  #may also include tags from discord
    local n_body="${3}"  # message
    local n_icon="${4}"  # the icon
    local result=""
    local nl_icon=""
    local nl_name=""
    local channel=""
    local channel_window=""
    local priority=""
    local channel_whitelist=""
    local channel_yellowlist=""
    local channel_redlist=""
    local keywords_high=""
    local keywords_med=""
    local keywords_low=""
    local keywords_exclude=""
    local original_body comparison_body generic_photo=0 duplicate_status
    local group_room="" group_sender="" group_body="" preview_body=""
    # this is where you could further customize treatment per app, etc for the action buttons for quick replies and all that.

	# Pre-process for Profanity
	# in message body:
	# (id) in (channel) (channel_window)\nMessage follows
			# OR:
			# jid@example/resource (win 9)\nMessage follows
		if [ "${n_appname,,}" == "profanity" ];then
			n_body="${n_body//\\n/$'\n'}"
			if [[ "${n_body}" =~ ^Profanity[[:space:]]*$'\n' ]]; then
				n_body="${n_body#*$'\n'}"
			elif [[ "${n_body}" == $'Profanity\n'* ]]; then
				n_body="${n_body#*$'\n'}"
			fi
			if [[ "${n_body}" != *$'\n'* ]] && [[ "${n_body}" =~ ^(.+[[:space:]]\([^()]*\))[[:space:]]+(.+)$ ]]; then
				n_body="${BASH_REMATCH[1]}"$'\n'"${BASH_REMATCH[2]}"
			fi

			# Separate the header from everything after the first newline.
			{
				IFS= read -r header
				IFS= read -r -d '' message || true
		} <<< "${n_body}"

		# Parse: ID in CHANNEL (CHANNEL_WINDOW)
		if [[ "${header}" =~ ^(.+)[[:space:]]in[[:space:]](.+)[[:space:]]\(([^()]*)\)$ ]]; then
			n_summary="${BASH_REMATCH[1]}"
			channel="#${BASH_REMATCH[2]}"
			channel_window="${BASH_REMATCH[3]}"
			n_body="${message}"
			# Parse direct-message style: ID (CHANNEL_WINDOW)
		elif [[ "${header}" =~ ^(.+)[[:space:]]\(([^()]*)\)$ ]]; then
			n_summary="${BASH_REMATCH[1]}"
			channel_window="${BASH_REMATCH[2]}"
			n_body="${message}"
		else
			loud "[warn] Could not parse Profanity header: ${header}"
		fi
	fi
	
	n_summary="$(normalize_chat_summary "${n_summary}")"
	# Named group layouts differ: gomuks puts the room in the summary;
	# Beeper puts the room in the summary and the sender before the body.
	if [[ "${n_appname,,}" == gomuks && "$n_summary" =~ ^(.+)\ \(([^()]*)\)$ ]]; then
	    group_sender="${BASH_REMATCH[1]}"
	    group_room="${BASH_REMATCH[2]}"
	    if [[ "$group_room" != \#* && -n "$group_room" &&
	          ! "${group_room,,}" =~ ^(they|they/them|she/her|he/him|she/they|he/they)$ ]] &&
	       is_configured_sender "$group_sender"; then
	        n_summary="$group_sender"
	    else
	        group_room=""
	    fi
	elif [[ "${n_appname,,}" == beeper ]]; then
	    group_body="$(normalize_comparison_text "$n_body")"
	    if [[ "$group_body" =~ ^([^:$'\n']+):[[:space:]]+(.+)$ ]]; then
	        group_sender="${BASH_REMATCH[1]}"
	        group_body="${BASH_REMATCH[2]}"
	        if is_configured_sender "$group_sender" && ! is_configured_sender "$n_summary"; then
	            group_room="$n_summary"
	            n_summary="$group_sender"
	            n_body="$group_body"
	        fi
	    fi
	fi
	original_body="$(normalize_comparison_text "${n_body}")"
	preview_body="$original_body"
	if [[ "${n_summary}" == *" (#"*")" ]]; then
	    channel="${n_summary##* (}"
	    channel="${channel%)}"
	    channel="${channel%%,*}"
	    channel="${channel%"${channel##*[![:space:]]}"}"
	fi
	n_body="$(apply_message_substitutions "${n_body}")"
	
	# Now that it's standardized, I can use the message body for 
	# looking for other conditions and alert modifications too

	result=$(search_for_identifier "${n_summary}")
	if [ -n "${result}" ];then
		IFS=: read -r nl_name nl_icon <<< "${result}"
	nl_icon="${ICON_CACHE}/${nl_icon}.png"

		if [ -z "${nl_name}" ]; then
			nl_name="${n_summary}"
		fi
	fi
	#is it from someone we already know?
	# this also generates missing avatars
	# this also converts icons to our shasum too
	n_body="$(normalize_notification_body "${n_body}")"
	comparison_body="$(normalize_comparison_text "${n_body}")"
	# Keep filenames and reaction targets even when display substitutions erase them.
	if [[ "${original_body,,}" =~ [^[:space:]]+\.(jpg|jpeg|png|gif|webp|heic) ]]; then
	    comparison_body="$original_body"
	fi
	if [[ "${original_body,,}" =~ ^image\.(jpg|jpeg|png|gif|webp|heic)$ ]] ||
	   [[ "$original_body" == 'Sent a picture' || "$original_body" == '🖼' || "$original_body" == '🖼 [Picture]' ||
	      "$original_body" == 'Waiting for attachment image' || "$original_body" == 'Waiting for attachment image_1' ]]; then
	    comparison_body='attachment:generic-picture'
	    generic_photo=1
	elif [[ "$comparison_body" == reacted\ *\ to\ * ]]; then
	    comparison_body="reaction:${comparison_body}"
	fi
	
	# Exclude list first.
	keywords_exclude="$(dpp_get_list "keywords_exclude")"
	if csv_list_has_substring_ci "${keywords_exclude}" "${n_body}"; then
		priority="visible-chat-exclude"
		loud "[info] Excluded keyword found."
		return 0
	fi
    
    # gomuks does not let us (at present) do sophisticated matching, so let's do it here.
    # additional apps can be added here if needed if you solely wish to have this handle
    # priorities and chat exclusions; this is taking care of a lack in gomuks
    if [ "${n_appname}" == "gomuks" ];then
        # examine against dpp.env
        channel_whitelist="$(dpp_get_list "channel_whitelist")"
        channel_yellowlist="$(dpp_get_list "channel_yellowlist")"
        channel_redlist="$(dpp_get_list "channel_redlist")"
        keywords_high="$(dpp_get_list "keywords_high")"
        keywords_med="$(dpp_get_list "keywords_med")"
        keywords_low="$(dpp_get_list "keywords_low")"

        if [[ "${n_summary}" == *" (#"*")" ]]; then
            channel="${n_summary##* (}"
            channel="${channel%)}"
            channel="${channel%%,*}"
            channel="${channel%"${channel##*[![:space:]]}"}"
        fi

	        # channel matches ARE case-sensitive
	        # channel white/yellow
	        if csv_list_has_exact "${channel_whitelist}" "${channel}"; then
	            # if channel matches whitelist, priority="visible-chat-high" continue to keyword matches
	            priority="visible-chat-high"
	        elif csv_list_has_exact "${channel_yellowlist}" "${channel}"; then
	            # if channel matches yellowlist, priority="visible-chat-med", continue to keyword matches
	            priority="visible-chat-med"
	        elif csv_list_has_exact "${channel_redlist}" "${channel}"; then
	            # if channel matches redlist, priority="visible-chat-low", continue to keyword matches
	            priority="visible-chat-low"
	        fi

	        # do keyword matching - keywords will overwrite priority, e.g. a redlist channel has a high priority keyword
	        # then it gets visible-chat-high
	        #keyword matches are case INsensitive.
	        if csv_list_has_substring_ci "${keywords_high}" "${n_body}"; then
	            # if n_body match a keyword_high, priority="visible-chat-high", continue to suppression check
	            priority="visible-chat-high"
	        elif csv_list_has_substring_ci "${keywords_med}" "${n_body}"; then
	            # if n_body match a keyword_med, priority="visible-chat-med", continue to suppression check
	            priority="visible-chat-med"
	        elif csv_list_has_substring_ci "${keywords_low}" "${n_body}"; then
	            # if n_body match a keyword_low,priority="visible-chat-low",  continue to suppression check
	            priority="visible-chat-low"
	        fi

	        # Direct messages without a keyword still go through duplicate detection.
	        if [ -z "${priority}" ] && [ -z "${channel}" ]; then
	            priority="visible-chat"
	        fi

	        # suppression check - if priority is unset by any of the above, then we don't want notifications.
	        if [ -z "${priority}" ]; then
	            #if [ "${priority}" =="" ];then
	            # suppress with loud "[info] Suppressing message from ${channel} without keyword."
	            loud "[info] Suppressing message from ${channel} without keyword."
	            return 0
	        fi
    else
        # not gomuks, so the above does not apply.
        priority="visible-chat"
    fi
	    # Sender case is not identity; preserve message case and display spelling.
	    if chat_search_for_prior "${HISTORY_TIME}" "${nl_name,,}" "$comparison_body" "$n_appname" "${group_room:-$channel}" "$generic_photo" "$preview_body"; then
	        # Appending id after standarization to body, that way it's more robust duplicate detection without false hits
	        # re-present to dunst with a different app name so it hits a different rule.
	        #it is not a duplicate
	        loud "[info] Sending as ${priority}"
	        notify-send -a "${priority}" -i "${nl_icon}" "${nl_name} (${n_appname})" "${n_body}"
    else
        duplicate_status=$?
        [[ "$duplicate_status" == 99 ]] || return "$duplicate_status"
        loud "[warn] it was a duplicate" #it *is* a duplicate
    fi
}


function generate_avatar(){
    # pass in the hash of whatever the identifier is.

    # I think just using the dicebear wrapper I made makes sense here.
    # I'm not trying to standardize to VCards, or even search them.
    # But that way if you pass the same information (or encode a username) it works

    local seed=""
    local api_style=""
    local avatar_dir="${ICON_CACHE}"

    if [ "$#" -eq 0 ];then
           #no input given, get random
           seed=$(tr -dc 'a-zA-Z0-9' < /dev/urandom | fold -w 32 | head -n 1 | /usr/bin/shasum | awk '{print $1}')
    else
           seed=$(printf "%s\n" "${@}" | /usr/bin/shasum | awk '{print $1}')
    fi

    mkdir -p "${avatar_dir}"

    # If you already did it once, don't do it again

    if [ ! -f "${avatar_dir}/${seed}.png" ];then
        # Randomize the online DiceBear style for new cached avatars.
        if [ $((RANDOM % 2)) -eq 0 ]; then
           api_style="clay"
        else
            api_style="critters"
        fi

        if ! wget -q "https://api.dicebear.com/10.x/${api_style}/png?animationVariant=&backgroundColor=5e5c64,813d9c,613583,1c71d8,1a5fb4,26a269&backgroundColorAngle=-67&backgroundColorFillStops=2&size=512&seed=${seed}" -O "${avatar_dir}/${seed}.png"; then
            rm -f "${avatar_dir}/${seed}.png"
        fi

        # Okay, if that didn't work, then the local install with the robots one

        if [ ! -f "${avatar_dir}/${seed}.png" ];then
            if command -v dicebear >/dev/null 2>&1; then
                dicebear bottts "${avatar_dir}" --animationVariant --backgroundColor '5e5c64' '813d9c' '613583' '1c71d8' '1a5fb4' '26a269' --format png --seed "${seed}"
                # note the name needs to match
                mv "${avatar_dir}/bottts-0.png" "${avatar_dir}/${seed}.png"
            fi
        fi
    fi

    if [ -f "${avatar_dir}/${seed}.png" ];then
        printf '%s\n' "${seed}"
        return 0
    fi

    return 1
}

########################################################################
# Main
########################################################################
# positional initial commands
# require_commands if needed?

if [ "${1-}" == "--help" ] || [ "${1-}" == "-h" ];then
    show_help
    exit 0
fi

if [ "${1-}" == "--loud" ];then
    LOUD=1
    shift
fi

if [ "$#" -lt 4 ]; then
    die "Usage: ${SCRIPT_NAME} [--loud] appname summary body icon"
fi

require_command notify-send
require_command /usr/bin/shasum
require_command wget
require_command flock

# $1 is the appname from dunst before dunst called this.
case "${1,,}" in
    gomuks|cinny|beeper|equibop|profanity|teams-for-linux)
        chat_apps "${1}" "${2}" "${3}" "${4}"
        ;;
    # could be from deliveries, or ringing or whatever.
    # point being from here you can script it however
    *) # at present, this shouldn't be hit at all;
        ;;
esac

trim_history
