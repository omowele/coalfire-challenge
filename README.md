# coalfire-challenge
A proof-of-concept AWS environment: a segmented VPC, an Apache web tier in an Auto Scaling Group behind an Application Load Balancer, and an SSH-restricted management host. Part Two (analysis, improvement plan, runbook) follows the deployment notes.

## Architecture

```mermaid
flowchart TB
  inet((Internet))
  admin((Admin IP / CIDR))
  subgraph VPC["VPC 10.1.0.0/16 (2 AZs)"]
    subgraph MGMT["Management subnets (public) 10.1.0.0/24, 10.1.1.0/24"]
      ALB["Application Load Balancer<br/>80/443 from internet"]
      BAST["Management EC2 t2.micro<br/>SSH from admin CIDR only"]
      NAT["NAT gateway per AZ"]
    end
    subgraph APP["Application subnets (private) 10.1.10.0/24, 10.1.11.0/24"]
      ASG["ASG: 2 to 6 x t2.micro, Apache<br/>SSH from management SG, HTTP from ALB SG"]
    end
    subgraph BE["Backend subnets (isolated) 10.1.20.0/24, 10.1.21.0/24"]
      BEN["No route to or from the internet"]
    end
  end
  CW["CloudWatch alarms"] --- SNS["SNS email alerts"]
  inet -->|HTTP/HTTPS| ALB
  admin -->|SSH 22| BAST
  ALB -->|HTTP 80| ASG
  BAST -->|SSH 22| ASG
  ASG -->|package installs| NAT --> inet
  ASG -.-> CW
  BAST -.-> CW
```

## Solution overview

| Requirement | Implementation |
|---|---|
| 1 VPC, 10.1.0.0/16 | `terraform-aws-modules/vpc/aws` in `main.tf` |
| 3 subnet tiers (Application, Management, Backend), all /24, two AZs | 6 subnets: management `10.1.0.0/24`, `10.1.1.0/24`; application `10.1.10.0/24`, `10.1.11.0/24`; backend `10.1.20.0/24`, `10.1.21.0/24` |
| Management reachable from the internet; others not | Management has an internet gateway route. Application has outbound-only NAT. Backend has no internet route |
| ASG of Linux hosts in the application subnets, 2 to 6, `t2.micro` | `terraform-aws-modules/autoscaling/aws`, Amazon Linux 2023 |
| ASG SG: SSH from management host, web from ALB, nothing external | SG rules reference the management and ALB security groups, no CIDR rules |
| Scripted Apache install | `scripts/user_data.sh` |
| Management EC2, `t2.micro`, SSH from a single IP or network | SG allows port 22 from `admin_cidr` only (`0.0.0.0/0` rejected) |
| SSH from management host to the ASG | Same key pair on both; use `ssh -A` agent forwarding |
| One ALB sending web traffic to the ASG | `terraform-aws-modules/alb/aws`, listener to a target group the ASG registers into |

## Files

| Path | What it does |
|---|---|
| `main.tf` | VPC, ALB and ASG registry modules; security groups; IAM role; management host |
| `monitoring.tf` | SNS topic and CloudWatch alarms |
| `variables.tf`, `outputs.tf` | Inputs and outputs |
| `scripts/user_data.sh` | Installs Apache |
| `bootstrap-oidc/` | One-time OIDC provider, plan and apply roles, and state bucket |
| `.github/workflows/terraform.yml` | `fmt`, `validate`, `plan`, and an approval-gated `apply` |

## Deployment instructions

Requires Terraform 1.10 or newer, the AWS CLI with credentials, an SSH key pair, and the state bucket from the one-time setup under Pipeline.

```
cp terraform.tfvars.example terraform.tfvars   # set admin_cidr, ssh_public_key, alarm_email
terraform init -backend-config="bucket=<state_bucket>"
terraform plan -out tfplan
terraform apply tfplan
```

Verify:

```
curl http://$(terraform output -raw alb_dns_name)          # refresh a few times: both instances and AZs appear
ssh-add ~/.ssh/id_rsa
ssh -A ec2-user@$(terraform output -raw management_public_ip)
ssh ec2-user@<app instance private IP>                      # from the management host
```

`terraform destroy` removes everything. Set `alarm_email` to receive alerts (confirm the subscription email AWS sends).

