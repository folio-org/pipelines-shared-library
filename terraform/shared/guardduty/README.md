## GuardDuty
Enables Amazon GuardDuty in us-west-2 and forwards its findings to the us-east-1 default event bus, where the `guardduty-all-findings` rule delivers them to the `guardduty-findings` SNS topic.

### Install
```shell
terraform init
terraform plan -input=false -out tfplan
terraform apply -input=false tfplan
```
