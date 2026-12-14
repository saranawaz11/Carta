# Permanently shut down Carta

This is a **manual AWS Console checklist**, not a Terraform destroy procedure.
It covers the resources described by `iac/`, including optional resources that
may never have been applied. Do not delete anything just because its name looks
similar: check its account, region, tags, ownership, and dependencies first.
AWS's interface and prices can change.

**Nothing is deleted by reading this file.** Terminating an instance, deleting
volumes, snapshots, databases, secrets, or buckets can permanently destroy data.
Back up what you need and confirm the application is no longer in use.

Names in this checklist use the default `carta-studio` project and
`cartastudio.me` domain. If configured differently, substitute the actual
project and domain, and check for resources left under earlier names too.

## Before starting

- [ ] Sign in to the correct AWS account and select the deployed region
  (the checked-in defaults use `us-east-1`). Repeat for **dev and prod**, and
  check any other regions where you created Carta resources.
- [ ] Record the Carta resource IDs and names. Look for `Project=carta-studio`
  and `Environment=dev` or `prod`, but don't rely on tags alone. Some resources
  are shared or untagged. Resources below are expected, not proof they exist.
- [ ] Disable Carta deployment automation and scheduled jobs so nothing
  recreates resources. Tell users the app is shutting down.
- [ ] Export any needed Neon database data, Redis data, release artifacts, logs,
  and configuration. Store backups securely and test that they can be restored.
  Terraform state can contain sensitive data; protect any backup of it.
- [ ] Decide whether to retain the domain, DNS, backups, audit logs, and AWS
  account. Keeping any of them may incur charges.

## 1. Take each environment offline

Repeat these steps for `dev` and `prod`. Never release an IP while DNS still
points to it: someone else could later receive that IP.

1. **Route 53 > Hosted zones > `cartastudio.me`:** remove or update the
   application's A/AAAA records (`dev.cartastudio.me` for dev and the apex
   `cartastudio.me` for prod). Check for any old `prod.cartastudio.me` record.
   Do not remove Clerk, email, verification, or other records still in use.
   Wait for DNS caches to expire before releasing the corresponding IP.
2. **Route 53 > Health checks:** delete each Carta public health check, if
   present. **CloudWatch > Alarms:** delete Carta alarms in the app region and
   check `us-east-1` for the Route 53 alarm. Otherwise, stop/termination will
   generate alerts. These monitoring resources exist only if applied.
3. **EC2 > Lifecycle Manager:** disable or delete the environment's Redis DLM
   policy so it stops creating snapshots. Deleting the policy does not itself
   mean existing snapshots were deleted.
4. **EC2 > Instances:** select only the environment's Carta instance. If
   termination protection is enabled, disable it first. Choose **Instance
   state > Terminate (delete) instance**. This stops nginx, frontend, backend,
   Redis, and the host timers together. Termination is irreversible.
   The configured root disk is set to delete on termination; confirm the actual
   volume setting and do not assume other attached volumes are deleted.
5. **EC2 > Elastic IPs:** after DNS has been updated and caches have expired,
   disassociate the environment's Elastic IP if necessary, then **Release
   Elastic IP address**. Terminating the instance does not release the allocation;
   allocated public IPv4 addresses can continue to cost money.
6. **EC2 > Volumes:** check the instance's root disk and separately managed
   Redis EBS volume. Once detached and after any required backup, delete the
   Carta volumes you no longer need. **EC2 > Snapshots:** separately delete
   unneeded Carta Redis snapshots, including any manually created backups.
   Check for retained AMIs or backup policies before deleting shared snapshots.
7. **Secrets Manager:** schedule deletion of the environment's three secrets:
   `carta-studio/<env>/database-url`, `openai-api-key`, and
   `clerk-secret-key`. In the console, choose a recovery window of at least
   seven days; deletion is not immediate. Check for replicas in other regions.
8. **CloudWatch > Log groups:** after exporting any needed logs, delete
   `/carta-studio/<env>/proxy`, `frontend`, `backend`, `redis`, and `deploy`.
   Their metric filters are removed with the groups; check for any remaining
   Carta filters. Custom metrics cannot be manually deleted: stop their
   publishers and they eventually expire.
9. **SNS > Topics:** delete the environment's Carta host-alert topic and, if
   created in another-region deployment, its `us-east-1` Route 53 alert topic.
   Check subscriptions before deleting a topic.
10. **IAM > Roles:** after the instance and DLM policy no longer use them,
    delete only their Carta EC2 and Redis-DLM roles and associated instance
    profile, if present. Detach policies as required; do not delete AWS-managed
    policies or roles shared with other workloads.
11. **VPC:** for the environment's Carta VPC, remove remaining Carta network
    interfaces or dependencies, then delete its public subnet, custom route
    table and association, and host security group. Detach and delete its
    internet gateway, then delete the VPC. The default security group is removed
    with the VPC; it cannot be deleted independently. Verify each dependency
    before removal and do not delete another workload's network resources.

## 2. Remove shared deployment and audit resources

Do this only after **both** environments have stopped using them.

- [ ] **ECR > Private repositories:** delete `carta-studio-frontend` and
  `carta-studio-backend`, including images, if no rollback or redeployment is
  needed. Repository lifecycle policies go with their repositories.
