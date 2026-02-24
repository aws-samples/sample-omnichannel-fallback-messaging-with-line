import json
import os
import boto3
import logging
import hmac
import hashlib
import base64
from botocore.exceptions import ClientError
from line_credentials import get_line_credentials

# Set up logging
logger = logging.getLogger()
logger.setLevel(logging.INFO)

# Initialize boto3 clients
dynamodb = boto3.resource("dynamodb")

# Lazy initialization of tables to avoid requiring env vars at import time
_message_status_table = None
_line_mapping_table = None


def get_message_status_table():
    """Lazy initialization of message status table"""
    global _message_status_table
    if _message_status_table is None:
        _message_status_table = dynamodb.Table(os.environ["DYNAMODB_TABLE_NAME"])
    return _message_status_table


def get_line_mapping_table():
    """Lazy initialization of LINE mapping table"""
    global _line_mapping_table
    if _line_mapping_table is None:
        _line_mapping_table = dynamodb.Table(os.environ["LINE_MAPPING_TABLE"])
    return _line_mapping_table


def validate_signature(body, signature, channel_secret):
    """
    Validate LINE webhook signature using HMAC-SHA256.
    
    Args:
        body: Raw request body as string
        signature: X-Line-Signature header value (base64-encoded)
        channel_secret: LINE channel secret from Secrets Manager
        
    Returns:
        bool: True if signature is valid, False otherwise
    """
    if signature is None or body is None or not channel_secret:
        logger.warning("Missing required parameters for signature validation")
        return False
    
    try:
        # Compute HMAC-SHA256 signature
        hash_obj = hmac.new(
            channel_secret.encode('utf-8'),
            body.encode('utf-8'),
            hashlib.sha256
        )
        expected_signature = base64.b64encode(hash_obj.digest()).decode('utf-8')
        
        # Use constant-time comparison to prevent timing attacks
        return hmac.compare_digest(signature, expected_signature)
    except Exception as e:
        logger.error(f"Error validating signature: {e}")
        return False


def get_aws_message_id(line_message_id):
    """
    Query LINE mapping table to retrieve AWS message ID.
    
    Args:
        line_message_id: LINE message ID to look up
        
    Returns:
        str: AWS message ID if found, None otherwise
    """
    try:
        mapping_table = get_line_mapping_table()
        response = mapping_table.get_item(
            Key={'line_msg_id': str(line_message_id)}
        )
        
        item = response.get('Item')
        if item:
            return item.get('aws_msg_id')
        else:
            return None
            
    except ClientError as e:
        logger.error(f"DynamoDB error querying mapping table: {e}")
        return None
    except Exception as e:
        logger.error(f"Unexpected error querying mapping table: {e}")
        return None


def update_message_status(aws_message_id, status):
    """
    Update message status in DynamoDB message status table.
    
    Args:
        aws_message_id: AWS message ID (primary key)
        status: New status value ("delivered" or "failed")
        
    Raises:
        ClientError: If DynamoDB operation fails
        Exception: For other unexpected errors
    """
    try:
        message_status_table = get_message_status_table()
        
        # Update the message status using the AWS message ID as primary key
        message_status_table.update_item(
            Key={'messageId': aws_message_id},
            UpdateExpression='SET #status = :status',
            ConditionExpression='attribute_exists(messageId)',
            ExpressionAttributeNames={'#status': 'status'},
            ExpressionAttributeValues={':status': status}
        )
        
        logger.info(f"Successfully updated message status to '{status}' for AWS message ID: {aws_message_id}")
        
    except ClientError as e:
        error_code = e.response.get('Error', {}).get('Code', 'Unknown')
        
        if error_code == 'ConditionalCheckFailedException':
            logger.warning(f"Message ID {aws_message_id} does not exist in message status table")
        else:
            logger.error(f"DynamoDB error updating message status: {e}")
        
        raise
    except Exception as e:
        logger.error(f"Unexpected error updating message status: {e}")
        raise


