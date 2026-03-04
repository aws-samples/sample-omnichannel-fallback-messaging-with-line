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
[ -z "$SMS_SIMULATOR_ORIGIN" ] && missing+=("SMS_SIMULATOR_ORIGIN")
[ -z "$SMS_SIMULATOR_SUCCESS" ] && missing+=("SMS_SIMULATOR_SUCCESS")
[ -z "$SMS_SIMULATOR_FAILURE" ] && missing+=("SMS_SIMULATOR_FAILURE")

if [ ${#missing[@]} -gt 0 ]; then
  echo "❌ Missing required config values: ${missing[*]}"
  echo "   Update test-config.env with the missing values."
  exit 1
fi

FALLBACK_SECONDS="${FALLBACK_SECONDS:-30}"

# Check if Email is configured (optional)
EMAIL_ENABLED=false
if [ -n "$SES_SENDER" ] && [ -n "$EMAIL_RECIPIENT" ]; then
  EMAIL_ENABLED=true
fi

# Check if WhatsApp is configured (optional)
WHATSAPP_ENABLED=false
if [ -n "$WHATSAPP_PHONE_NUMBER_ID" ] && [ -n "$WHATSAPP_RECIPIENT" ]; then
  WHATSAPP_ENABLED=true
fi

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

echo ""
echo "============================================================"
echo "  LINE Fallback Integration Test Suite"
echo "  $(date)"
echo "============================================================"
echo ""

TEST_COUNT=2
[ "$EMAIL_ENABLED" = true ] && TEST_COUNT=$((TEST_COUNT + 2))
[ "$WHATSAPP_ENABLED" = true ] && TEST_COUNT=$((TEST_COUNT + 2))

echo "Running $TEST_COUNT tests with ${FALLBACK_SECONDS}s fallback delay..."
[ "$EMAIL_ENABLED" = false ] && echo "  (Email tests skipped — set SES_SENDER and EMAIL_RECIPIENT to enable)"
[ "$WHATSAPP_ENABLED" = false ] && echo "  (WhatsApp tests skipped — set WHATSAPP_PHONE_NUMBER_ID and WHATSAPP_RECIPIENT to enable)"

# ----------------------------------------------------------
# TEST: Email (fail) → LINE fallback (requires Email config)
# ----------------------------------------------------------
if [ "$EMAIL_ENABLED" = true ]; then
run_test "Email → LINE (email fails, LINE fallback fires)" '{
  "use_case": "fallback",
  "fallback_seconds": '"$FALLBACK_SECONDS"',
  "pc": {
    "channel": "email",
    "sender": "'"$SES_SENDER"'",
    "recipient": "invalid@nonexistent-domain-99999.com",
    "email": {
      "subject": "[Test] Email to LINE - Primary Email Will Fail",
      "text": "This email is sent to an invalid address. LINE fallback should deliver this message."
    }
  },
  "fc": {
    "channel": "line",
    "sender": "not-used",
    "recipient": "'"$LINE_USER_ID"'",
    "line": {
      "message": "🔔 [Test] Email→LINE fallback: The primary email failed, so you are receiving this via LINE."
    }
  }
}'
fi

# ----------------------------------------------------------
# TEST: LINE (fail) → Email fallback (requires Email config)
# ----------------------------------------------------------
if [ "$EMAIL_ENABLED" = true ]; then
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
      "subject": "[Test] LINE to Email - LINE Failed, Email Fallback",
      "text": "The primary LINE message failed. This email is the fallback."
    }
  }
}'
fi

# ----------------------------------------------------------
# TEST: SMS (fail) → LINE fallback (always runs)
# ----------------------------------------------------------
run_test "SMS → LINE (SMS fails, LINE fallback fires)" '{
  "use_case": "fallback",
  "fallback_seconds": '"$FALLBACK_SECONDS"',
  "pc": {
    "channel": "sms",
    "sender": "'"$SMS_SIMULATOR_ORIGIN"'",
    "recipient": "'"$SMS_SIMULATOR_FAILURE"'",
    "sms": {
      "message": "[Test] SMS to LINE - This SMS is sent to a failure simulator number.",
      "message_type": "TRANSACTIONAL",
      "configuration_set": "sms-config-set"
    }
  },
  "fc": {
    "channel": "line",
    "sender": "not-used",
    "recipient": "'"$LINE_USER_ID"'",
    "line": {
      "message": "📱 [Test] SMS→LINE fallback: The primary SMS failed, so you are receiving this via LINE."
    }
  }
}'