- [ ] **S3 > Buckets:** back up, empty, and delete the shared
  `carta-studio-releases-<account-id>-<region>` bucket. It is versioned, so
  remove **all object versions and delete markers**, not just current objects.
  Its bucket policy explicitly denies `s3:DeleteObject` and
  `s3:DeleteObjectVersion` in the `DenyDeletes` statement. An authorized
  administrator must intentionally remove that specific deny in **Permissions
  > Bucket policy** before emptying it. Do not bypass retention or legal holds.
- [ ] **CloudTrail > Trails:** if the optional `carta-studio-trail` was
  created and its audit data is no longer required, delete the trail, then
  empty all versions and delete its
  `carta-studio-cloudtrail-<account-id>-<region>` S3 bucket. Keep it if needed
  for compliance or other workloads. Default CloudTrail Event History is
  separate from this optional trail.
- [ ] **IAM > Policies:** detach and delete only unused Carta customer-managed
  deploy policies: `carta-studio-deployer` and
  `carta-studio-deploy-ssm-<env>`. Check attached users, groups, and roles first.
- [ ] **AWS Budgets:** keep `carta-studio-monthly-cost` until the last billing
  review; optionally delete it afterwards.

### Terraform state: last

- [ ] Keep the `carta-studio-tfstate-<account-id>-<region>` S3 bucket until
  the rest of the cleanup is verified. It contains the state for all stacks and
  useful resource IDs. If you will never use it again, first make any required
  protected backup, then empty **all versions and delete markers** and delete
  the bucket. An authorized administrator needs the appropriate S3 permissions.
- [ ] Detach and delete unused `carta-studio-tfstate-<stack>` IAM policies.
  They cover `bootstrap`, `artifacts`, `audit`, `dns`, `dev`, and `prod`.
- [ ] Manual console deletion does **not** update Terraform state or source
  files. Old state becomes stale; a later `terraform apply` can recreate
  resources or fail. Do not reapply the old configuration without deliberately
  reconciling or rebuilding it.

## 3. Domain and DNS: choose what to keep

**You do not have to release or cancel the domain when removing EC2.** Domain
registration, the Route 53 hosted zone, DNS records, Elastic IP, and EC2
instance are separate things.

### Replacing EC2 but keeping the domain

- An A record maps a name to an IP; it is not attached directly to an EC2
  instance. Route 53 does not automatically find a replacement instance.
- To keep the same IP, **retain** the existing Elastic IP and associate it with
  the new EC2 instance in the same AWS region. The existing A record can then
  continue to point to that IP. Verify the record, security group, and public
  reachability.
- If you released the old Elastic IP or use a different public IP, update the A
  record to the new address. DNS caches can take time to update, and a released
  IP is not guaranteed to be available again.
- Set up the new host, certificates, secrets, and application deployment again.
  The old certificate was stored on the old host's root disk; issue or restore
  it on the new host. Retained Redis volumes can only attach to an instance in
  the same Availability Zone; restore from backup if needed.

### Permanently ending the domain or Route 53 DNS

- To **keep the domain**, retain its registration and renew it with its
  registrar. Keeping a Route 53 hosted zone incurs its own charge.
- To stop using Route 53 DNS but keep the domain, first move all needed records
  to another DNS provider, update the registrar's nameservers, and verify
  delegation. Then delete the old hosted zone. Leaving the registrar delegated
  to a deleted hosted zone creates a domain-hijacking risk.
- To delete the hosted zone, first remove its non-default records after checking
  dependencies; leave the default NS and SOA records for Route 53 to remove
  with the zone. Deleting the zone does **not** cancel domain registration.
  A newly created hosted zone has different nameservers; update the registrar.
- If you no longer want to own the domain, manage auto-renewal or cancellation
  with the **registrar**, separately from deleting Route 53 DNS. Once ownership
  lapses, someone else may acquire the name. Consider email, sign-in, and old
  links before allowing that to happen.

## 4. Services outside this AWS stack

- [ ] **Neon:** export the Postgres database if needed, then delete only the
  Carta project/database and review its billing plan.
- [ ] **Clerk:** export any required user data, delete only the Carta
  application if no longer needed, and review its subscription and DNS records.
- [ ] **OpenAI:** revoke Carta-specific API keys, remove project resources and
  review its spending/billing in the OpenAI dashboard. Do not cancel a shared
  account or key used by other applications.
- [ ] Review any Carta-specific CI/CD secrets, integrations, subscriptions,
  domain registrar renewals, and third-party hosting used outside these stacks.

## 5. Final cost check

- [ ] In **AWS Billing > Bills** and **Cost Explorer**, review each region and
  service for remaining charges. Billing data can lag; check again after a
  billing cycle. Check public IPv4 allocations, EBS volumes and snapshots, S3
  versions, Route 53 hosted zones and health checks, ECR, CloudWatch logs and
  alarms, Secrets Manager, and any optional trail.
- [ ] Check the other providers' dashboards and the registrar independently.
  This checklist does not close the AWS account or cancel unrelated services.

## AWS references

- [EC2 termination and retained resources](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/how-ec2-instance-termination-works.html)
- [Deleting a Route 53 hosted zone](https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/DeleteHostedZone.html)
- [Deleting S3 object versions](https://docs.aws.amazon.com/AmazonS3/latest/userguide/DeletingObjectVersions.html)
- [Deleting Secrets Manager secrets](https://docs.aws.amazon.com/secretsmanager/latest/userguide/manage_delete-secret.html)
