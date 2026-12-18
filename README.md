# dunst_plusplus

`dunst_plusplus` is a Bash-based notification post-processor for `dunst`.

The intended flow is:

1. A first `dunst` rule catches a notification and suppresses display.
2. That rule calls `runner.sh` with the original notification payload.
3. `runner.sh` normalizes the sender, suppresses duplicates, chooses or builds an icon, applies routing and exclusion rules, and re-sends the notification under a new app name.
4. A second `dunst` rule matches the rewritten app name and displays the final notification with the icon and formatting you want.

This is useful when the original notification source does not provide stable icons, uses inconsistent sender names, or appears through multiple clients at once.

## Features

- Re-sends chat notifications as `visible-chat` or priority-specific app names for a second-stage `dunst` rule.
- Suppresses duplicate notifications within a short time window.
- Applies channel- and keyword-based priority routing for `gomuks` using `dpp.env`.
- Applies global exclusion keywords before re-sending any supported chat app.
- Applies configurable message-body substitutions from `dpp.env`, including regex rules for attachment filenames.
- Normalizes North American phone numbers before matching and duplicate checks.
- Displays normalized phone numbers as `(555) 555-1212`.
- Strips trailing ` (#channel-name)` room suffixes from summaries before identifier matching.
- Normalizes gomuks-style image filename bodies like `image.jpg` to `Sent a picture`.
- Supports bootstrap image files in `configstore` and converts them into cached PNG icons.
- Generates deterministic fallback avatars when no configured match exists.

## Requirements

- `bash`
- `notify-send`
- `wget`
- `shasum`
- `flock` (usually provided by `util-linux`)
- One of:
  - `magick`
  - `convert`

Optional:

- `dicebear`

## Files

- `runner.sh`: main notification processing script.
- `dpp.env`: channel, keyword, exclusion, and body substitution rules.
- `configstore`: local mapping file used at runtime.
- `configstore.example`: example mapping format.
- `dunstrc.example`: example `dunst` configuration.
- `test_notifications.sh`: emits test notifications for routing and exclusion checks.
- `cache/messages`: duplicate suppression cache, created at runtime.
- `cache/icons`: generated and converted icon cache, created at runtime.

## Usage

```bash
./runner.sh [--loud] appname summary body icon
./runner.sh --help
```

Example:

```bash
./runner.sh gomuks "1-555-010-4242" "hello there" dialog-information
```

## How Matching Works

`runner.sh` tries to resolve `summary` as the sender identifier.

If the identifier is a valid NANP phone number, it is normalized to a 10-digit canonical form for matching and duplicate detection. For display, it is formatted as `(555) 555-1212`.

The lookup order is:

1. Match `field1` in `configstore`.
2. Match any alias listed in `field3`.
3. If no match exists, generate a deterministic fallback avatar from the normalized identifier.

Non-phone identifier matching is case-insensitive. Phone matching is normalized to canonical digits before comparison.

Sender summaries are cleaned of Unicode directional formatting and leading `(A)` or `(U)` markers before matching. Trailing channel suffixes such as ` (#channel-a)` or ` (#channel-a, channel-a)` are removed from the sender identity; routing uses the first `#channel` in the suffix. These presentation variants therefore share a duplicate key when the normalized sender and message body are the same.

## Config Format

`configstore` uses colon-separated fields:

```text
primary_identifier:value:alias1,alias2,alias3
```

Examples:

```text
alex:/path/to/icons/alex.jpg:alex,alex river
casey:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa:casey,casey lane
5550104242:/path/to/contact-photo.jpg:1-555-010-4242,(555) 010-4242
```

Field meanings:

- `field1`: canonical display identifier or primary lookup value.
- `field2`: either a file path to a source image or a previously cached SHA identifier.
- `field3`: optional comma-separated aliases.

If `field2` is a file path, `runner.sh` converts that image to PNG, stores it in `cache/icons/<sha>.png`, and rewrites the config entry to use the SHA on future runs.

## Priority Routing

`runner.sh` reads `dpp.env` from the same directory as the script.

Current keys:

```text
channel_whitelist:#channel-a,#channel-b
channel_yellowlist:#channel-c,#channel-d
channel_redlist:#channel-e,#channel-f
keywords_high:term one,term two
keywords_med:term three
keywords_low:term four,term five
keywords_exclude:exact phrase,another phrase
sub:replacement:plain substring,another substring
sub:🖼:? [[:alnum:]_.-]+\.jpeg,? [[:alnum:]_.-]+\.jpg
```

Behavior:

- `keywords_exclude` is checked first for every supported chat app.
- Exclude matching is case-insensitive substring matching.
- Each `sub:` line rewrites the normalized message body before exclusion, routing, and duplicate checks.
- `sub:` rules use `sub:replacement:pattern1,pattern2`.
- Plain patterns are simple substring replacements.
- Patterns prefixed with `? ` are treated as regex replacements.
- Regex patterns must not contain literal commas because commas separate patterns within a single `sub:` line.
- For `gomuks`, a trailing ` (#channel-name)` suffix is extracted from the summary and used for channel routing.
- Channel list matches are case-sensitive and assign:
  - `visible-chat-high`
  - `visible-chat-med`
  - `visible-chat-low`
- Keyword matches are case-insensitive substring matches on the body.
- Keyword matches override the channel-derived priority.
- If a `gomuks` channel notification matches neither a channel tier nor a keyword tier, it is suppressed.
- Unmatched `gomuks` direct messages (summaries without a trailing ` (#channel-name)`) use `visible-chat` and pass through duplicate detection. Keyword exclusions still apply.
- Non-`gomuks` notifications bypass the channel/keyword priority logic and are sent as plain `visible-chat`, unless excluded first.
- Missing keys in `dpp.env` are treated as unconfigured tiers.

