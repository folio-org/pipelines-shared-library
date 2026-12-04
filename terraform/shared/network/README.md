## Rancher network
This terraform scripts aimed to provision AWS VPC for rancher clusters infrastructure

### Install 

```shell
terraform init
terraform workspace list
terraform workspace new <name> || terraform workspace select <name>
terraform state pull
terraform plan -input=false -out tfplan
terraform apply -input=false tfplan
```

### Destroy
GuardDuty Runtime Monitoring creates a VPC endpoint and a security group in the VPC that are not in this state and block its deletion.
Delete them first:
```shell
VPC_ID=$(aws ec2 describe-vpcs --filters Name=tag:Name,Values=<vpc_name> --query 'Vpcs[0].VpcId' --output text)
aws ec2 describe-vpc-endpoints --filters Name=vpc-id,Values=$VPC_ID Name=tag:GuardDutyManaged,Values=true --query 'VpcEndpoints[].VpcEndpointId' --output text \
  | xargs -r aws ec2 delete-vpc-endpoints --vpc-endpoint-ids
aws ec2 describe-security-groups --filters Name=vpc-id,Values=$VPC_ID Name=tag:GuardDutyManaged,Values=true --query 'SecurityGroups[].GroupId' --output text \
  | xargs -r -n1 aws ec2 delete-security-group --group-id
```
The endpoint is deleted asynchronously: if the security group deletion fails with `DependencyViolation`, retry it in a minute.

```shell
terraform init
terraform workspace list
terraform workspace select <name>
terraform destroy -auto-approve
```



> **_NOTE:_** 
> Before commit changes in scripts do not forget to format
> ```shell
> terraform fmt
> ```
