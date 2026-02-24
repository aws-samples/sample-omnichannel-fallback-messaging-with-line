# Omnichannel Fallback Solution

A repository for a Omni-channel Fallback solution that uses Amazon API Gateway, AWS Lambda, Amazon Simple Email Service (SES), AWS End User Messaging, and LINE Messenger.

## Solution info:

Users can send Email, SMS, WhatsApp, or LINE messages as the primary and fallback channels using the API Gateway endpoint. The payload specifies the primary and fallback channel as well as sender, receiver addresses, message and how much time (fallback_seconds) the solution will wait for a successful delivery before it sends the message using the secondary channel.

## Architecture

![ArchitectureDiagram](docs/ArchitectureDiagram.png)

- **Amazon API Gateway:** This exposes an API endpoint secured by an API key to send messages via multiple channels (Email, SMS, WhatsApp, and LINE). The user sends the message payload with details of the primary and fallback channels via this gateway. A separate webhook endpoint (`/line-webhook`) receives delivery events from LINE.

- **Amazon SQS (Simple Queue Service):** Messages received by the API Gateway are placed into a queue in SQS. This ensures that messages are processed asynchronously and reliably, even during traffic spikes or when the system is busy.

- **AWS Lambda (Primary Message Handler):** This Lambda function is triggered by SQS. It retrieves the message from the SQS queue and sends it via the primary channel (Email, SMS, WhatsApp, or LINE). The primary handler also tracks the message status and logs it in DynamoDB.

- **Amazon SQS Visibility Timeout:** This configuration ensures that a message remains invisible in the queue for a certain period (specified in the API request body) while the primary handler attempts to deliver it. If delivery fails or times out, the message becomes visible again for retry or fallback.

- **AWS Lambda (Secondary Message Handler):** If the primary message fails or a fallback period elapses, this Lambda function semds the message received from SQS, via the fallback channel. This ensures message delivery even if the primary channel fails.

- **Amazon SNS (Simple Notification Service):** SNS plays a key role in tracking message events. It captures success or failure events related to the message's delivery (such as delivered, bounced, or failed) for Email, SMS, and WhatsApp. These events are forwarded to the Lambda Event Processor for further handling. Each channel has its own Lambda function but for simplicity the architecture diagram groups them under **Event Processor**.

- **AWS Lambda Event Processor:** This function is triggered by SNS and processes delivery status updates. It updates the status of each message (delivered, failed) in DynamoDB and also maps AWS message IDs to WhatsApp and LINE message IDs for tracking messages across different platforms.

- **Amazon DynamoDB (Message ID Mapping Tables):** These DynamoDB tables store mappings between AWS message IDs and platform-specific message IDs (WhatsApp and LINE). Since these platforms return their own message IDs, these mappings help the solution track status updates across different platforms. The LINE mapping table uses TTL (7-day retention) for automatic cleanup.

- **Amazon DynamoDB (Messages Status Table):** This table stores the delivery status of all messages, including whether the message was delivered, failed, or is pending fallback. It is updated by the Lambda Event Processor based on events received from SNS or webhooks.

- **AWS Secrets Manager:** Stores LINE Messenger credentials (channel access token and channel secret) securely. These credentials are retrieved by Lambda functions when sending LINE messages or validating webhook signatures.

### Prerequisites:

1. Have at least one verified SES sending identity and if you are in the SES sandbox, one verified email address for receiving.

### Deployment:

Follow the deployment and test steps in the [Deployment Guide](Deployment_Guide.md)

## LINE Messenger Integration

This solution includes LINE Messenger as a messaging channel. LINE integration requires additional setup steps after deployment.

### LINE Setup Prerequisites

