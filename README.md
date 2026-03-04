# Omnichannel Fallback Messaging

A serverless messaging solution that sends messages through multiple channels (Email, SMS, WhatsApp, LINE) with automatic fallback. If the primary channel fails to deliver within a configurable timeout, the message is automatically sent via a fallback channel.

## Architecture

![Architecture Diagram](docs/architecture-diagram.png)

The solution uses an event-driven serverless architecture:

1. **Amazon API Gateway** exposes a REST endpoint secured by an API key. The user sends a message payload specifying primary and fallback channels.
2. **Amazon SQS** queues the message for asynchronous processing.
3. **AWS Lambda (Primary Handler)** sends the message via the primary channel (Email, SMS, WhatsApp, or LINE) and records the message in DynamoDB.
4. **SQS Visibility Timeout** keeps the message invisible in the fallback queue for the configured `fallback_seconds`. If no successful delivery event arrives in time, the message becomes visible for fallback processing.
5. **AWS Lambda (Secondary Handler)** checks DynamoDB for delivery status. If the primary channel failed or timed out, it sends via the fallback channel.
6. **Amazon SNS** captures delivery events (delivered, bounced, failed) for Email, SMS, and WhatsApp. Per-channel Event Processor Lambdas update DynamoDB accordingly.
7. **Amazon DynamoDB** stores message status and WhatsApp message ID mappings.
8. **AWS Secrets Manager** stores LINE channel credentials securely, retrieved by Lambda at runtime with in-memory caching.

For LINE, delivery status is determined immediately from the LINE API response (HTTP 200 = delivered), unlike Email/SMS/WhatsApp which rely on asynchronous SNS delivery callbacks.

## Prerequisites

- **Node.js** (>=14.x) and **npm**
- **AWS CLI** configured with credentials
- **AWS CDK CLI** (`npm install -g aws-cdk`)
- **Bootstrapped AWS environment** (`cdk bootstrap`)

### Channel Requirements

At minimum, configure one primary and one fallback channel:

| Channel | Service | Required Setup |
|---------|---------|---------------|
| SMS | AWS End User Messaging | Provision a simulator origination number (or real number). SMS configuration set is created by CDK. |
| Email | Amazon SES | Verify at least one sending identity. If in SES sandbox, verify recipient email too. SES configuration set is created by CDK. |
| WhatsApp | AWS End User Messaging Social | WABA with linked phone number. WhatsApp event destination to the SNS topic must be configured manually via CLI (see below). |
| LINE | LINE Messaging API | LINE Developers account, Messaging API channel, channel access token and channel secret. Credentials stored in Secrets Manager after deployment. |

SMS is the simplest channel to test with since it supports simulator phone numbers — no real phone number is needed.

### WhatsApp Event Destination Setup

The CDK stack creates SES and SMS event destinations automatically, but WhatsApp event destinations must be configured manually. Without this, WhatsApp delivery events won't reach the SNS topic and fallback logic won't work correctly for WhatsApp as a primary channel.

```bash
# Get your WABA ID
aws socialmessaging list-linked-whatsapp-business-accounts

# Get the SNS topic ARN from your stack outputs or:
aws sns list-topics --query "Topics[?contains(TopicArn, 'EUMEvents')]"

# Set the event destination
aws socialmessaging put-whatsapp-business-account-event-destinations \
  --id <your-waba-id> \
  --event-destinations '[{"eventDestinationArn":"<your-eum-events-sns-topic-arn>"}]'
```

## Deployment

```bash
# Install dependencies
npm install

# Build TypeScript
npm run build

# Synthesize CloudFormation template
npx cdk synth

# Deploy to AWS
npx cdk deploy
```

### Post-Deployment Steps

1. **Note Stack Outputs**: The deployment outputs:
   - `ApiUrl` — API Gateway endpoint for sending messages
   - `ApiKeyValueOutput` — API key for authentication (changes on each deployment)
   - `LINESecretName` — Secrets Manager secret name for LINE credentials

2. **Configure LINE credentials** (if using LINE):
   ```bash
   aws secretsmanager update-secret \
     --secret-id line-messenger-credentials \
     --secret-string '{
       "channel_access_token": "YOUR_CHANNEL_ACCESS_TOKEN",
       "channel_secret": "YOUR_CHANNEL_SECRET"
     }'
   ```