def lambda_handler(event, context):
    """
    Lambda handler for processing LINE webhook events.
    
    Environment Variables:
        DYNAMODB_TABLE_NAME: Name of the message status DynamoDB table
        LINE_MAPPING_TABLE: Name of the LINE message ID mapping table
        LINE_SECRET_NAME: Name of the Secrets Manager secret containing LINE credentials
    
    Args:
        event: API Gateway proxy event containing LINE webhook request
        context: Lambda context object
        
    Returns:
        dict: HTTP response with statusCode and body
    """
    logger.info("Received event: %s", json.dumps(event))
    
    # Extract signature from headers
    headers = event.get('headers', {})
    # API Gateway may normalize header names to lowercase
    signature = headers.get('x-line-signature') or headers.get('X-Line-Signature')
    
    if not signature:
        logger.warning("Missing X-Line-Signature header")
        return {
            "statusCode": 401,
            "body": json.dumps({"error": "Missing signature header"})
        }
    
    # Get request body
    body = event.get('body', '')
    
    # Retrieve channel secret from Secrets Manager
    try:
        credentials = get_line_credentials()
        channel_secret = credentials.get('channel_secret')
        
        if not channel_secret:
            logger.error("Channel secret not found in credentials")
            return {
                "statusCode": 500,
                "body": json.dumps({"error": "Configuration error"})
            }
    except Exception as e:
        logger.error(f"Failed to retrieve LINE credentials: {e}")
        return {
            "statusCode": 500,
            "body": json.dumps({"error": "Failed to retrieve credentials"})
        }
    
    # Validate signature
    if not validate_signature(body, signature, channel_secret):
        logger.warning("Invalid webhook signature")
        return {
            "statusCode": 401,
            "body": json.dumps({"error": "Invalid signature"})
        }
    
    logger.info("Webhook signature validated successfully")
    
    # Parse webhook payload
    try:
        webhook_data = json.loads(body)
    except json.JSONDecodeError as e:
        logger.error(f"Failed to parse webhook JSON payload: {e}")
        return {
            "statusCode": 400,
            "body": json.dumps({"error": "Invalid JSON payload"})
        }
    
    # Extract events array
    events = webhook_data.get('events', [])
    
    if not isinstance(events, list):
        logger.error("Events field is not a list")
        return {
            "statusCode": 400,
            "body": json.dumps({"error": "Invalid events format"})
        }
    
    logger.info(f"Processing {len(events)} events from webhook")
    
    # Track if any DynamoDB errors occurred
    dynamodb_error_occurred = False
    
    # Process each event
    for event_obj in events:
        try:
            # Extract event type
            event_type = event_obj.get('type')
            
            if not event_type:
                logger.warning("Event missing 'type' field, skipping")
                continue
            
            logger.info(f"Processing event type: {event_type}")
            
            # For message events, extract LINE message ID
            # Note: LINE webhooks primarily receive messages FROM users, not delivery confirmations
            # We'll handle message events here for completeness
            if event_type == 'message':
                message = event_obj.get('message', {})
                line_message_id = message.get('id')
                
                if not line_message_id:
                    logger.warning("Message event missing message ID, skipping")
                    continue
                
                logger.info(f"Extracted LINE message ID: {line_message_id}")
                
                # Query LINE mapping table to get AWS message ID
                aws_message_id = get_aws_message_id(line_message_id)
                
                if not aws_message_id:
                    logger.warning(f"No mapping found for LINE message ID: {line_message_id}")
                    continue
                
                logger.info(f"Found AWS message ID: {aws_message_id} for LINE message ID: {line_message_id}")
                
                # Update message status to delivered
                # Note: LINE webhooks primarily receive messages FROM users, not delivery confirmations
                # For sent messages, we mark them as delivered when we receive any message event
                # that corresponds to our sent message ID
                try:
                    update_message_status(aws_message_id, 'delivered')
                    logger.info(f"Updated status to 'delivered' for AWS message ID: {aws_message_id}")
                except Exception as e:
                    logger.error(f"Failed to update message status: {e}", exc_info=True)
                    dynamodb_error_occurred = True
                    # Continue processing other events even if status update fails
            
            # Handle other event types if needed
            elif event_type in ['follow', 'unfollow', 'join', 'leave', 'postback', 'beacon']:
                logger.info(f"Received {event_type} event, no action needed")
            elif event_type == 'delivery':
                # Handle delivery status events if LINE provides them
                delivery = event_obj.get('delivery', {})
                line_message_ids = delivery.get('messageIds', [])
                
                for line_message_id in line_message_ids:
                    logger.info(f"Processing delivery event for LINE message ID: {line_message_id}")
                    
                    # Query LINE mapping table to get AWS message ID
                    aws_message_id = get_aws_message_id(line_message_id)
                    
                    if not aws_message_id:
                        logger.warning(f"No mapping found for LINE message ID: {line_message_id}")
                        continue
                    
                    logger.info(f"Found AWS message ID: {aws_message_id} for LINE message ID: {line_message_id}")
                    
                    # Update message status to delivered
                    try:
                        update_message_status(aws_message_id, 'delivered')
                        logger.info(f"Updated status to 'delivered' for AWS message ID: {aws_message_id}")
                    except Exception as e:
                        logger.error(f"Failed to update message status: {e}", exc_info=True)
                        dynamodb_error_occurred = True
                        continue
            else:
                logger.warning(f"Unknown event type: {event_type}")
                
        except Exception as e:
            logger.error(f"Error processing event: {e}", exc_info=True)
            # Continue processing other events even if one fails
            continue
    
    # Return HTTP 500 if any DynamoDB errors occurred
    if dynamodb_error_occurred:
        logger.error("One or more DynamoDB operations failed during event processing")
        return {
            "statusCode": 500,
            "body": json.dumps({"error": "Database operation failed"})
        }
    
    return {
        "statusCode": 200,
        "body": json.dumps({"message": "Events processed successfully"})
    }