### Pipeline

Pull requests run `fmt`, `validate` and `plan`. A push to `main` (or a manual run on `main`) also queues `apply`, which waits for a reviewer to approve the `production` environment and then applies the exact plan shown in the run. The jobs sign in with OIDC, so no access keys are stored. The plan job uses a read-only role; the apply role can only be assumed from `production`.

One-time setup:

```
cd bootstrap-oidc
terraform init
terraform apply          # prints role_arn, apply_role_arn, state_bucket
```

1. In GitHub, create the `production` environment (Settings > Environments), add a required reviewer, and limit deployment branches to `main`.
2. Add the settings below.

| Name | Type | Value |
|---|---|---|
| `AWS_ROLE_ARN` | repository variable | `role_arn` |
| `TF_STATE_BUCKET` | repository variable | `state_bucket` |
| `SSH_PUBLIC_KEY` | repository variable | your public key |
| `AWS_APPLY_ROLE_ARN` | `production` environment variable | `apply_role_arn` |
| `ADMIN_CIDR` | repository secret | your IP, e.g. `x.x.x.x/32` |
| `ALARM_EMAIL` | repository secret | alert address (optional) |
| `PLAN_PASSPHRASE` | repository secret | any long random string |

## Design decisions and assumptions

- **Six subnets.** "3 subnets across two AZs" is read as three tiers with one /24 per AZ.
- **ALB in the management subnets.** The spec only makes the management tier internet-facing, and an internet-facing ALB must sit in public subnets. A larger build would add dedicated public subnets for it.
- **Backend tier is empty.** Nothing in the requirements uses it. It is created and isolated (no internet route) so a database could go there.
- **NAT per AZ.** The private web servers need outbound access to install Apache, so each AZ gets a NAT gateway. This costs more than one shared gateway, but losing an AZ doesn't break outbound access in the other.
- **Registry modules.** VPC, ALB and ASG use public `terraform-aws-modules`, written the way their README examples show. Coalfire's AWS modules were encouraged but I found no public AWS modules in their GitHub org (checked December 2026).
- **Instances.** Amazon Linux 2023, `t2.micro` as required, region `us-east-1`.
- **SSH.** Agent forwarding means no private key is stored on the management host. Session Manager also works because the instances have an SSM role.
- **HTTP only.** There is no domain or certificate, so the listener is port 80. HTTPS is the first item in the improvement plan.
- **Remote state.** State is in a versioned S3 bucket with lock-file locking.

## Operational analysis

### Security gaps
- No HTTPS or WAF by default.
- The management host is an internet-facing SSH jump box protected by one IP allow-list and a long-lived key.
- Outbound traffic from the web tier is limited to ports 80 and 443 but not to specific destinations.
- No GuardDuty, CloudTrail, Config or VPC flow logs are configured in this stack.
- No application log shipping or memory metrics.
- Terraform state is in S3 without cross-region replication.
- The ALB and the management host share the public subnets.

### Availability issues
- One management host in one AZ. A status-check alarm auto-recovers it, but it isn't redundant.
- Apache is installed at boot from public mirrors, so scale-out depends on NAT and mirror availability and takes minutes.
- `t2.micro` CPU credits can run out under sustained load.
- No multi-region or disaster recovery.

### Cost optimization opportunities
- Two NAT gateways are the main fixed cost. VPC endpoints plus a pre-built AMI would remove the need for them.
- `t3.micro` or Graviton (`t4g.micro`) is cheaper with better baseline performance than `t2.micro`.
- Savings Plans for the two-instance baseline, Spot for burst capacity.
- Session Manager could replace the management host and its public IP.

### Operational shortcomings
- Alarms notify only if `alarm_email` is set and confirmed.
- No automated backups or AMI pipeline. The web tier is stateless, so recovery means redeploying, but the management host has no restore path other than re-creating it.
- No patching strategy. Instances only get updates when they are replaced.
- No drift detection between applies.

## Improvement plan (priority order)