## Duplicate Suppression

Duplicates are tracked in `cache/messages`.

After exclusion and routing checks, the first eligible notification passes through. Later notifications with the same duplicate key within 30 seconds are suppressed, regardless of which supported chat app sent them. The app name is not part of the key. Excluded messages and unmatched gomuks channel messages do not enter the duplicate cache.

The duplicate key is built from:

- normalized sender display identity, lowercased for duplicate detection only
- comparison-normalized notification body, separated from the sender by a NUL byte before hashing

This is deliberate so that multiple clients carrying the same underlying message can collapse into one notification even if their raw sender formatting differs.

Sender capitalization does not affect duplicate detection; displayed names retain their spelling. Message bodies remain case-sensitive, and channel-list matching remains case-sensitive.

Recognized trailing pronoun suffixes (`they`, `they/them`, `she/her`, `he/him`, `she/they`, `he/they`, case-insensitive) are removed before sender lookup. Other parenthesized names remain intact; use explicit configstore aliases for other variants.

Body comparison removes directional formatting, normalizes CRLF/CR line endings, and trims outer whitespace without changing the displayed body. Internal whitespace, case, emoji joiners, reaction details, and telemetry values are preserved. Literal `\n` decoding remains specific to Profanity preprocessing.

Two known different channels do not match. If either client omits channel information, matching falls back to sender and body. Cache checks, writes, and cleanup share a lock; cleanup retains the active time window rather than only the last 300 records.

Named group chats are normalized when the sender is a known configstore name or alias: gomuks `Example Sender (Example Group)` and Beeper summary `Example Group` with body `Example Sender: message` use the same sender, room, and message. Beeper extraction is skipped when its summary is itself a configured sender. Unknown prefixes are left alone, and recognized pronoun suffixes are not treated as rooms. Named groups retain the normal `visible-chat` fallback unless a keyword sets a priority; they are not treated as `#channel` whitelist entries.

For long messages, a gomuks preview of exactly 350 comparison characters followed by ` […]` can match a longer message from another app with the same sender, exact room context (including both having none), and 350-character prefix. Unmarked endings, short ellipses, and same-app prefix pairs are not matched. The cache stores prefix hashes rather than message text and binds a truncated entry to its first matching full message so another full message with the same opening is not lost. First arrival still wins: a later full copy does not replace an already displayed preview.

For example, a gomuks direct message from `Example Sender` with body `Hello there` is displayed as `visible-chat` without needing a keyword match. If Beeper then reports the same normalized sender and body within the duplicate window, that copy is suppressed. The same applies when Beeper arrives first.

Display substitutions do not erase attachment filenames from comparison keys. Distinct named attachments remain separate, including filenames in reaction targets. Reactions retain their reaction and target text; configured equivalent reaction phrases can still match.

Generic picture notices such as `image.jpg` and `Sent a picture` have no reliable attachment identity. They are paired one-to-one across different apps within the time window; repeated generic notices from the same app are retained. A generic notice is not matched to a specific filename. This favors preserving separate pictures, but cannot guarantee deduplication across three or more clients or identify reordered generic attachments.

## Dunst Integration

The repository includes [`dunstrc.example`](./dunstrc.example), but the general model is:

1. Add a hidden rule for source applications such as `gomuks`, `cinny`, `beeper`, `equibop`, or `teams-for-linux`.
2. Have that rule call `runner.sh` with the app name, summary, body, and icon.
3. Add visible rules for:
   - `visible-chat`
   - `visible-chat-high`
   - `visible-chat-med`
   - `visible-chat-low`

The hidden rule should suppress the original notification so only the rewritten one is presented.

Every source client needs its own matching forwarding rule, even when `runner.sh` already supports that app. Otherwise, that client displays its original notification without passing through duplicate detection. For example:

```ini
[equibop-todpp]
    appname = "equibop"
    script = /path/to/dunst_plusplus/runner.sh
    skip_display = true
```

Use the actual script path and reload dunst with `dunstctl reload` after changing its configuration. `skip_display` hides originals; add `history_ignore = true` to source rules if originals should also be omitted from history. When diagnosing duplicates, inspect each history record's `appname`: source-app records are distinct from the re-sent `visible-chat*` records.

The first eligible copy to reach duplicate detection determines the displayed priority; later copies do not upgrade it. For example, equibop uses plain `visible-chat`, so an equibop copy arriving first suppresses a later gomuks copy even if that copy would use `visible-chat-high`.

## Notes

- `runner.sh` currently routes only a fixed set of chat app names through `chat_apps()`: `gomuks`, `cinny`, `beeper`, `equibop`, `profanity`, and `teams-for-linux`.
- The duplicate window is controlled by `HISTORY_TIME` in `runner.sh`.
- If neither online DiceBear nor local `dicebear` is available, fallback avatar generation will fail.

## Testing

Run isolated sender-normalization and duplicate-routing regression tests without sending notifications or modifying live configuration:

```bash
bash test_normalization.sh
```

Use the included test driver to emit notifications that exercise:

- `gomuks` channel high, medium, and low priority routing
- keyword high, medium, and low routing
- exclusion matches
- non-`gomuks` baseline routing

Preview the commands:

```bash
./test_notifications.sh --dry-run
```

Emit the notifications:

```bash
./test_notifications.sh
```

## Development

Validate shell syntax with:

```bash
bash -n runner.sh
bash -n test_notifications.sh
bash -n test_normalization.sh
```
