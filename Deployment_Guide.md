# Deployment Guide

This guide walks you through deploying and testing the Omnichannel Fallback Messaging solution. The project uses AWS CDK (TypeScript) to define infrastructure and supports sending messages via Email, SMS, WhatsApp, and LINE with automatic fallback.

## Prerequisites

1. **Node.js** (>=14.x) — [Download](https://nodejs.org/)
2. **AWS CLI** — [Install and configure](https://aws.amazon.com/cli/) with `aws configure`
3. **AWS CDK CLI**:
   ```bash
   npm install -g aws-cdk
   ```
4. **Bootstrap your environment** (first time only):
   ```bash
   cdk bootstrap
   ```

### Channel Setup

You need at least two channels configured (one primary, one fallback). SMS is the simplest starting point since it supports simulator phone numbers.

| Channel | Service | Setup |
|---------|---------|-------|
| SMS | AWS End User Messaging | Provision a simulator origination number (or real number) via the EUM console. No personal phone number needed for testing. |
| Email | Amazon SES | Verify at least one sending identity. If in the SES sandbox, also verify the recipient email address. |
| WhatsApp | AWS End User Messaging Social | Link a WABA with a phone number. Requires manual event destination configuration (see Post-Deployment). |
| LINE | LINE Messaging API | Create a [LINE Developers](https://developers.line.biz/) account and Messaging API channel. Obtain your channel access token and channel secret. |

## Step 1: Configure Parameters

Edit `config.params.json` to match your environment:

| Parameter | Default | Description |
|-----------|---------|-------------|
| `CdkBackendStack` | `FallbackMessagingService` | CloudFormation stack name |
| `SqsVisibilityTimeout` | `300` | SQS visibility timeout in seconds |
| `sesConfigSetName` | `ses-config-set` | SES configuration set name |
| `createSESConfigSet` | `true` | Create SES configuration set for email event tracking |
| `smsConfigSetName` | `sms-config-set` | SMS configuration set name |
| `createSMSConfigSet` | `true` | Create SMS configuration set for SMS event tracking |
| `tags` | — | Resource tags (update Application, Environment, Owner, Project) |

## Step 2: Build and Deploy

```bash
npm install
npm run build
npx cdk synth
npx cdk deploy
```

Note the stack outputs after deployment:
- `ApiUrl` — API Gateway endpoint
- `ApiKeyValueOutput` — API key for authentication (changes on each deployment)
- `LINESecretName` — Secrets Manager secret name for LINE credentials

## Step 3: Post-Deployment Configuration

### LINE Credentials (if using LINE)

The deployment creates a Secrets Manager secret with placeholder values. Update it with your actual LINE credentials:

```bash
aws secretsmanager update-secret \
  --secret-id line-messenger-credentials \
  --secret-string '{
    "channel_access_token": "YOUR_CHANNEL_ACCESS_TOKEN",
    "channel_secret": "YOUR_CHANNEL_SECRET"
  }'
```

To get your credentials from the [LINE Developers Console](https://developers.line.biz/console/):
1. Select your Messaging API channel
2. **Channel Access Token**: Under "Messaging API" tab, click "Issue" if not already issued
3. **Channel Secret**: Found in "Basic settings" tab

### WhatsApp Event Destination (if using WhatsApp)

The CDK stack creates SES and SMS event destinations automatically, but WhatsApp requires manual configuration. Without this, WhatsApp delivery events won't reach the SNS topic and fallback logic won't work correctly when WhatsApp is the primary channel.

```bash
# Get your WABA ID
aws socialmessaging list-linked-whatsapp-business-accounts

# Get the SNS topic ARN from your stack
aws sns list-topics --query "Topics[?contains(TopicArn, 'EUMEvents')]"

# Set the event destination
aws socialmessaging put-whatsapp-business-account-event-destinations \
  --id <your-waba-id> \
  --event-destinations '[{"eventDestinationArn":"<your-eum-events-sns-topic-arn>"}]'
```

### LINE User ID for Testing

LINE uses unique user IDs (format: `Uxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx`) rather than usernames. To get a user ID:

1. Find your bot's QR code in the LINE Developers Console
2. Add the bot as a friend in the LINE mobile app
3. Send any message to the bot
4. Check the LINE Developers Console webhook logs for the `userId`

The repo includes a helper script that deploys a temporary webhook endpoint for this:

```bash
./line-webhook-helper.sh deploy    # Create temporary API Gateway + Lambda
./line-webhook-helper.sh url       # Get the URL to paste into LINE webhook settings
./line-webhook-helper.sh logs      # Tail logs to see user IDs as messages arrive
./line-webhook-helper.sh destroy   # Clean up when done
```

## Step 4: Test the Deployment

### Quick Test with curl

```bash
curl -X POST <ApiUrl> \
  -H "Content-Type: application/json" \
  -H "x-api-key: <ApiKey>" \
  -d '{
    "use_case": "fallback",
    "fallback_seconds": 30,
    "pc": {
      "channel": "sms",
      "sender": "<origination-number>",
      "recipient": "+14254147167",
      "sms": {
        "message": "Primary SMS (will fail - simulator failure number)",
        "message_type": "TRANSACTIONAL",
        "configuration_set": "sms-config-set"
      }
    },
    "fc": {
      "channel": "line",
      "sender": "not-used",
      "recipient": "<your-line-user-id>",
      "line": {
        "message": "Fallback via LINE - SMS failed so you are receiving this."
      }
    }
  }'
```

After 30 seconds, you should receive the fallback message in your LINE app.

### Integration Test Suite

A test suite is included that tests all fallback combinations involving LINE:

```bash
# Copy and fill in your values
cp test-config.env.example test-config.env

# Run the suite
bash test-line-fallback-suite.sh
```

The suite auto-detects which channels are configured:
- **SMS ↔ LINE** — always runs (core tests)
- **Email ↔ LINE** — runs if `SES_SENDER` and `EMAIL_RECIPIENT` are set
- **WhatsApp ↔ LINE** — runs if `WHATSAPP_PHONE_NUMBER_ID` and `WHATSAPP_RECIPIENT` are set

### Verifying Results

1. **Check your messaging apps** for received messages after the fallback delay
2. **Check DynamoDB** for message status:
   ```bash
   aws dynamodb scan --table-name <MessageTableName> --max-items 10
   ```
3. **Check CloudWatch Logs** for Lambda execution details:
   ```bash
   aws logs tail /aws/lambda/<PrimaryHandlerLambda> --follow
   ```

## Troubleshooting

| Issue | Solution |
|-------|----------|
| LINE API returns 401 | Verify channel access token in Secrets Manager is correct and not expired |
| LINE API returns 403 | User may have blocked the bot, or user ID is incorrect |
| LINE message not received | Ensure bot is added as friend; verify user ID starts with `U` |
| Fallback not triggering | Check DynamoDB message status; verify fallback_seconds has elapsed; check SecondaryHandlerLambda logs |
| WhatsApp fallback fires unnecessarily | Verify WhatsApp event destination points to the correct SNS topic (EUMEvents) |
| "Failed to retrieve LINE credentials" | Verify Secrets Manager secret `line-messenger-credentials` exists and contains both `channel_access_token` and `channel_secret` |

## Cleanup

```bash
cdk destroy
```

## Additional Resources

- [LINE Messaging API Documentation](https://developers.line.biz/en/docs/messaging-api/)
- [AWS End User Messaging SMS Simulator](https://docs.aws.amazon.com/sms-voice/latest/userguide/test-phone-numbers.html)
- [AWS End User Messaging Social Setup](https://docs.aws.amazon.com/social-messaging/latest/userguide/setting-up.html)
- [Amazon SES Getting Started](https://docs.aws.amazon.com/ses/latest/dg/send-an-email-from-console.html)
- [AWS CDK Documentation](https://docs.aws.amazon.com/cdk/)