1. **LINE Developers Account**: Create an account at [LINE Developers Console](https://developers.line.biz/)
2. **LINE Messaging API Channel**: Create a new Messaging API channel in your LINE provider
3. **Channel Credentials**: Obtain your channel access token and channel secret

### Post-Deployment LINE Configuration

After deploying the CDK stack, complete these steps to enable LINE messaging:

#### 1. Update LINE Credentials in Secrets Manager

The deployment creates a Secrets Manager secret with placeholder values. Update it with your actual LINE credentials:

```bash
aws secretsmanager update-secret \
  --secret-id line-messenger-credentials \
  --secret-string '{
    "channel_access_token": "YOUR_CHANNEL_ACCESS_TOKEN",
    "channel_secret": "YOUR_CHANNEL_SECRET"
  }'
```

#### 2. Configure LINE Webhook URL

1. Get the webhook URL from CDK stack outputs (look for `LINEWebhookUrl`)
2. Go to LINE Developers Console → Your Channel → Messaging API settings
3. Set the Webhook URL to the value from stack outputs (e.g., `https://xxxxx.execute-api.region.amazonaws.com/prod/line-webhook`)
4. Enable "Use webhook"
5. Click "Verify" to test the webhook connection

#### 3. Get LINE User IDs for Testing

LINE uses unique user IDs (format: `Uxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx`) instead of usernames. To get a user ID:

1. Add your LINE bot as a friend in the LINE app
2. Send any message to the bot
3. Check CloudWatch Logs for the LINEEventProcessorLambda - the user ID will appear in the webhook event logs

Alternatively, use the LINE Messaging API to retrieve user IDs programmatically.

### LINE Message Format

When using LINE as a channel, include the `line` object in your API request:

```json
{
  "use_case": "fallback",
  "fallback_seconds": 30,
  "pc": {
    "channel": "line",
    "sender": "not-used",
    "recipient": "U1234567890abcdef1234567890abcdef",
    "line": {
      "message": "Your message text here"
    }
  },
  "fc": {
    "channel": "email",
    "sender": "sender@example.com",
    "recipient": "recipient@example.com",
    "email": {
      "subject": "Fallback notification",
      "text": "Your message text here"
    }
  }
}
```

**Notes:**
- `recipient` must be a valid LINE user ID (starts with 'U')
- `sender` field is not used by LINE but required by the API schema
- LINE messages have a 5000 character limit (automatically truncated if exceeded)
- LINE webhook events use HMAC-SHA256 signature validation for security

### LINE Architecture Details

The LINE integration follows these patterns:

- **Message Sending**: Lambda functions call LINE Messaging API directly using channel access token
- **Delivery Tracking**: LINE webhook events are received at `/line-webhook` endpoint
- **Message ID Mapping**: DynamoDB table maps LINE message IDs to AWS message IDs for status tracking
- **Security**: Webhook signatures validated using HMAC-SHA256 with channel secret
- **Credential Management**: Credentials cached in Lambda execution context to reduce Secrets Manager API calls

### Send messages payload:

Below you can find the API request body and explanation for each field:

```
{
    "use_case": "<fallback or broadcast>",
    "fallback_seconds":"<number of seconds until fallback channel>",
    "pc": {
        "channel": "<sms/whatsapp/email>",
        "sender": "<phone pool/phone number id/email>",
        "recipient":"<phone number or email>",
        "email": {
            "subject": "<email subject>",
            "text": "<text>",
            "html": "<html>",
            "template": "<SES template name>",
            "configuration_set": "<configuration set name>"
        },
        "sms": {
            "message": "<the SMS content>",
            "message_type": "<PROMOTIONAL/TRANSACTIONAL>",
            "configuration_set": "<configuration set name>"
        },
        "whatsapp": {
            "message": "<the Whatsapp message content>",
        }
    },
    "fc": {
        "channel": "<sms/whatsapp/email>",
        "sender": "<phone pool/phone number id/email>",
        "recipient":"<phone number or email>",
        "email": {
            "subject": "<email subject>",
            "text": "<email body text>",
            "html": "<email body html>",
            "template": "<SES template name>",
            "configuration_set": "<configuration set name>"
        },
        "sms": {
            "message": "<the SMS content>",
            "message_type": "<PROMOTIONAL/TRANSACTIONAL>",
            "configuration_set": "<configuration set name>"
        },
        "whatsapp": {
            "message": "<the Whatsapp message content>",
        }
    }
}
```

- **use_case (mandatory)**: This takes two values **fallback** or **broadcast**. Fallback will send the message using the primary channel and if there is no successful delivery event after the specified **fallback_seconds** period, it will send the message using the fallback channel. The blast option sends from both the primary and fallback channels at the same time.

- **fallback_seconds (optional)**: Specifies how many seconds the solution should wait for successful message delivery from the primary channel before sending the message using the fallback channel.

- **pc (mandatory)**: PC stands for primary channel and it is the first channel the solution uses to send the message. This object is required even if the **use_case** is **blast**.

  - **channel (mandatory)**: Takes one of the following values: **sms**, **whatsapp**, **email**, or **line**. Depending on the choice, the solution will use the respective API to send the message.
  - **sender (mandatory)**: The sender value depends on the channel. **SMS** takes the value of the originating identity or phone pool ID, **WhatsApp** takes the phone number, **Email** takes the email address, and **LINE** takes any value (not used by LINE API but required by schema). When selecting SMS or WhatsApp, ensure the phone number is in E164 format: <+country_code><phone_number>. To retain the "+" symbol in URLs, replace it with "%2B". For example, "+44" should be encoded as "%2B44".
  - **recipient (mandatory)**: The recipient value depends on the channel. **SMS** and **WhatsApp** take the phone number, **Email** takes a valid email address, and **LINE** takes the LINE user ID (format: Uxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx).

  - **email (optional)**: The email object contains fields specific to email communication.

    - **subject (mandatory for Email)**: The subject line of the email.
    - **text (optional)**: The plain text version of the email body.
    - **html (optional)**: The HTML version of the email body.
    - **template (optional)**: The name of the SES (Simple Email Service) template to be used for the email.
    - **configuration_set (optional)**: The configuration set name for event tracking. It allows the user to specify the events they want to track (e.g., delivery, bounce, complaint) and where to send them. This is essential for fallback logic but optional here, as it can be set at a higher level in SES.

  - **sms (optional)**: The SMS object contains fields specific to SMS communication.
    - **message (mandatory for SMS)**: The content of the SMS.
    - **message_type (mandatory for SMS)**: The type of SMS message, which can be **PROMOTIONAL** or **TRANSACTIONAL**.
    - **configuration_set (mandatory)**: The configuration set name for event tracking. This field is critical for ensuring the solution can properly track delivery or failure events to decide whether to trigger the fallback channel.

  - **whatsapp (optional)**: The WhatsApp object contains fields specific to WhatsApp communication.
    - **message (mandatory for WhatsApp)**: The content of the WhatsApp message.

  - **line (optional)**: The LINE object contains fields specific to LINE communication.
    - **message (mandatory for LINE)**: The content of the LINE message. Maximum 5000 characters (automatically truncated if exceeded).

- **fc (mandatory)**: FC stands for fallback channel and is used if the primary channel fails to deliver the message successfully after the specified **fallback_seconds** period. This object is required even if the **use_case** is **broadcast**. The structure of this object is the same as **pc**.

## Configuration Options

This project uses a `config.params.json` file to specify various configuration options. You can customize the following options according to your requirements:

### SES Configuration Options

1. **configSetName** (string): The name of the Amazon SES configuration set to be created. This configuration set will be used to monitor email sending events.

2. **createSESConfigSet** (boolean): A flag to control whether the Amazon SES configuration set should be created or not. Set this to `true` if you want to create the configuration set, or `false` to skip its creation.

If `createSESConfigSet` is set to `true`, the project will create an Amazon SES configuration set with the name specified in `configSetName`. This configuration set will monitor the following email sending events:

- Send
- Rendering Failure
- Reject
- Delivery
- Hard Bounce
- Complaint
- Delivery Delay
- Subscription
- Open
- Click

These events will be published to an Amazon SNS topic named `EUMEvents`.

If `createSESConfigSet` is set to `false`, the Amazon SES configuration set and the associated event monitoring will not be created.

### SMS Configuration Options

1. **smsConfigSetName** (string): The name of the Amazon SMS configuration set to be created. This configuration set will be used to monitor SMS sending events.

2. **createSMSConfigSet** (boolean): A flag to control whether the Amazon SMS configuration set should be created or not. Set this to `true` if you want to create the configuration set, or `false` to skip its creation.

If `createSMSConfigSet** is set to `true`, the project will create an Amazon SMS configuration set with the name specified in `smsConfigSetName`. This configuration set will monitor the following SMS sending events:

- All SMS Events (Send, Delivery, Bounce, etc.)

These events will be published to the Amazon SNS topic specified in the environment variable `SNS_TOPIC_ARN`.

If `createSMSConfigSet` is set to `false`, the Amazon SMS configuration set and the associated event monitoring will not be created.


## Deployment

### Build and Deploy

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

After successful deployment:

1. **Note Stack Outputs**: The deployment will output important values including:
   - `ApiUrl`: API Gateway endpoint for sending messages
   - `ApiKeyValueOutput`: API key for authentication (changes on each deployment)
   - `LINESecretName`: Secrets Manager secret name for LINE credentials
   - `LINEWebhookUrl`: Webhook endpoint URL for LINE configuration

2. **Configure LINE** (if using LINE channel): Follow the LINE setup steps in the "LINE Messenger Integration" section above

3. **Test the Integration**: Use the test scripts or follow the [Testing Guide](TESTING_GUIDE.md)

### Deployment Notes

- The API key changes with each deployment - update your test scripts accordingly
- LINE credentials must be manually updated in Secrets Manager after deployment
- SES identities must be verified before sending emails
- The stack uses CDK Nag for security validation with documented suppressions for LINE-specific patterns

## Code Changes Summary

The LINE Messenger integration adds the following to the existing infrastructure:

### New Components
- **LINEEventProcessorLambda**: Processes LINE webhook events with HMAC-SHA256 signature validation
- **LINE Mapping DynamoDB Table**: Maps LINE message IDs to AWS message IDs (7-day TTL)
- **Secrets Manager Secret**: Stores LINE channel credentials securely
- **API Gateway Endpoint**: `/line-webhook` for receiving LINE delivery events

### Modified Components
- **PrimaryHandlerLambda**: Added LINE sending capability via LINE Messaging API
- **SecondaryHandlerLambda**: Added LINE fallback support
- **CDK Stack**: Infrastructure definitions for LINE resources and IAM permissions

### Key Features
- Message ID mapping for correlating LINE webhook events with internal message tracking
- Credential caching to reduce Secrets Manager API calls and improve performance
- Webhook signature validation for security
- Automatic message truncation for LINE's 5000 character limit
- TTL-based cleanup of mapping table entries

All changes maintain backward compatibility with existing channels (Email, SMS, WhatsApp).

## Testing

See [TESTING_GUIDE.md](TESTING_GUIDE.md) for comprehensive testing instructions including:
- Unit tests for Lambda functions
- Integration tests with actual AWS services
- Property-based tests for core logic validation
- Manual testing procedures for each channel

## Security

- API Gateway endpoints secured with API keys
- LINE webhook signatures validated using HMAC-SHA256
- Credentials stored in AWS Secrets Manager with encryption at rest
- IAM policies follow least privilege principle
- CDK Nag validation ensures security best practices

## License

This project is licensed under the MIT-0 License. See the LICENSE file for details.
