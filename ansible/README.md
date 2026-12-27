# Ansible host configuration

Ansible configures the Carta EC2 hosts after Terraform creates the AWS
infrastructure. It connects to the hosts through AWS Systems Manager (SSM).

Ansible manages:

- Host packages and the AWS CLI.
- Docker Engine and Docker Compose.
- Redis persistent storage.
- The CloudWatch agent.
- Certificates and certificate renewal hooks.
- Carta host configuration, systemd services, timers, and the operations CLI.
- Application deployments from an exact release manifest in S3.

Ansible does **not** manage IAM, EBS, DNS, alarms, or the release bucket. Those
resources are managed by Terraform.

## 1. Prerequisites

You need:

- AWS credentials with access to the required account and environment.
- The AWS Session Manager plugin.
- Python 3.
- The matching `ansible_controller_policy_arns[dev|prod]` IAM policy.
- Terraform-created EC2 hosts tagged for this project.

Attach the matching controller policy to the IAM user, role, or GitHub OIDC
role that runs Ansible. Production runs through the protected `production`
environment.

## 2. Install Ansible dependencies

Run from the repository root:

```bash
python3 -m pip install -r ansible/requirements.txt
ansible-galaxy collection install -r ansible/requirements.yml
```

Then enter the Ansible directory:

```bash
cd ansible
```

All commands below assume the current directory is `ansible/`.

## 3. Verify the available hosts

Show the EC2 hosts discovered from AWS:

```bash
ansible-inventory -i inventory/aws_ec2.yml --graph
```

The inventory selects only running instances with:

- `ManagedBy=terraform`
- `Project=carta-studio-lab`

Hosts are grouped as `dev` or `prod` from their EC2 `Environment` tag.

## 4. Check the playbooks

Check syntax before changing a host:

```bash
ansible-playbook -i localhost, playbooks/site.yml --syntax-check
ansible-playbook -i localhost, playbooks/deploy.yml --syntax-check
```

## 5. Configure a host

Configure the development host:

```bash
ansible-playbook -i inventory/aws_ec2.yml playbooks/site.yml --limit dev
```

Configure the production host:

```bash
ansible-playbook -i inventory/aws_ec2.yml playbooks/site.yml --limit prod
```

The `site.yml` playbook runs the roles in this order:

1. `common`
2. `docker`
3. `redis_volume`
4. `cloudwatch_agent`
5. `certificates`
6. `carta_host`

Re-run the playbook after changing host tasks, templates, variables, or roles.

For a host that does not yet have a certificate, provide the certificate
email:

```bash
ansible-playbook -i inventory/aws_ec2.yml playbooks/site.yml \
  --limit dev \
  -e certbot_email=<email-address>
```

For production, replace `--limit dev` with `--limit prod`.

## 6. Deploy an application release

Deploy an exact release by passing its S3 release key and S3 object version:

```bash
ansible-playbook -i inventory/aws_ec2.yml playbooks/deploy.yml \
  --limit dev \
  -e release_key="releases/dev/<release-file>.json" \
  -e release_version_id="<s3-version-id>"
```

For a production release:

```bash
ansible-playbook -i inventory/aws_ec2.yml playbooks/deploy.yml \
  --limit prod \
  -e release_key="releases/prod/<release-file>.json" \
  -e release_version_id="<s3-version-id>"
```

The deployment validates the environment, then runs the `carta-ops launcher`
command on the selected host.

## 7. Optional Makefile shortcuts

The following commands provide shorter alternatives to the commands above:

```bash
make install
make inventory
make check
make dev
make prod
```

Deploy development:

```bash
make deploy-dev \
  KEY=releases/dev/<release-file>.json \
  VERSION_ID=<s3-version-id>
```

Deploy production:

```bash
make deploy-prod \
  KEY=releases/prod/<release-file>.json \
  VERSION_ID=<s3-version-id>
```
