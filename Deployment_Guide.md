# Deployment Guide

This guide walks you through deploying and testing the Omnichannel Fallback Messaging solution. The project uses AWS CDK (TypeScript) to define infrastructure and supports sending messages via Email, SMS, WhatsApp, and LINE with automatic fallback.

## Prerequisites

1. **Node.js** (>=20.x LTS) — [Download](https://nodejs.org/). Node.js 14.x and 16.x are end-of-life and should not be used. 18.x is the absolute minimum; 20.x LTS is recommended as of 2026.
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

## Security Considerations

This sample prioritizes clarity over production hardening. Before deploying to production, review the items below and adjust for your workload and compliance obligations.

### Least-privilege IAM

The Lambda execution roles scope DynamoDB, SQS, and Secrets Manager permissions to specific resource ARNs. The send actions for SES (`ses:SendEmail`, `ses:SendTemplatedEmail`), SMS (`sms-voice:SendTextMessage`), and WhatsApp (`social-messaging:SendWhatsAppMessage`) are granted on `resources: ["*"]` because these APIs do not currently support resource-level permissions. This is documented in the CDK Nag suppressions. When you adapt this code, keep resource-level scoping for everything that supports it, and consider restricting send actions further using [service-specific condition keys](https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_policies_condition-keys.html) where available. See the [AWS Well-Architected Security Pillar](https://docs.aws.amazon.com/wellarchitected/latest/security-pillar/welcome.html) and [Lambda execution role guidance](https://docs.aws.amazon.com/lambda/latest/dg/lambda-intro-execution-role.html).

### Secrets management and rotation

LINE credentials (channel access token and channel secret) are stored in AWS Secrets Manager and retrieved on cold start via `get_line_credentials()`. Automatic rotation is not configured, because the LINE channel access token is issued and rotated manually through the [LINE Developers Console](https://developers.line.biz/console/) and there is no API to rotate it programmatically. You should:

1. Rotate the LINE channel access token periodically (recommended: every 90 days, or per your organization's key rotation policy).
2. After issuing a new token in the LINE Developers Console, update the Secrets Manager secret:
   ```bash
   aws secretsmanager update-secret \
     --secret-id line-messenger-credentials \
     --secret-string '{"channel_access_token":"NEW_TOKEN","channel_secret":"SECRET"}'
   ```
3. Force the Lambda functions to re-read the secret. The `get_line_credentials()` function uses `@lru_cache(maxsize=1)`, so cached credentials only clear on Lambda cold start. To invalidate immediately, either redeploy the stack (`cdk deploy`) or update the Lambda function's environment variables to trigger a new execution environment.

For channels that support automated rotation (for example, database credentials), see [Secrets Manager rotation](https://docs.aws.amazon.com/secretsmanager/latest/userguide/rotating-secrets.html).

### Data protection and PII retention

This solution stores message metadata and recipient identifiers in DynamoDB. LINE User IDs, phone numbers, and email addresses are personally identifiable information (PII) under regulations including Japan's [APPI](https://www.ppc.go.jp/en/), the EU's [GDPR](https://gdpr.eu/), and the [CCPA](https://oag.ca.gov/privacy/ccpa). What the sample configures:

- **Encryption at rest**: DynamoDB uses AWS-managed encryption by default; Secrets Manager uses KMS.
- **Encryption in transit**: the LINE API is called over HTTPS; SQS enforces `aws:SecureTransport`.
- **Point-in-time recovery**: enabled on the `MessageTable`.

What you should configure for production:

- **TTL on the message table**. The sample does not set a DynamoDB TTL attribute, so records persist indefinitely. Add a TTL attribute (for example, `expiresAt` with a Unix timestamp) and have the Lambda handlers populate it based on your retention policy. See [DynamoDB TTL](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/TTL.html).
- **Removal policy**. Both tables use `RemovalPolicy.RETAIN` so data is preserved if the stack is deleted. Consider whether this is appropriate for your data handling model; for non-production environments `DESTROY` may be more suitable.
- **Data residency**. Deploy the stack into the AWS Region(s) required by your data residency obligations.
- **Deletion and access requests**. Build a process for handling GDPR/APPI subject access and deletion requests against the `MessageTable` and `WhatsAppMappingTable`.

### Input validation

The `send_line` module validates that recipient IDs match the LINE format (`^U[0-9a-f]{32}$`) before calling the external LINE API, and truncates message content to the 5000-character LINE limit. API Gateway has request body and parameter validation enabled. When extending this solution:

- Validate new input fields at the API Gateway model level where possible.
- Apply the same format validation pattern for recipients of other channels.
- Sanitize any message content that originates from untrusted sources before forwarding to an external messaging API.

### Delivery semantics

HTTP 200 from the LINE Messaging API means the request was **accepted**, not that the message was **delivered**. LINE does not provide delivery receipts for Push messages. For use cases where delivery certainty matters (for example, healthcare appointment reminders, fraud alerts, or regulated notifications), treat LINE acceptance as "queued for delivery" only, and combine with: a second channel (SMS or email) for critical confirmations, read/delivery receipts at the application layer via a webhook callback where supported, and user-initiated reconfirmation flows. The same caveat applies to any push-style messaging API without a delivery receipt.

### Rate limits and retries

The LINE Messaging API enforces [rate limits](https://developers.line.biz/en/reference/messaging-api/#rate-limits) (currently 2,000 requests/second per channel access token). The sample handles HTTP 429 as a failure without retry, relying on SQS dead-letter queue re-drives (`maxReceiveCount: 5`) and API Gateway throttling (`rateLimit: 100`, `burstLimit: 200`) for resilience. For production at scale:

- Add in-Lambda retry logic with exponential backoff and jitter for HTTP 429 and 5xx responses. Consider `urllib3.Retry` or `botocore.config.Config(retries=...)`-style patterns.
- Set CloudWatch alarms on Lambda errors, throttles, and duration, and on 4xx/5xx rates for the LINE integration.
- Consider an upstream token bucket (for example, AWS Step Functions or Kinesis) if you expect sustained volume near the LINE limit.

### Logging, monitoring, and tracing

The sample enables API Gateway JSON access logging and Lambda CloudWatch Logs. For production, also configure:

- **Log retention policies** on each CloudWatch log group (the default is "never expire"). A retention of 30 to 90 days is a reasonable starting point.
- **CloudWatch alarms** on Lambda errors, DLQ depth, and per-channel failure rates.
- **AWS X-Ray** tracing on Lambda and API Gateway for end-to-end request visibility across the fallback chain.
- **Structured logging** (JSON) with consistent fields such as `messageId`, `channel`, and `useCase` so you can filter in CloudWatch Logs Insights.



## Additional Resources

- [LINE Messaging API Documentation](https://developers.line.biz/en/docs/messaging-api/)
- [AWS End User Messaging SMS Simulator](https://docs.aws.amazon.com/sms-voice/latest/userguide/test-phone-numbers.html)
- [AWS End User Messaging Social Setup](https://docs.aws.amazon.com/social-messaging/latest/userguide/setting-up.html)
- [Amazon SES Getting Started](https://docs.aws.amazon.com/ses/latest/dg/send-an-email-from-console.html)
- [AWS CDK Documentation](https://docs.aws.amazon.com/cdk/)