| # | Change | Area | Why this order |
|---|---|---|---|
| 1 | HTTPS on the ALB (ACM certificate, 80 to 443 redirect) and a WAF | Security | Traffic is clear text; high impact, low effort. |
| 2 | State bucket replication and scheduled drift detection | Maintainability | Protects the source of truth before others work on it |
| 3 | Replace the SSH jump host with Session Manager | Security and cost | Removes the only internet-facing login surface |
| 4 | GuardDuty, CloudTrail and VPC flow logs | Security | Detection and audit coverage |
| 5 | Pre-built AMI (Packer) with Apache baked in, plus instance refresh for patching | Resilience | Faster, repeatable scale-out, and removes a runtime dependency on public mirrors |
| 6 | VPC endpoints, then remove NAT gateways | Cost | Biggest fixed cost, after the AMI removes the package dependency |
| 7 | Move to `t3`/Graviton and buy a Savings Plan | Cost | Optimization once the above is stable |

### Implemented in this repo
1. **Tightened security groups.** The web tier takes SSH only from the management SG and HTTP only from the ALB SG. Outbound rules are limited to 80/443 (management host: SSH inside the VPC and 443). `admin_cidr` rejects `0.0.0.0/0`.
2. **Monitoring.** An SNS email topic and CloudWatch alarms: unhealthy targets, high CPU, fewer than 2 instances in service, and management host status check with auto-recovery.
3. **Instance hardening.** IMDSv2 required, encrypted gp3 root volumes, ELB health checks on the ASG so instances with a dead Apache are replaced.
4. **Resilience.** One NAT gateway per AZ.

## Runbook

### Deploy and operate
1. Deploy with the steps above. Check `terraform output` for the ALB DNS name and the management IP.
2. Change capacity: edit `min_size` and `max_size` in the `asg` module block in `main.tf`, then `terraform apply`.
3. Roll instances (for a new AMI or user data): `aws autoscaling start-instance-refresh --auto-scaling-group-name <name>`.
4. Change the admin IP: update `admin_cidr` and apply.

### Responding to an EC2 outage
**Web instance (ASG):**
1. The `unhealthy-hosts` alarm fires. Check `aws elbv2 describe-target-health --target-group-arn <arn>`.
2. The ASG replaces instances that fail ELB health checks after the grace period. Confirm with `aws autoscaling describe-scaling-activities --auto-scaling-group-name <name>`.
3. If many or all hosts are unhealthy, suspect the bootstrap script or the NAT gateway. Open Session Manager on an instance and check `/var/log/cloud-init-output.log` and `systemctl status httpd`.
4. To recycle a stuck instance: `aws autoscaling terminate-instance-in-auto-scaling-group --instance-id <id> --no-should-decrement-desired-capacity`.

**Management host:** the `management-status-check` alarm auto-recovers it with the same ID and IP. If it can't recover, run `terraform apply -replace=aws_instance.management`. Web traffic is unaffected. Use Session Manager to reach the web instances meanwhile.

### Restoring data if an S3 bucket were deleted
This stack creates no S3 bucket, and the web tier is stateless. For a bucket you add later (for example ALB access logs or Terraform state):
- **Objects deleted, bucket intact:** with versioning on, remove the delete markers (`aws s3api list-object-versions`, then delete the marker versions) or copy the previous version back.
- **Bucket deleted:** S3 can't restore a deleted bucket. Recreate it with Terraform, then restore the data from a replica or backup. That means cross-region replication or AWS Backup for S3 must already be in place, and for important data MFA delete or Object Lock. Terraform state in particular should live in a versioned bucket with replication.

## Evidence of deployment

The pipeline runs `fmt`, `validate` and `terraform plan` against a real AWS account on every push. The plan shows 55 resources to add, 0 to change, 0 to destroy:
https://github.com/omowele/coalfire-sre-challenge/actions/runs/47620211299 (see the run summary).

## References

- https://registry.terraform.io/modules/terraform-aws-modules/vpc/aws/latest
- https://registry.terraform.io/modules/terraform-aws-modules/alb/aws/latest, [examples](https://github.com/terraform-aws-modules/terraform-aws-alb/tree/master/examples)
- https://registry.terraform.io/modules/terraform-aws-modules/autoscaling/aws/latest, [examples](https://github.com/terraform-aws-modules/terraform-aws-autoscaling/tree/master/examples)
- https://registry.terraform.io/providers/hashicorp/aws/latest/docs
- https://docs.aws.amazon.com/linux/al2023/ug/ec2.html
- https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/Install-CloudWatch-Agent.html
- https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/ec2-instance-recover.html
- https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-aws
