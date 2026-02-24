# LINE Messenger Integration Testing Guide

This guide walks you through testing the LINE Messenger integration in your omnichannel fallback messaging system.

## Prerequisites

Before testing, you'll need:

1. **LINE Developer Account**: Sign up at https://developers.line.biz/
2. **LINE Messaging API Channel**: Create a channel in the LINE Developers Console
3. **AWS Account**: With permissions to deploy CDK stacks
4. **LINE Credentials**:
   - Channel Access Token (Long-lived)
   - Channel Secret

## Step 1: Deploy the Infrastructure

### 1.1 Install Dependencies

```bash
npm install
```

### 1.2 Bootstrap CDK (if first time)

```bash
cdk bootstrap
```

### 1.3 Deploy the Stack

```bash
cdk deploy
```

**Note the outputs:**
- `ApiUrl`: Your API Gateway endpoint
- `ApiKeyValueOutput`: Your API key for authentication
- `LINESecretName`: Secrets Manager secret name
- `LINEWebhookUrl`: Webhook URL for LINE configuration

## Step 2: Configure LINE Credentials

### 2.1 Update Secrets Manager

Replace the placeholder values with your actual LINE credentials:

```bash
aws secretsmanager update-secret \
  --secret-id line-messenger-credentials \
  --secret-string '{
    "channel_access_token": "YOUR_ACTUAL_CHANNEL_ACCESS_TOKEN",
    "channel_secret": "YOUR_ACTUAL_CHANNEL_SECRET"
  }'
```

Or use the AWS Console:
1. Go to AWS Secrets Manager
2. Find `line-messenger-credentials`
3. Click "Retrieve secret value" → "Edit"
4. Replace placeholder values with your actual credentials
5. Save

### 2.2 Get Your LINE Credentials

