# Recovery

The recovery module is optional and deliberately separate from the delivery
pipeline. It is demonstration-grade: the mechanics are real, the RPO/RTO numbers
are reasoned, and it is not a certified disaster-recovery plan.

## What it protects

- **Local capture** of the PostgreSQL database and the private file directory
  into one coherent, checksummed set.
- **Off-site** upload to a private, versioned, SSE-KMS bucket, with an
  independent download and checksum verification before anything is marked
  successful.
- **Freshness monitoring**: a CloudWatch heartbeat every 15 minutes, backed by a
  missing-data alarm if the host dies entirely.
- **Restore testing** on isolated temporary containers and a temporary network.

## Infrastructure

Deploy `infra/backup.yaml` after the runtime role:

```bash
aws cloudformation deploy \
  --region <REGION> \
  --stack-name gatehouse-backup \
  --template-file infra/backup.yaml \
  --parameter-overrides \
      ProjectSlug=gatehouse \
      DisplayName=Gatehouse \
      RuntimeRoleName=GatehouseRuntime \
      BackupPrefix=gatehouse/ \
      NotificationEmail=you@example.com \
  --capabilities CAPABILITY_NAMED_IAM
```

The stack creates:

- a customer-managed KMS key with rotation enabled and a 30-day deletion
  window;
- a versioned private S3 bucket with SSE-KMS, `BucketOwnerEnforced`, all public
  access blocks, and a policy that denies insecure transport and any upload that
  is not encrypted with the expected key;
- an SNS topic, optionally with an email subscription;
- a policy on the runtime role that allows list/read/write under the backup
  prefix only, use of the exact key, publish to the exact topic, and
  `PutMetricData` in `Gatehouse/Backup` only;
- a stale-freshness alarm and a capture-failed alarm, both wired to the topic.

Write `/etc/gatehouse/backup.env` from the `BackupEnvFile` output. It is
root-owned, mode `0600`, and contains only identifiers (no credentials):

```bash
sudo install -m 0600 -o root -g root /dev/null /etc/gatehouse/backup.env
sudo editor /etc/gatehouse/backup.env
```

```text
BACKUP_BUCKET=gatehouse-recovery-<account>
BACKUP_KMS_KEY_ARN=arn:aws:kms:<region>:<account>:key/<id>
BACKUP_SNS_TOPIC_ARN=arn:aws:sns:<region>:<account>:gatehouse-recovery-alerts
BACKUP_PREFIX=gatehouse/
BACKUP_METRIC_NAMESPACE=Gatehouse/Backup
BACKUP_REGION=<region>
BACKUP_RETAIN_SETS=4
```

Then enable the timers:

```bash
sudo systemctl enable --now gatehouse-backup-capture.timer
sudo systemctl enable --now gatehouse-backup-monitor.timer
systemctl list-timers 'gatehouse-*'
```

## Capture

The capture script:

1. takes a non-blocking lock, so only one recovery operation runs at a time;
2. checks configuration, container health, free disk, and required tools;
3. stops web, then worker/scheduler, then API; leaves the database running;
4. takes a consistent `pg_dump` with routines/triggers and `--clean --if-exists`,
   compresses it, and records row counts;
5. archives `/var/lib/gatehouse/files` in a deterministic order with per-file
   hashes and the archive path list;
6. compares database logical file paths with archive paths (the demo has no
   database-referenced files, so both lists are empty; a fork with attachments
   changes the query in `ops/recovery/capture.sh`);
7. restarts the application and waits for health;
8. validates archives, writes metadata and `SHA256SUMS`, sets root ownership and
   `0600`, and atomically moves the set into place.

```bash
sudo /usr/local/sbin/gatehouse-backup-capture
```

A set contains:

```text
database.sql.gz
database-counts.txt
files.tar.gz
files.sha256
db-paths.txt
archive-paths.txt
release-images.txt
metadata.txt
SHA256SUMS
```

If the capture fails, the application is restarted in the EXIT trap, a failure
marker is written, the `BackupCaptureFailed` metric is published, and the SNS
topic is alerted.

## Off-site verification

```bash
sudo /usr/local/sbin/gatehouse-backup-offsite --set <set-directory>
```

Every object is uploaded with `--sse aws:kms` and the exact key. The script then
calls `head-object` and asserts the algorithm, the key, and a non-null version
ID. It downloads the whole set, re-validates `SHA256SUMS`, writes a local
`OFFSITE_VERIFIED` marker, uploads that marker, and only then updates
`/var/lib/gatehouse-backup/last-success`.

Local pruning removes only sets older than `BACKUP_RETAIN_SETS` that carry the
off-site marker.

## Monitoring

Every 15 minutes the monitor checks the age of the success marker:

- under 12.5 hours: publish `OffsiteBackupFresh = 1`;
- otherwise: publish `0` and send one SNS alert, at most once per 12 hours.

The CloudWatch `gatehouse-offsite-backup-stale` alarm treats missing metric data
as breaching. It is the backstop if the host disappears.

`gatehouse-backup-capture-failed` fires when the capture or restore script
publishes `BackupCaptureFailed >= 1`.

## Restore test

```bash
sudo /usr/local/sbin/gatehouse-backup-restore-test
# or a specific set:
sudo /usr/local/sbin/gatehouse-backup-restore-test --set /var/backups/gatehouse/...
```

The test:

1. verifies the set's checksums;
2. creates a temporary Docker network, volume, database container, and API
   container;
3. restores the dump and compares row counts;
4. restores the files, verifies per-file hashes, and compares path lists;
5. starts the recorded API digest against the restored database and waits for
   `/readyz`;
6. removes every temporary resource in a trap.

It never touches the live stack.

## RPO and RTO

| Metric | Design value |
|---|---|
| RPO (local) | 12 hours: captures run every 12 hours. The last completed set is the worst-case loss. |
| RPO (off-site) | 12 hours plus the upload/verification window; a set is not considered recoverable until `OFFSITE_VERIFIED` exists. |
| RTO | Roughly 30–60 minutes for one small host: provision, bootstrap, restore the dump and files, start the recorded digest, verify. The restore test is the rehearsal; the actual number depends on dump size and human availability. |
| Alarm detection | 1 hour for missing freshness (four 15-minute periods), because a single missed heartbeat is not worth waking someone. |

These are reasoned estimates for the demo, not measured production SLOs.

## Drill cadence

- **Monthly:** run the isolated restore test and record the result.
- **Quarterly:** restore to a fresh host, not only temporary containers, and
  time it end-to-end.
- **After any schema migration that changes file references:** run a capture and
  an off-site verification immediately.
- **After rotating the KMS key alias or bucket:** run one capture and one restore
  test.

## Limitations

- A capture stops the application for the duration of the dump and archive. The
  demo is small; a real system would use a snapshot or a replica.
- The database and file archive are coherent with respect to each other only
  because the app is stopped. Do not remove that step without a different
  consistency mechanism.
- The demo has no user-uploaded files by default; the path comparison is a
  harness that a fork must point at its own attachment table.
- The KMS key and bucket are retained on stack deletion. `teardown.sh` deletes
  the stack but does not force-delete retained data. Remove the bucket and
  schedule the key deletion deliberately.
- This is not a certified disaster-recovery plan, and it has never been tested
  against a real regional outage.
