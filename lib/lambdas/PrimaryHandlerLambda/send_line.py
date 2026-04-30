import json
import re
import uuid
from line_credentials import get_line_credentials

try:
    import urllib3
    http = urllib3.PoolManager()
except ImportError:
    # Fallback to urllib if urllib3 is not available
    import urllib.request
    import urllib.error
    http = None


# LINE User IDs are 'U' followed by 32 lowercase hex characters.
# See: https://developers.line.biz/en/reference/messaging-api/#user
LINE_USER_ID_PATTERN = re.compile(r"^U[0-9a-f]{32}$")


def _is_valid_line_user_id(user_id):
    """Validate that a LINE User ID matches the expected format."""
    return isinstance(user_id, str) and bool(LINE_USER_ID_PATTERN.match(user_id))


def send_line(sender, recipient, send_body):
    """
    Send a message via LINE Messaging API.
    
    Args:
        sender: LINE channel ID (not used in API call but kept for consistency)
        recipient: LINE user ID (must match ^U[0-9a-f]{32}$)
        send_body: Dictionary containing 'message' key with text content
        
    Returns:
        AWS message ID if successful, None if failed or recipient invalid
    """
    try:
        # Validate LINE User ID format before calling external API.
        # Rejecting early prevents forwarding malformed/untrusted input to LINE
        # and avoids wasted API calls (addresses PCSR finding H-4).
        if not _is_valid_line_user_id(recipient):
            print(
                "LINE recipient failed format validation "
                "(expected 'U' followed by 32 lowercase hex chars). Dropping send."
            )
            return None

        # Retrieve LINE credentials from Secrets Manager
        credentials = get_line_credentials()
        access_token = credentials['channel_access_token']
        
        # Extract message text from send_body
        message_text = send_body.get('message', '')
        
        # Check LINE character limit (5000 characters)
        LINE_CHAR_LIMIT = 5000
        if len(message_text) > LINE_CHAR_LIMIT:
            print(f"WARNING: Message text exceeds LINE character limit ({len(message_text)} > {LINE_CHAR_LIMIT}). Truncating message.")
            message_text = message_text[:LINE_CHAR_LIMIT]
        
        # Construct LINE API request payload
        line_payload = {
            "to": recipient,
            "messages": [
                {
                    "type": "text",
                    "text": message_text
                }
            ]
        }
        
        # LINE Messaging API endpoint
        url = "https://api.line.me/v2/bot/message/push"
        
        # Prepare headers
        headers = {
            'Content-Type': 'application/json',
            'Authorization': f'Bearer {access_token}'
        }
        
        # Make HTTPS POST request
        payload_json = json.dumps(line_payload)
        
        if http:
            # Use urllib3
            response = http.request(
                'POST',
                url,
                body=payload_json,
                headers=headers
            )
            status_code = response.status
            response_data = response.data.decode('utf-8')
        else:
            # Use urllib as fallback
            request = urllib.request.Request(
                url,
                data=payload_json.encode('utf-8'),
                headers=headers,
                method='POST'
            )
            try:
                with urllib.request.urlopen(request) as response:
                    status_code = response.status
                    response_data = response.read().decode('utf-8')
            except urllib.error.HTTPError as e:
                status_code = e.code
                response_data = e.read().decode('utf-8')
        
        # Handle LINE API responses
        if status_code == 200:
            # Success - generate AWS message ID and extract LINE message ID if available
            aws_message_id = str(uuid.uuid4())
            
            # Parse LINE API response to extract message ID if available
            line_message_id = None
            try:
                response_json = json.loads(response_data)
                # LINE API may return message ID in some scenarios
                line_message_id = response_json.get('messageId') or response_json.get('id')
            except (json.JSONDecodeError, AttributeError):
                # Response may be empty or not JSON
                pass
            
            # If LINE doesn't provide a message ID, use AWS message ID as fallback
            # This allows the mapping table to be populated even though LINE doesn't
            # provide message IDs for push messages
            if not line_message_id:
                line_message_id = aws_message_id
            
            print(f"LINE message sent successfully. AWS Message ID: {aws_message_id}, LINE Message ID: {line_message_id}")
            
            # Return tuple of (aws_message_id, line_message_id)
            return (aws_message_id, line_message_id)
        
        # Handle error responses
        elif status_code == 400:
            print(f"LINE API Error 400 (Bad Request): Invalid request format or parameters. Response: {response_data}")
            return None
        
        elif status_code == 401:
            print(f"LINE API Error 401 (Unauthorized): Invalid or expired access token. Response: {response_data}")
            return None
        
        elif status_code == 403:
            print(f"LINE API Error 403 (Forbidden): User blocked bot or insufficient permissions. Recipient: {recipient}. Response: {response_data}")
            return None
        
        elif status_code == 429:
            print(f"LINE API Error 429 (Rate Limit): Too many requests to LINE API. Response: {response_data}")
            return None
        
        elif status_code == 500:
            print(f"LINE API Error 500 (Server Error): LINE platform issue. Response: {response_data}")
            return None
        
        else:
            print(f"LINE API Error {status_code}: Unexpected error. Response: {response_data}")
            return None
    
    except Exception as e:
        print(f"Error sending LINE message: {e}")
        return None