From LINE Developers Console (https://developers.line.biz/console/):

1. Select your Messaging API channel
2. Go to "Messaging API" tab
3. **Channel Access Token**: 
   - Click "Issue" if not already issued
   - Copy the long-lived token
4. **Channel Secret**:
   - Found in "Basic settings" tab
   - Copy the channel secret

## Step 3: Configure LINE Webhook

### 3.1 Set Webhook URL in LINE Console

1. Go to LINE Developers Console
2. Select your channel → "Messaging API" tab
3. Find "Webhook settings"
4. Set Webhook URL to: `<LINEWebhookUrl from CDK output>`
   - Example: `https://abc123.execute-api.us-east-1.amazonaws.com/prod/line-webhook`
5. Enable "Use webhook"
6. Click "Verify" to test the connection

### 3.2 Disable Auto-Reply (Optional)

To prevent LINE's default auto-reply:
1. Go to "Messaging API" tab
2. Scroll to "LINE Official Account features"
3. Disable "Auto-reply messages"

## Step 4: Get a LINE User ID for Testing

You need a LINE user ID to send messages to. Here's how:

### Option A: Add Your Bot as a Friend

1. In LINE Developers Console, find your bot's QR code or LINE ID
2. Add the bot as a friend in your LINE mobile app
3. Send a message to the bot
4. Check CloudWatch Logs for `LINEEventProcessorLambda`
5. Look for the `userId` in the webhook event logs

### Option B: Use LINE Messaging API Simulator

LINE provides a simulator for testing without a real user.

## Step 5: Test LINE as Primary Channel

### 5.1 Prepare Test Request

Create a file `test-line-primary.json`:

```json
{
  "use_case": "fallback",
  "fallback_seconds": 300,
  "pc": {
    "channel": "line",
    "sender": "YOUR_CHANNEL_ID",
    "recipient": "USER_LINE_ID_HERE",
    "line": {
      "message": "Hello from LINE! This is a test message from the primary channel."
    }
  },
  "fc": {
    "channel": "email",
    "sender": "noreply@example.com",
    "recipient": "your-email@example.com",
    "email": {
      "subject": "Fallback Test",
      "text": "This is the fallback email message.",
      "html": "<p>This is the <strong>fallback</strong> email message.</p>"
    }
  }
}
```

**Replace:**
- `USER_LINE_ID_HERE`: The LINE user ID from Step 4
- `YOUR_CHANNEL_ID`: Your LINE channel ID (optional, not used by API)
- Email addresses with valid ones

### 5.2 Send Test Request

```bash
curl -X POST \
  <ApiUrl from CDK output> \
  -H "Content-Type: application/json" \
  -H "x-api-key: <ApiKeyValueOutput from CDK output>" \
  -d @test-line-primary.json
```

### 5.3 Verify Results

1. **Check LINE App**: You should receive the message in LINE
2. **Check DynamoDB**: 
   ```bash
   aws dynamodb scan --table-name <MessageTableName>
   ```
   Look for your message with `status: "sent"` and `primary_channel: "line"`

3. **Check CloudWatch Logs**:
   - `PrimaryHandlerLambda`: Should show successful LINE send
   - Look for: "LINE message sent successfully"

## Step 6: Test LINE as Fallback Channel

### 6.1 Prepare Test Request

Create a file `test-line-fallback.json`:

```json
{
  "use_case": "fallback",
  "fallback_seconds": 30,
  "pc": {
    "channel": "email",
    "sender": "noreply@example.com",
    "recipient": "invalid-email@nonexistent-domain-12345.com",
    "email": {
      "subject": "Primary Test",
      "text": "This email will fail.",
      "html": "<p>This email will fail.</p>"
    }
  },
  "fc": {
    "channel": "line",
    "sender": "YOUR_CHANNEL_ID",
    "recipient": "USER_LINE_ID_HERE",
    "line": {
      "message": "This is a fallback message via LINE because the email failed!"
    }
  }
}
```

### 6.2 Send Test Request

```bash
curl -X POST \
  <ApiUrl from CDK output> \
  -H "Content-Type: application/json" \
  -H "x-api-key: <ApiKeyValueOutput from CDK output>" \
  -d @test-line-fallback.json
```

### 6.3 Verify Results

1. **Wait 30 seconds** (fallback_seconds delay)
2. **Check LINE App**: You should receive the fallback message
3. **Check DynamoDB**: Status should be `sent_fallback`
4. **Check CloudWatch Logs**:
   - `SecondaryHandlerLambda`: Should show LINE fallback triggered

## Step 7: Test Webhook Events

### 7.1 Trigger a Webhook Event

Send a message TO your LINE bot from your LINE app (not from the bot to you).

### 7.2 Verify Webhook Processing

1. **Check CloudWatch Logs** for `LINEEventProcessorLambda`:
   ```
   Webhook signature validated successfully
   Processing X events from webhook
   Processing event type: message
   ```

2. **Verify Signature Validation**:
   - Logs should show "Webhook signature validated successfully"
   - No "Invalid webhook signature" errors

## Step 8: Test Error Scenarios

### 8.1 Test Invalid LINE User ID

Send a message with an invalid user ID:

```json
{
  "use_case": "fallback",
  "fallback_seconds": 300,
  "pc": {
    "channel": "line",
    "sender": "YOUR_CHANNEL_ID",
    "recipient": "INVALID_USER_ID",
    "line": {
      "message": "This should fail"
    }
  },
  "fc": {
    "channel": "email",
    "sender": "noreply@example.com",
    "recipient": "your-email@example.com",
    "email": {
      "subject": "Fallback Test",
      "text": "Fallback email",
      "html": "<p>Fallback email</p>"
    }
  }
}
```

**Expected Result**: 
- LINE send fails
- Fallback email is sent after delay
- CloudWatch shows LINE API error (400 or 403)

### 8.2 Test Message Truncation

Send a message longer than 5000 characters:

```bash
# Generate a long message
python3 -c "print('A' * 6000)" > long_message.txt

# Create test JSON with long message
# (manually edit test-line-primary.json to include the long message)
```

**Expected Result**:
- Message is truncated to 5000 characters
- CloudWatch logs show truncation warning

## Step 9: Test Backward Compatibility

### 9.1 Test Existing Channels Still Work

Send messages using existing channels (email, SMS, WhatsApp) without LINE:

```json
{
  "use_case": "fallback",
  "fallback_seconds": 300,
  "pc": {
    "channel": "email",
    "sender": "noreply@example.com",
    "recipient": "your-email@example.com",
    "email": {
      "subject": "Backward Compatibility Test",
      "text": "Testing that email still works",
      "html": "<p>Testing that email still works</p>"
    }
  },
  "fc": {
    "channel": "sms",
    "sender": "+1234567890",
    "recipient": "+0987654321",
    "sms": {
      "message": "Fallback SMS",
      "message_type": "TRANSACTIONAL",
      "configuration_set": "sms-config"
    }
  }
}
```

**Expected Result**: Email and SMS work exactly as before LINE integration

## Troubleshooting

### Issue: "Invalid signature" in webhook logs

**Solution**: 
- Verify channel secret in Secrets Manager matches LINE Console
- Check that webhook URL is correct in LINE Console
- Ensure LINE webhook is sending to the correct endpoint

### Issue: "Failed to retrieve LINE credentials"

**Solution**:
- Verify Secrets Manager secret exists: `line-messenger-credentials`
- Check Lambda has permission to read the secret
- Verify secret contains both `channel_access_token` and `channel_secret`

### Issue: LINE API returns 401 (Unauthorized)

**Solution**:
- Verify channel access token is correct and not expired
- Check token in Secrets Manager matches LINE Console
- Ensure you're using a long-lived token, not a short-lived one

### Issue: LINE API returns 403 (Forbidden)

**Solution**:
- User may have blocked your bot
- Verify the user ID is correct
- Check that the user has added your bot as a friend

### Issue: Message not received in LINE

**Solution**:
- Check CloudWatch logs for errors
- Verify user ID is correct (starts with 'U')
- Ensure bot is added as friend by the user
- Check LINE Developers Console for any channel restrictions

### Issue: Fallback not triggering

**Solution**:
- Check DynamoDB message status
- Verify fallback_seconds delay has passed
- Check SecondaryHandlerLambda CloudWatch logs
- Ensure SQS fallback queue is processing messages

## Monitoring and Logs

### CloudWatch Log Groups

- `/aws/lambda/PrimaryHandlerLambda`: Primary message sending
- `/aws/lambda/SecondaryHandlerLambda`: Fallback message sending
- `/aws/lambda/LINEEventProcessorLambda`: Webhook event processing

### DynamoDB Tables

- **MessageTable**: Message status and metadata
- **LINEMappingTable**: LINE message ID to AWS message ID mapping

### Useful AWS CLI Commands

```bash
# View recent Lambda logs
aws logs tail /aws/lambda/PrimaryHandlerLambda --follow

# Check DynamoDB message status
aws dynamodb scan --table-name <MessageTableName> --max-items 10

# Check LINE mapping table
aws dynamodb scan --table-name <LINEMappingTableName> --max-items 10

# View SQS queue messages
aws sqs receive-message --queue-url <FallbackQueueUrl>
```

## Next Steps

Once testing is complete:

1. **Update Documentation**: Document your LINE channel configuration
2. **Set Up Monitoring**: Create CloudWatch alarms for Lambda errors
3. **Configure Alerts**: Set up SNS notifications for failed messages
4. **Production Credentials**: Rotate to production LINE credentials
5. **Load Testing**: Test with higher message volumes

## Additional Resources

- [LINE Messaging API Documentation](https://developers.line.biz/en/docs/messaging-api/)
- [LINE Webhook Events Reference](https://developers.line.biz/en/reference/messaging-api/#webhook-event-objects)
- [AWS CDK Documentation](https://docs.aws.amazon.com/cdk/)
- [AWS Lambda Best Practices](https://docs.aws.amazon.com/lambda/latest/dg/best-practices.html)
