#!/bin/bash

# ============================================================
# LINE Fallback Integration Test Suite
# Tests all fallback combinations involving LINE
#
# Setup: Copy test-config.env.example to test-config.env
#        and fill in your values before running.
# ============================================================

SCRIPT_DIR="$(dirname "$0")"
CONFIG_FILE="$SCRIPT_DIR/test-config.env"

if [ ! -f "$CONFIG_FILE" ]; then
  echo "❌ Config file not found: $CONFIG_FILE"
  echo "   Copy test-config.env.example to test-config.env and fill in your values."
  exit 1
fi

source "$CONFIG_FILE"

# Validate required config
missing=()
[ -z "$API_URL" ] && missing+=("API_URL")
[ -z "$API_KEY" ] && missing+=("API_KEY")
[ -z "$LINE_USER_ID" ] && missing+=("LINE_USER_ID")
[ -z "$SES_SENDER" ] && missing+=("SES_SENDER")
[ -z "$EMAIL_RECIPIENT" ] && missing+=("EMAIL_RECIPIENT")
[ -z "$SMS_SIMULATOR_ORIGIN" ] && missing+=("SMS_SIMULATOR_ORIGIN")
[ -z "$SMS_SIMULATOR_SUCCESS" ] && missing+=("SMS_SIMULATOR_SUCCESS")
[ -z "$SMS_SIMULATOR_FAILURE" ] && missing+=("SMS_SIMULATOR_FAILURE")

if [ ${#missing[@]} -gt 0 ]; then
  echo "❌ Missing required config values: ${missing[*]}"
  echo "   Update test-config.env with the missing values."
  exit 1
fi

FALLBACK_SECONDS="${FALLBACK_SECONDS:-30}"

run_test() {
  local test_name="$1"
  local payload="$2"
  echo ""
  echo "=========================================="
  echo "TEST: $test_name"
  echo "=========================================="
  echo ""
  response=$(curl -s -w "\n%{http_code}" -X POST "$API_URL" \
    -H "Content-Type: application/json" \
    -H "x-api-key: $API_KEY" \
    -d "$payload")
  http_code=$(echo "$response" | tail -1)
  body=$(echo "$response" | head -1)
  if [ "$http_code" = "200" ]; then
    echo "✅ Queued successfully: $body"
  else
    echo "❌ Failed (HTTP $http_code): $body"
  fi
}

echo "============================================================"
echo "  LINE Fallback Integration Test Suite"
echo "  $(date)"
echo "============================================================"
echo ""
echo "Running 4 tests with ${FALLBACK_SECONDS}s fallback delay..."

# ----------------------------------------------------------
# TEST 1: Email (fail) → LINE fallback
# ----------------------------------------------------------
run_test "Email → LINE (email fails, LINE fallback fires)" '{
  "use_case": "fallback",
  "fallback_seconds": '"$FALLBACK_SECONDS"',
  "pc": {
    "channel": "email",
    "sender": "'"$SES_SENDER"'",
    "recipient": "invalid@nonexistent-domain-99999.com",
    "email": {
      "subject": "[Test 1] Email to LINE - Primary Email Will Fail",
      "text": "This email is sent to an invalid address. LINE fallback should deliver this message."
    }
  },
  "fc": {
    "channel": "line",
    "sender": "not-used",
    "recipient": "'"$LINE_USER_ID"'",
    "line": {
      "message": "🔔 [Test 1] Email→LINE fallback: The primary email failed, so you are receiving this via LINE."
    }
  }
}'

# ----------------------------------------------------------
# TEST 2: LINE (fail) → Email fallback
# ----------------------------------------------------------
run_test "LINE → Email (LINE fails, email fallback fires)" '{
  "use_case": "fallback",
  "fallback_seconds": '"$FALLBACK_SECONDS"',
  "pc": {
    "channel": "line",
    "sender": "not-used",
    "recipient": "U0000000000000000000000000000fake",
    "line": {
      "message": "This LINE message is sent to a fake user and will fail."
    }
  },
  "fc": {
    "channel": "email",
    "sender": "'"$SES_SENDER"'",
    "recipient": "'"$EMAIL_RECIPIENT"'",
    "email": {
      "subject": "[Test 2] LINE to Email - LINE Failed, Email Fallback",
      "text": "The primary LINE message failed. This email is the fallback."
    }
  }
}'

# ----------------------------------------------------------
# TEST 3: SMS (fail) → LINE fallback
# ----------------------------------------------------------
run_test "SMS → LINE (SMS fails, LINE fallback fires)" '{
  "use_case": "fallback",
  "fallback_seconds": '"$FALLBACK_SECONDS"',
  "pc": {
    "channel": "sms",
    "sender": "'"$SMS_SIMULATOR_ORIGIN"'",
    "recipient": "'"$SMS_SIMULATOR_FAILURE"'",
    "sms": {
      "message": "[Test 3] SMS to LINE - This SMS is sent to a failure simulator number.",
      "message_type": "TRANSACTIONAL",
      "configuration_set": "sms-config-set"
    }
  },
  "fc": {
    "channel": "line",
    "sender": "not-used",
    "recipient": "'"$LINE_USER_ID"'",
    "line": {
      "message": "📱 [Test 3] SMS→LINE fallback: The primary SMS failed, so you are receiving this via LINE."
    }
  }
}'

# ----------------------------------------------------------
# TEST 4: LINE (success) → SMS fallback (should NOT fire)
# ----------------------------------------------------------
run_test "LINE → SMS (LINE succeeds, SMS fallback should NOT fire)" '{
  "use_case": "fallback",
  "fallback_seconds": '"$FALLBACK_SECONDS"',
  "pc": {
    "channel": "line",
    "sender": "not-used",
    "recipient": "'"$LINE_USER_ID"'",
    "line": {
      "message": "✅ [Test 4] LINE→SMS test: This LINE message should succeed. The SMS fallback should NOT fire."
    }
  },
  "fc": {
    "channel": "sms",
    "sender": "'"$SMS_SIMULATOR_ORIGIN"'",
    "recipient": "'"$SMS_SIMULATOR_SUCCESS"'",
    "sms": {
      "message": "[Test 4] SMS fallback - This should NOT be sent because LINE succeeded.",
      "message_type": "TRANSACTIONAL",
      "configuration_set": "sms-config-set"
    }
  }
}'

echo ""
echo "============================================================"
echo "  All 4 tests queued!"
echo "============================================================"
echo ""
echo "Expected results:"
echo "  Test 1: Email fails     → LINE fallback fires    (check LINE app)"
echo "  Test 2: LINE fails      → Email fallback fires   (check email)"
echo "  Test 3: SMS fails       → LINE fallback fires    (check LINE app)"
echo "  Test 4: LINE succeeds   → SMS fallback skipped   (check LINE app, no SMS)"