3. **Configure WhatsApp event destination** (if using WhatsApp): See the WhatsApp Event Destination Setup section above.

4. **Test the integration**: Use the test suite or follow the [Deployment Guide](Deployment_Guide.md).

## API Usage

Send a POST request to the API Gateway endpoint with an `x-api-key` header.

### Request Body

```json
{
  "use_case": "fallback",
  "fallback_seconds": 30,
  "pc": {
    "channel": "<sms|whatsapp|email|line>",
    "sender": "<sender-identifier>",
    "recipient": "<recipient-identifier>",
    "sms": { "message": "...", "message_type": "TRANSACTIONAL", "configuration_set": "sms-config-set" },
    "email": { "subject": "...", "text": "...", "html": "..." },
    "whatsapp": { "message": "..." },
    "line": { "message": "..." }
  },
  "fc": {
    "channel": "<sms|whatsapp|email|line>",
    "sender": "<sender-identifier>",
    "recipient": "<recipient-identifier>",
    "sms": { ... },
    "email": { ... },
    "whatsapp": { ... },
    "line": { ... }
  }
}
```

### Field Reference

- **use_case** (required): `"fallback"` (primary then fallback) or `"broadcast"` (both simultaneously)
- **fallback_seconds** (optional): Seconds to wait for primary delivery before triggering fallback
- **pc / fc** (required): Primary channel and fallback channel objects

| Field | SMS | Email | WhatsApp | LINE |
|-------|-----|-------|----------|------|
| sender | Origination number or phone pool ID | Verified email address | Phone number ID | Any value (not used) |
| recipient | Phone number (E.164) | Email address | Phone number (E.164) | LINE user ID (`Uxxxx...`) |
| Channel object | `sms.message`, `sms.message_type`, `sms.configuration_set` | `email.subject`, `email.text`, `email.html` | `whatsapp.message` | `line.message` (max 5000 chars) |

Include only the channel-specific object that matches your selected channel. Phone numbers must be in E.164 format (e.g., `+14155551234`).

### Example: SMS Primary with LINE Fallback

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
      "recipient": "<simulator-success-number>",
      "sms": {
        "message": "Primary SMS message",
        "message_type": "TRANSACTIONAL",
        "configuration_set": "sms-config-set"
      }
    },
    "fc": {
      "channel": "line",
      "sender": "not-used",
      "recipient": "<line-user-id>",
      "line": {
        "message": "Fallback via LINE"
      }
    }
  }'
```

## Testing

An integration test suite is included for testing LINE fallback combinations across all configured channels:

```bash
# Copy and configure test environment
cp test-config.env.example test-config.env
# Edit test-config.env with your values

# Run the test suite
bash test-line-fallback-suite.sh
```

The test suite auto-detects which channels are configured and runs the appropriate tests:
- SMS ↔ LINE tests always run (core)
- Email ↔ LINE tests run if `SES_SENDER` and `EMAIL_RECIPIENT` are set
- WhatsApp ↔ LINE tests run if `WHATSAPP_PHONE_NUMBER_ID` and `WHATSAPP_RECIPIENT` are set

See the [Deployment Guide](Deployment_Guide.md) for detailed testing and troubleshooting instructions.

## Configuration

The `config.params.json` file controls deployment options:

| Parameter | Default | Description |
|-----------|---------|-------------|
| `CdkBackendStack` | `FallbackMessagingService` | CloudFormation stack name |
| `SqsVisibilityTimeout` | `300` | SQS visibility timeout in seconds |
| `sesConfigSetName` | `ses-config-set` | SES configuration set name |
| `createSESConfigSet` | `true` | Whether to create the SES configuration set |
| `smsConfigSetName` | `sms-config-set` | SMS configuration set name |
| `createSMSConfigSet` | `true` | Whether to create the SMS configuration set |
| `tags` | — | Resource tags (Application, Environment, Owner, Project) |

## Security

- API Gateway endpoints secured with API keys
- LINE credentials stored in AWS Secrets Manager with encryption at rest
- IAM policies follow least privilege principle
- CDK Nag validation ensures security best practices
- KMS encryption for SNS topics and secrets

## Cleanup

```bash
cdk destroy
```

## License

This project is licensed under the MIT-0 License. See the [LICENSE](LICENSE) file for details.
