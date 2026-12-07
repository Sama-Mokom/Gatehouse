# Operations

This is the runbook for the single staging host. It assumes you have AWS CLI
access to the account and SSM Session Manager access to the instance.

## Daily checks

| Check | Command | Healthy result |
|---|---|---|
| Deployment record | `aws ssm get-parameter --name /gatehouse/staging/last-deployed-sha --query Parameter.Value --output text` | The intended release SHA |
| Instance reachable in SSM | `aws ssm describe-instance-information --query 'InstanceInformationList[].InstanceId'` | Your instance ID is listed |
| Compose status | `sudo docker compose --env-file /opt/gatehouse/.env.staging -f /opt/gatehouse/compose.staging.yaml ps` | db/api/web healthy; worker/scheduler running |
| Disk | `df -h / /var/lib/docker /var/backups` | Below 80% used |
| Backup freshness | `sudo cat /var/lib/gatehouse-backup/last-success` | A timestamp less than 12.5 hours old |
| Off-site marker | `sudo ls /var/backups/gatehouse/*/OFFSITE_VERIFIED` | Recent sets carry the marker |
| Alarms | `aws cloudwatch describe-alarms --state-value ALARM --query 'MetricAlarms[].AlarmName'` | Empty |

## Access

There is no inbound application port and no SSH rule in the reference design.
Use SSM:

```bash
aws ssm start-session --target <instance-id>
```

For the web UI:

```bash
aws ssm start-session --target <instance-id> \
  --document-name AWS-StartPortForwardingSession \
  --parameters '{"portNumber":["8080"],"localPortNumber":["8080"]}'
```

Then open http://127.0.0.1:8080. The port forward is authenticated by IAM and
does not expose the host to the internet.

## Logs

| Source | Command |
|---|---|
| API, worker, scheduler, web | `sudo docker compose --env-file /opt/gatehouse/.env.staging -f /opt/gatehouse/compose.staging.yaml logs --tail=200 <service>` |
| Host deploy script | `sudo journalctl -u gatehouse-deploy` if invoked by the SSM agent, or the workflow's stdout evidence |
| Last deploy failure | `sudo cat /var/lib/gatehouse-deploy/last-failure.txt` |
| Capture/off-site | `sudo journalctl -u gatehouse-backup-capture -n 200` |
| Monitor | `sudo journalctl -u gatehouse-backup-monitor -n 200` |
| systemd timers | `systemctl list-timers 'gatehouse-*'` |

Docker logs are capped by the Compose logging defaults. For a longer retention
window, configure the Docker daemon's log driver; this reference keeps logs on
the host.

## Host update procedure

The deployment workflow never copies repository files to the host. To update
`ops/deploy.sh`, `deploy/compose.staging.yaml`, or the systemd units:

1. Make the change in a pull request and review the behavior change.
2. On the host, check out the reviewed commit in a scratch directory:

   ```bash
   sudo git clone https://github.com/OWNER/REPO.git /root/gatehouse-update
   sudo git -C /root/gatehouse-update checkout <reviewed-sha>
   ```

3. Run the bootstrap from that checkout:

   ```bash
   cd /root/gatehouse-update
   sudo ./infra/bootstrap-host.sh --skip-tools
   ```

4. Confirm the installed mode and checksum:

   ```bash
   stat -c '%a %U:%G %n' /usr/local/sbin/gatehouse-deploy \
     /opt/gatehouse/compose.staging.yaml
   sha256sum /usr/local/sbin/gatehouse-deploy
   ```

5. Re-deploy the currently running release (idempotent) and confirm the workflow
   still verifies the record.
6. Remove the scratch checkout.

The host does not run `git pull` automatically and the workflow cannot change
these files.

## Secret rotation

