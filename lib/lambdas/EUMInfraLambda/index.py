import boto3
import json
import os

client = boto3.client("pinpoint-sms-voice-v2")


def lambda_handler(event, context):
    request_type = event.get("RequestType", "Create")

    sms_config_set_name = os.getenv("SMS_CONFIG_SET_NAME")
    create_sms_config_set = os.getenv("CREATE_SMS_CONFIG_SET")
    sns_topic_arn = os.getenv("SNS_TOPIC_ARN")

    if request_type == "Delete":
        # Clean up: delete event destination and config set if they exist
        if create_sms_config_set == "true":
            try:
                client.delete_event_destination(
                    ConfigurationSetName=sms_config_set_name,
                    EventDestinationName="SMSEventDestination",
                )
            except client.exceptions.ResourceNotFoundException:
                pass

            try:
                client.delete_configuration_set(
                    ConfigurationSetName=sms_config_set_name,
                )
            except client.exceptions.ResourceNotFoundException:
                pass

        return {
            "statusCode": 200,
            "body": json.dumps({"message": "Resources cleaned up"}),
        }

    # Create or Update
    if create_sms_config_set == "true":
        try:
            client.create_configuration_set(
                ConfigurationSetName=sms_config_set_name,
            )
        except client.exceptions.ConflictException:
            # Config set already exists, that's fine
            pass

    # Create event destination (idempotent: delete first if it exists)
    try:
        client.delete_event_destination(
            ConfigurationSetName=sms_config_set_name,
            EventDestinationName="SMSEventDestination",
        )
    except client.exceptions.ResourceNotFoundException:
        pass

    client.create_event_destination(
        ConfigurationSetName=sms_config_set_name,
        EventDestinationName="SMSEventDestination",
        MatchingEventTypes=["ALL"],
        SnsDestination={"TopicArn": sns_topic_arn},
    )

    return {
        "statusCode": 200,
        "body": json.dumps({"config_set_name": sms_config_set_name}),
    }
