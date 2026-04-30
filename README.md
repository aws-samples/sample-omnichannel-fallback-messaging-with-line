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

## Getting Started

See the [Deployment Guide](Deployment_Guide.md) for prerequisites, deployment steps, channel configuration, testing, and troubleshooting.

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

## Security

- API Gateway endpoints secured with API keys
- LINE credentials stored in AWS Secrets Manager with encryption at rest
- IAM policies follow least privilege principle
- CDK Nag validation ensures security best practices
- KMS encryption for SNS topics and secrets
- SQS queues enforce TLS in transit via resource policies
- DynamoDB tables configured with point-in-time recovery

## Important

This is sample code for demonstration and educational purposes only. It is not intended for production use without further review and hardening. You should work with your own security and compliance teams to meet your organizational requirements before deploying this solution.

## License

This project is licensed under the MIT-0 License. See the [LICENSE](LICENSE) file for details.