# ----------------------------------------------------------
# TEST: LINE (success) → SMS fallback (should NOT fire, always runs)
# ----------------------------------------------------------
run_test "LINE → SMS (LINE succeeds, SMS fallback should NOT fire)" '{
  "use_case": "fallback",
  "fallback_seconds": '"$FALLBACK_SECONDS"',
  "pc": {
    "channel": "line",
    "sender": "not-used",
    "recipient": "'"$LINE_USER_ID"'",
    "line": {
      "message": "✅ [Test] LINE→SMS test: This LINE message should succeed. The SMS fallback should NOT fire."
    }
  },
  "fc": {
    "channel": "sms",
    "sender": "'"$SMS_SIMULATOR_ORIGIN"'",
    "recipient": "'"$SMS_SIMULATOR_SUCCESS"'",
    "sms": {
      "message": "[Test] SMS fallback - This should NOT be sent because LINE succeeded.",
      "message_type": "TRANSACTIONAL",
      "configuration_set": "sms-config-set"
    }
  }
}'

echo ""
echo "============================================================"
if [ "$WHATSAPP_ENABLED" = true ]; then

# ----------------------------------------------------------
# TEST: WhatsApp (success) → LINE fallback (should NOT fire)
# ----------------------------------------------------------
run_test "WhatsApp → LINE (WhatsApp succeeds, LINE fallback should NOT fire)" '{
  "use_case": "fallback",
  "fallback_seconds": '"$FALLBACK_SECONDS"',
  "pc": {
    "channel": "whatsapp",
    "sender": "'"$WHATSAPP_PHONE_NUMBER_ID"'",
    "recipient": "'"$WHATSAPP_RECIPIENT"'",
    "whatsapp": {
      "message": "✅ [Test] WhatsApp→LINE test: This WhatsApp message should succeed. The LINE fallback should NOT fire."
    }
  },
  "fc": {
    "channel": "line",
    "sender": "not-used",
    "recipient": "'"$LINE_USER_ID"'",
    "line": {
      "message": "[Test] LINE fallback - This should NOT be sent because WhatsApp succeeded."
    }
  }
}'

# ----------------------------------------------------------
# TEST: LINE (fail) → WhatsApp fallback
# ----------------------------------------------------------
run_test "LINE → WhatsApp (LINE fails, WhatsApp fallback fires)" '{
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
    "channel": "whatsapp",
    "sender": "'"$WHATSAPP_PHONE_NUMBER_ID"'",
    "recipient": "'"$WHATSAPP_RECIPIENT"'",
    "whatsapp": {
      "message": "📱 [Test] LINE→WhatsApp fallback: The primary LINE message failed, so you are receiving this via WhatsApp."
    }
  }
}'

fi

echo ""
echo "============================================================"
echo "  All $TEST_COUNT tests queued!"
echo "============================================================"
echo ""
echo "Expected results (after ${FALLBACK_SECONDS}s fallback delay):"
echo "  SMS fails       → LINE fallback fires      (check LINE app)"
echo "  LINE succeeds   → SMS fallback skipped     (check LINE app, no SMS)"
if [ "$EMAIL_ENABLED" = true ]; then
echo "  Email fails     → LINE fallback fires      (check LINE app)"
echo "  LINE fails      → Email fallback fires     (check email)"
fi
if [ "$WHATSAPP_ENABLED" = true ]; then
echo "  WhatsApp ok     → LINE fallback skipped    (check WhatsApp, no LINE)"
echo "  LINE fails      → WhatsApp fallback fires  (check WhatsApp)"
fi