| Secret | Where | Rotation |
|---|---|---|
| PostgreSQL password | `/opt/gatehouse/.env.staging` | Generate a new password, update `POSTGRES_PASSWORD` and `DATABASE_URL`, then rotate the DB user with `ALTER ROLE` inside the container. Recreate the services. This is a manually coordinated change; the demo does not automate it. |
| AWS credentials | None long-lived | There is nothing to rotate. OIDC tokens and instance credentials are short-lived automatically. |
| ECR login token | Host memory / Docker config | Removed by the deploy script's trap after every run. The runtime role fetches a new token on the next deploy. |
| Recovery KMS key | Customer-managed, rotation enabled | AWS rotates the backing key material yearly. The key ARN and alias stay stable. |
| Recovery bucket | S3, versioned, SSE-KMS | No credential in the host; the runtime role's policy is scoped to the prefix. |
| GitHub environment | GitHub | Reviewers and variables are the control surface; changing them is an administrative action. |

Application secrets are never in GitHub. Rotating the database password means
updating one root-owned file, not a repository secret.

## Database checks

```bash
sudo docker compose --env-file /opt/gatehouse/.env.staging \
  -f /opt/gatehouse/compose.staging.yaml exec db \
  psql -U gatehouse -d gatehouse -c '\dt'
sudo docker compose --env-file /opt/gatehouse/.env.staging \
  -f /opt/gatehouse/compose.staging.yaml exec db \
  psql -U gatehouse -d gatehouse -c 'select count(*) from notes;'
```

Do not run ad-hoc schema changes on the host. Migrations belong to the migration
container and the reviewed image.

## Disk and ECR

- The database volume is named `gatehouse-staging_db-data`; it survives
  `docker compose down`.
- ECR lifecycle: untagged images expire after 14 days; the most recent 40 tagged
  images are retained. That is the rollback window. Lowering it shortens the
  window.
- `/var/backups/gatehouse` is pruned by the off-site script only for sets with
  an `OFFSITE_VERIFIED` marker and only beyond the retention count (default 4).
- The instance's root volume is encrypted gp3. Grow it rather than deleting old
  data blindly.

## Incident steps

1. **Confirm scope.** Is the app down, wrong, or vulnerable? Check
   `/api/version`, the web build panel, `docker compose ps`, and the last deploy
   summary.
2. **Preserve evidence.** Do not re-deploy before capturing the current
   `/opt/gatehouse/release.json`, last deploy stdout, and relevant logs.
3. **Stop the bleeding.** If the app is serving wrong code, roll forward; if
   there is no safe forward fix, use the explicit rollback procedure in
   `docs/rollback.md`.
4. **If a migration is involved,** do not restart old images without checking
   compatibility. The host deliberately does not do this automatically.
5. **If the host is compromised,** revoke the instance's role permissions (or
   stop the instance), rotate the database password, and treat the instance role
   and any secret it could read as compromised. Rebuild the host from bootstrap
   rather than cleaning it in place.
6. **If a release artifact is wrong,** stop using the digest, publish a new
   release, and note the bad digest. Do not overwrite the manifest.

## Operating the recovery module

```bash
# Manual capture (the timer does this every 12 hours)
sudo /usr/local/sbin/gatehouse-backup-capture

# Manual off-site verification of the newest set
sudo /usr/local/sbin/gatehouse-backup-offsite \
  --set "$(grep '^set=' /var/lib/gatehouse-backup/last-success | cut -d= -f2-)"

# Freshness heartbeat (the timer does this every 15 minutes)
sudo /usr/local/sbin/gatehouse-backup-monitor

# Isolated restore test (does not touch production)
sudo /usr/local/sbin/gatehouse-backup-restore-test
```

See `docs/recovery.md` for the retention model, RPO/RTO, and drills.

## Cost controls

- The reference host is one small instance and one encrypted volume. There is no
  NAT gateway, load balancer, or multi-AZ database.
- The monthly budget in `infra/ecr.yaml` is an alert, not a hard cap. A budget
  cannot stop usage by itself.
- ECR retention is the main storage lever. KMS and S3 in the recovery stack add
  a small fixed cost.
- `infra/teardown.sh` removes the stacks, but the EC2 instance is not in a stack;
  terminate it separately.

## Key and certificate handling

There are no TLS certificates in the reference design because there is no public
endpoint. If a fork adds CloudFront or an ALB, terminate TLS there with ACM,
keep the origin private, and add the corresponding security-group rules. Do not
copy private keys onto this host.
