import boto3
import json
import os
from functools import lru_cache

secrets_client = boto3.client('secretsmanager')

@lru_cache(maxsize=1)
def get_line_credentials():
    """
    Retrieve and cache LINE credentials from Secrets Manager.
    
    The credentials are cached for the lifetime of the Lambda execution context
    to minimize Secrets Manager API calls and improve performance.
    
    Returns:
        dict: Dictionary containing 'channel_access_token' and 'channel_secret'
        
    Raises:
        Exception: If credential retrieval fails
    """
    try:
        secret_name = os.environ['LINE_SECRET_NAME']
        response = secrets_client.get_secret_value(SecretId=secret_name)
        credentials = json.loads(response['SecretString'])
        return credentials
    except Exception as e:
        print(f"Error retrieving LINE credentials from Secrets Manager: {e}")
        raise
