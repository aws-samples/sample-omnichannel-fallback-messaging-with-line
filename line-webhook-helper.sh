#!/bin/bash

# ============================================================
# LINE Webhook Helper
# Deploys a temporary webhook endpoint to capture LINE user IDs.
#
# Usage:
#   ./line-webhook-helper.sh deploy    - Create the webhook endpoint
#   ./line-webhook-helper.sh url       - Print the webhook URL
#   ./line-webhook-helper.sh logs      - Tail logs and extract user IDs
#   ./line-webhook-helper.sh destroy   - Remove all resources
# ============================================================

STACK_NAME="line-webhook-helper"
REGION="${AWS_DEFAULT_REGION:-us-east-1}"

deploy() {
  echo "Deploying webhook helper stack..."

  LAMBDA_CODE=$(cat <<'PYEOF'
import json

def handler(event, context):
    body = event.get("body", "{}")
    print("=== WEBHOOK PAYLOAD ===")
    print(body)

    try:
        data = json.loads(body)
        for evt in data.get("events", []):
            source = evt.get("source", {})
            user_id = source.get("userId", "unknown")
            print(f">>> LINE USER ID: {user_id}")
    except Exception as e:
        print(f"Parse error: {e}")

    return {
        "statusCode": 200,
        "body": json.dumps({"status": "ok"})
    }
PYEOF
)

  TEMPLATE=$(cat <<EOF
AWSTemplateFormatVersion: '2010-09-09'
Transform: AWS::Serverless-2016-10-31
Resources:
  WebhookFunction:
    Type: AWS::Lambda::Function
    Properties:
      FunctionName: line-webhook-helper
      Runtime: python3.12
      Handler: index.handler
      Timeout: 10
      Code:
        ZipFile: |
$(echo "$LAMBDA_CODE" | sed 's/^/          /')
      Role: !GetAtt WebhookRole.Arn

  WebhookRole:
    Type: AWS::IAM::Role
    Properties:
      RoleName: line-webhook-helper-role
      AssumeRolePolicyDocument:
        Version: '2012-10-17'
        Statement:
          - Effect: Allow
            Principal:
              Service: lambda.amazonaws.com
            Action: sts:AssumeRole
      ManagedPolicyArns:
        - arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole

  WebhookApi:
    Type: AWS::ApiGatewayV2::Api
    Properties:
      Name: line-webhook-helper
      ProtocolType: HTTP

  WebhookIntegration:
    Type: AWS::ApiGatewayV2::Integration
    Properties:
      ApiId: !Ref WebhookApi
      IntegrationType: AWS_PROXY
      IntegrationUri: !GetAtt WebhookFunction.Arn
      PayloadFormatVersion: '2.0'

  WebhookRoute:
    Type: AWS::ApiGatewayV2::Route
    Properties:
      ApiId: !Ref WebhookApi
      RouteKey: POST /webhook
      Target: !Sub integrations/\${WebhookIntegration}

  WebhookStage:
    Type: AWS::ApiGatewayV2::Stage
    Properties:
      ApiId: !Ref WebhookApi
      StageName: \$default
      AutoDeploy: true

  LambdaPermission:
    Type: AWS::Lambda::Permission
    Properties:
      FunctionName: !Ref WebhookFunction
      Action: lambda:InvokeFunction
      Principal: apigateway.amazonaws.com
      SourceArn: !Sub arn:aws:execute-api:\${AWS::Region}:\${AWS::AccountId}:\${WebhookApi}/*

Outputs:
  WebhookUrl:
    Value: !Sub https://\${WebhookApi}.execute-api.\${AWS::Region}.amazonaws.com/webhook
EOF
)

  echo "$TEMPLATE" > /tmp/line-webhook-helper.yaml

  aws cloudformation deploy \
    --template-file /tmp/line-webhook-helper.yaml \
    --stack-name "$STACK_NAME" \
    --capabilities CAPABILITY_NAMED_IAM \
    --region "$REGION" \
    --no-fail-on-empty-changeset

  rm /tmp/line-webhook-helper.yaml

  echo ""
  echo "Done! Set this as your LINE webhook URL:"
  get_url
  echo ""
  echo "Steps:"
  echo "  1. Go to LINE Developers Console > Messaging API > Webhook URL"
  echo "  2. Paste the URL above and click Verify + Save"
  echo "  3. Send a message to your bot from LINE"
  echo "  4. Run: ./line-webhook-helper.sh logs"
}

get_url() {
  URL=$(aws cloudformation describe-stacks \
    --stack-name "$STACK_NAME" \
    --query "Stacks[0].Outputs[?OutputKey=='WebhookUrl'].OutputValue" \
    --output text \
    --region "$REGION" 2>/dev/null)

  if [ -z "$URL" ] || [ "$URL" = "None" ]; then
    echo "Stack not deployed. Run: ./line-webhook-helper.sh deploy"
    return 1
  fi
  echo "$URL"
}

tail_logs() {
  echo "Tailing webhook logs (Ctrl+C to stop)..."
  echo "Send a message to your LINE bot, user IDs will appear below."
  echo ""
  aws logs tail /aws/lambda/line-webhook-helper \
    --follow \
    --filter-pattern "LINE USER ID" \
    --region "$REGION"
}

destroy() {
  echo "Destroying webhook helper stack..."
  aws cloudformation delete-stack --stack-name "$STACK_NAME" --region "$REGION"
  aws cloudformation wait stack-delete-complete --stack-name "$STACK_NAME" --region "$REGION"
  echo "Done! Webhook helper removed."
}

case "${1:-}" in
  deploy)  deploy ;;
  url)     get_url ;;
  logs)    tail_logs ;;
  destroy) destroy ;;
  *)
    echo "Usage: ./line-webhook-helper.sh {deploy|url|logs|destroy}"
    echo ""
    echo "  deploy   - Create a temporary webhook endpoint"
    echo "  url      - Print the webhook URL"
    echo "  logs     - Tail logs and show LINE user IDs"
    echo "  destroy  - Remove all resources"
    ;;
esac
