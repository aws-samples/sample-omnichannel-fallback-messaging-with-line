#!/bin/bash

echo "=========================================="
echo "Testing Email → LINE Fallback"
echo "=========================================="
echo ""
echo "Sending test request..."

curl -X POST "https://zy6hh0o6ld.execute-api.us-east-1.amazonaws.com/prod/messages" \
  -H "Content-Type: application/json" \
  -H "x-api-key: gB5fsTGjZx6yfGkGme44" \
  -d '{
    "use_case": "fallback",
    "fallback_seconds": 30,
    "pc": {
      "channel": "email",
      "sender": "sender@rsunga.people.aws.dev",
      "recipient": "invalid@nonexistent-domain-99999.com",
      "email": {
        "subject": "Test Primary Email - Will Fail",
        "text": "This email will fail and trigger LINE fallback"
      }
    },
    "fc": {
      "channel": "line",
      "sender": "not-used",
      "recipient": "U1440e495a14d9972fc99fab0d3cbed8c",
      "line": {
        "message": "🔔 Fallback Alert! The email failed to deliver, so here is your message via LINE!"
      }
    }
  }'

echo ""
echo ""
echo "✅ Request sent!"
echo ""
echo "What happens next:"
echo "  1. Email sent to invalid address (will fail)"
echo "  2. Wait 30 seconds..."
echo "  3. Check your LINE app for the fallback message!"
echo ""
echo "Monitor logs:"
echo "  aws logs tail /aws/lambda/FallbackMessagingService-PrimaryHandlerLambda37EC3-DEzaVFUJXIHC --follow"
echo "  aws logs tail /aws/lambda/FallbackMessagingService-SecondaryHandlerLambdaE37-pRpfIKWzx690 --follow"
