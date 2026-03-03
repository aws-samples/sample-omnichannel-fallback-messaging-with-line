import json
import os
import boto3
from datetime import datetime
from send_email import send_email
from send_sms import send_sms
from send_whatsapp import send_whatsapp
from send_line import send_line

sqs = boto3.client('sqs')
dynamodb = boto3.resource('dynamodb')

def lambda_handler(event, context):
    print(event)
    
    for record in event['Records']:
        body_str = record['body'].encode().decode('unicode_escape')
        body = json.loads(body_str)
        
        if body['use_case'] == "fallback":
            # Handle the primary channel
            pc = body['pc']
            channel_data = pc[pc['channel']]
            message_id = send_message(pc['channel'], pc['sender'], pc['recipient'], channel_data)
            
            # If send failed, generate a fallback UUID so we can still track it in DynamoDB
            if not message_id:
                import uuid
                message_id = f"{pc['channel']}-failed-{uuid.uuid4()}"
                print(f"Generated fallback message ID: {message_id}")
            
            # Generate timestamp for when the primary channel message was sent
            pc_message_sent_timestamp = datetime.utcnow().isoformat()

            # For LINE, a successful send means LINE accepted the message.
            # LINE doesn't provide delivery webhooks, so mark as 'delivered'
            # immediately. For other channels (SES, SMS, WhatsApp), use 'sent'
            # and wait for the delivery callback. Failed sends (with generated
            # fallback IDs like "line-failed-...") stay as 'sent' so the
            # fallback channel fires.
            send_succeeded = not message_id.startswith(f"{pc['channel']}-failed-")
            initial_status = 'delivered' if pc['channel'] == 'line' and send_succeeded else 'sent'

            # Store the message with additional attributes
            store_message(
                message_id=message_id, 
                recipient=pc['recipient'], 
                sender=pc['sender'], 
                send_body=channel_data, 
                channel=pc['channel'], 
                use_case=body['use_case'],
                fallback_channel=body['fc']['channel'],
                pc_message_sent_timestamp=pc_message_sent_timestamp,
                fallback_body=body['fc'],
                status=initial_status
            )
            
            # Prepare and send the fallback information to the fallback queue with visibility timeout
            fc = body['fc']
            fallback_message_body = {
                'messageId': message_id,
                'channel': fc['channel'],
                'sender': fc['sender'],
                'recipient': fc['recipient'],
                'send_body': fc[fc['channel']]
            }
            
            # Include configuration_set if present in the channel-specific data
            if 'configuration_set' in fc[fc['channel']]:
                fallback_message_body['configuration_set'] = fc[fc['channel']]['configuration_set']

            sqs.send_message(
                QueueUrl=os.environ['FALLBACK_QUEUE_URL'],
                DelaySeconds=int(body['fallback_seconds']),
                MessageBody=json.dumps(fallback_message_body)
            )
        
        elif body['use_case'] == "broadcast":
            # Send to both primary and fallback channels without logging to DynamoDB
            pc = body['pc']
            fc = body['fc']
            
            # Send message to primary channel
            send_message(pc['channel'], pc['sender'], pc['recipient'], pc[pc['channel']])
            
            # Send message to fallback channel
            send_message(fc['channel'], fc['sender'], fc['recipient'], fc[fc['channel']])

    return {
        'statusCode': 200,
        'body': json.dumps({'message': 'Processed successfully'})
    }

def send_message(channel, sender, recipient, content):
    if channel == "email":
        if "template" in content:
            send_body = {
                "template": content['template']
            }
            if 'configuration_set' in content:
                send_body['configuration_set'] = content['configuration_set']
        else:
            send_body = {
                "subject": content.get('subject'),
                "text": content.get('text'),
                "html": content.get('html')
            } 
            if 'configuration_set' in content:
                send_body['configuration_set'] = content['configuration_set']                   
        return send_email(sender, recipient, send_body)
    elif channel == "sms":
        send_body = {
            "message": content['message'],
            "message_type": content['message_type'],
            "configuration_set": content['configuration_set']
        } 
        return send_sms(sender, recipient, send_body)
    elif channel == "whatsapp":
        send_body = {
            "message": content['message']
        }
        return send_whatsapp(sender, recipient, send_body)
    elif channel == "line":
        send_body = {
            "message": content['message']
        }
        result = send_line(sender, recipient, send_body)
        
        # send_line returns a tuple of (aws_message_id, line_message_id)
        if result:
            aws_message_id, line_message_id = result
            # Store the mapping between AWS and LINE message IDs
            store_line_mapping(aws_message_id, line_message_id)
            return aws_message_id
        return None

def store_message(message_id, recipient, sender, send_body, channel, use_case, fallback_channel, pc_message_sent_timestamp, fallback_body, status='sent'):
    table = dynamodb.Table(os.environ['DYNAMODB_TABLE_NAME'])
    table.put_item(Item={
        'messageId': message_id,
        'recipient': recipient,
        'sender': sender,
        'message': str(send_body),
        'primary_channel': channel,
        'use_case': use_case,
        'status': status,
        'fallback_channel': fallback_channel,
        'pc_message_sent_timestamp': pc_message_sent_timestamp,
        'fallback_body': fallback_body
    })

def store_line_mapping(aws_message_id, line_message_id):
    """
    Store mapping between AWS and LINE message IDs.
    
    Args:
        aws_message_id: AWS-generated message ID
        line_message_id: LINE platform message ID
    """
    import time
    mapping_table = dynamodb.Table(os.environ['LINE_MAPPING_TABLE'])
    
    # Calculate TTL (7 days from now)
    ttl = int(time.time()) + (7 * 24 * 60 * 60)
    
    mapping_table.put_item(Item={
        'line_msg_id': line_message_id,
        'aws_msg_id': aws_message_id,
        'timestamp': datetime.utcnow().isoformat(),
        'ttl': ttl
    })