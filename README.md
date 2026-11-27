# MySQL Disaster Recovery Lab

Runbook for setup, backup, restore, and point-in-time recovery (PITR) using Windows,
PowerShell, and Docker Desktop.

**Environment:** Windows + PowerShell + Docker Desktop  
**Database:** MySQL Community Server 8.4.13  
**Project directory:** `C:\mysql-dr-lab`  
**Cost:** Free / Open Source  
**Purpose:** Practice MySQL replication, backup, disaster recovery, Point-in-Time Recovery (PITR), and RPO/RTO measurement.

> **Status:** Setup, replication, full backup, and full restore tested. Binary-log archives
> have been copied and hashed. PITR replay remains unverified; the current container image
> does not include `mysqlbinlog`.

---

## Contents

- [1. Project Objectives](#1-project-objectives)
- [2. Prerequisites](#2-prerequisites)
- [3. Project Directory Structure](#3-project-directory-structure)
- [4. Deploy MySQL Instances](#4-deploy-mysql-instances)
- [5. GTID Replication](#5-gtid-replication)
- [6. Full Backup](#6-full-backup)
- [7. Binary-log Archival](#7-binary-log-archival)
- [8. Restore Testing](#8-restore-testing)
- [9. Point-in-Time Recovery (PITR)](#9-point-in-time-recovery-pitr)
- [10. RPO and RTO Measurement](#10-rpo-and-rto-measurement)
- [11. Operational Safety Checklist](#11-operational-safety-checklist)
- [12. Current Project Progress](#12-current-project-progress)
- [13. Future Improvements](#13-future-improvements)

---

## 1. Project Objectives

This lab demonstrates how to:

1. Configure multiple MySQL instances.
2. Configure GTID-based replication.
3. Maintain a primary, replica and DR instance.
4. Create full database backups.
5. Archive MySQL binary logs.
6. Restore a full backup into a separate instance.
7. Recover data to a specific point in time.
8. Verify backup integrity.
9. Measure Recovery Point Objective (RPO) and Recovery Time Objective (RTO).

### 1.1 Architecture

| Instance | Container | Host port | Server ID | Purpose |
|---|---|---:|---:|---|
| Primary | mysql-primary | 3307 | 101 | Main writable database |
| Replica | mysql-replica | 3308 | 102 | Replication standby |
| DR | mysql-dr | 3309 | 103 | Disaster recovery standby |
| Recovery | mysql-recovery | 3310 | 104 | Backup/PITR restoration |

All containers use MySQL 8.4.

### 1.2 Architecture overview

```text
                    Applications
                         |
                         v
                 MySQL PRIMARY
                   Port 3307
                   Server ID 101
                         |
                GTID Replication
                   /         \
                  v           v
          MYSQL REPLICA     MYSQL DR
            Port 3308       Port 3309
            ID 102          ID 103


              Backup Process
                    |
                    v
          Full SQL Backup + Binlogs
                    |
                    v
           Windows Backup Repository
              C:\mysql-dr-lab
                    |
                    v
            MYSQL RECOVERY
               Port 3310
               ID 104
```

**Important:** The recovery instance is independent. Restore operations must not overwrite the primary, replica or DR instances.

---

## 2. Prerequisites

Install:

- Docker Desktop
- Docker Compose
- PowerShell
- MySQL command-line client (`mysql` and `mysqldump` are available inside the containers)
- A compatible MySQL 8.4 `mysqlbinlog` client for binlog decoding and PITR (not included in the current container image)

Verify Docker:

```powershell
docker --version
docker compose version
```

Start Docker Desktop before running the lab.

Navigate to the project:

```powershell
cd C:\mysql-dr-lab
```

---

## 3. Project Directory Structure

The project uses this directory structure:

```text
C:\mysql-dr-lab
│
├── compose.yaml
├── .env
│
├── backups
│   ├── full
│   ├── binlogs
│   └── checksums
│
├── scripts
│   ├── backup-full.ps1
│   └── archive-binlogs.ps1
│
├── config
└── logs
```

Create missing directories:

```powershell
mkdir scripts -Force
mkdir backups\full -Force
mkdir backups\binlogs -Force
mkdir backups\checksums -Force
mkdir config -Force
mkdir logs -Force
```

### 3.1 Environment variables

The `.env` file contains the credentials used by the lab.

Example:

```dotenv
MYSQL_ROOT_PASSWORD=replace-with-a-unique-root-password

MYSQL_DATABASE=dr_lab
MYSQL_APP_USER=dr_app
MYSQL_APP_PASSWORD=replace-with-a-unique-app-password

REPLICATION_USER=repl_user
REPLICATION_PASSWORD=replace-with-a-unique-replication-password

BACKUP_USER=backup_user
BACKUP_PASSWORD=replace-with-a-unique-backup-password
```

Use the actual values configured in your environment.

**Security:** Never commit `.env` to a public Git repository. Use different, securely generated passwords outside this lab.

---

## 4. Deploy MySQL Instances

The [Compose file](compose.yaml) is the source of truth for the four MySQL services, their server IDs, ports, settings, network, and persistent data volumes. The primary also mounts `.\backups` at `/backups` for backup and binlog files.

List the configured services:

```powershell
docker compose config --services
```

Start the environment:

```powershell
docker compose up -d
```

Check status:

```powershell
docker compose ps
```

**Important:** Never run `docker compose down -v` when you want to preserve your database volumes.

---

## 5. GTID Replication

### 5.1 Verify MySQL server IDs

Run on each instance:

```sql
SELECT
    @@hostname AS hostname,
    @@server_id AS server_id,
    @@port AS port,
    @@log_bin AS binary_logging,
    @@binlog_format AS binlog_format;
```

Expected server IDs:

| Instance | Server ID |
|---|---:|
| Primary | 101 |
| Replica | 102 |
| DR | 103 |
| Recovery | 104 |

### 5.2 Create the replication user

Execute on the primary:

```sql
CREATE USER 'repl_user'@'%'
IDENTIFIED BY 'replace-with-a-unique-replication-password';

GRANT REPLICATION SLAVE, REPLICATION CLIENT
ON *.*
TO 'repl_user'@'%';
```

Use the actual configured replication password.

### 5.3 Configure replica and DR

Execute on both replica and DR:

```sql
CHANGE REPLICATION SOURCE TO
    SOURCE_HOST = 'mysql-primary',
    SOURCE_PORT = 3306,
    SOURCE_USER = 'repl_user',
    SOURCE_PASSWORD = 'replace-with-a-unique-replication-password',
    SOURCE_AUTO_POSITION = 1,
    GET_SOURCE_PUBLIC_KEY = 1;

START REPLICA;
```

Check replication:

```sql
SHOW REPLICA STATUS\G
```

Important fields:

```text
Replica_IO_Running: Yes
Replica_SQL_Running: Yes
Seconds_Behind_Source: 0
```

`Seconds_Behind_Source` is not a complete measure of replication health. Check both replication threads and the reported errors.

### 5.4 Test replication

On the primary:

```sql
CREATE DATABASE IF NOT EXISTS dr_lab;

USE dr_lab;

CREATE TABLE IF NOT EXISTS replication_test (
    id INT AUTO_INCREMENT PRIMARY KEY,
    message VARCHAR(255),
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

INSERT INTO replication_test (message)
VALUES ('Replication test successful');
```

On replica and DR:

```sql
SELECT * FROM dr_lab.replication_test;
```

The inserted record should appear on both instances.

**Phase 2 status:** Successfully tested.

---

## 6. Full Backup

The lab uses native MySQL `mysqldump`.

This is a logical backup: database structures and data are exported as SQL statements.

### 6.1 Create a dedicated backup user

Execute on the primary:

```sql
CREATE USER 'backup_user'@'%'
IDENTIFIED BY 'replace-with-a-unique-backup-password';

GRANT
    SELECT,
    SHOW VIEW,
    TRIGGER,
    EVENT,
    SHOW_ROUTINE,
    RELOAD,
    REPLICATION CLIENT,
    REPLICATION SLAVE
ON *.*
TO 'backup_user'@'%';

SHOW GRANTS FOR 'backup_user'@'%';
```

This is a lab account. In production, restrict account access and privileges according to the backup architecture.

### 6.2 Configure the backup mount

The backup bind mount is defined under `mysql-primary` in [compose.yaml](compose.yaml). Edit that file if you need to change the mount or add environment variables.

If you add new environment variables or mounts to the service, recreate only the primary service:

```powershell
docker compose up -d --force-recreate mysql-primary
```

This preserves the named database volume.

### 6.3 Full backup script

Use the maintained [full-backup script](scripts/backup-full.ps1) from the project directory:

Run:

```powershell
.\scripts\backup-full.ps1
```

The script reads credentials from the resolved Compose configuration, runs `mysqldump` in the primary container, and writes the SQL dump and SHA-256 manifest under `backups`. Ensure the `backups\full` and `backups\checksums` directories exist first.

### 6.4 Verify backup integrity

```powershell
$backup = Get-ChildItem .\backups\full\full_*.sql |
    Sort-Object LastWriteTime -Descending |
    Select-Object -First 1

if ($null -eq $backup) {
    throw "No full backup was found."
}

$manifest = ".\backups\checksums\$($backup.Name).sha256"

if (!(Test-Path $manifest)) {
    throw "Checksum manifest was not found: $manifest"
}

$expected = (Get-Content $manifest).Split(' ')[0]
$actual = (Get-FileHash $backup.FullName -Algorithm SHA256).Hash

if ($expected -eq $actual) {
    Write-Host "BACKUP INTEGRITY VERIFIED" -ForegroundColor Green
}
else {
    throw "BACKUP CHECKSUM MISMATCH"
}
```

### 6.5 Inspect backup recovery coordinates

The backup includes the binary-log position captured by `--source-data=2`.

Run:

```powershell
$backup = Get-ChildItem .\backups\full\full_*.sql |
    Sort-Object LastWriteTime -Descending |
    Select-Object -First 1

if ($null -eq $backup) {
    throw "No full backup was found."
}

Select-String `
    -Path $backup.FullName `
    -Pattern "CHANGE REPLICATION SOURCE TO"
```

Record the filename and position.

Example format:

```sql
-- CHANGE REPLICATION SOURCE TO
-- SOURCE_LOG_FILE='mysql-bin.000017',
-- SOURCE_LOG_POS=1234;
```

The actual values must come from your backup file.

These coordinates identify the point from which subsequent binary-log events can be replayed.

**Phase 3 full backup status:** Successfully created and restored in the recovery instance.

---

## 7. Binary-log Archival

Binary logs record database changes and are essential for PITR.

The primary is configured with:

```text
log_bin = ON
binlog_format = ROW
binlog_expire_logs_seconds = 604800
```

The retention period is seven days.
The archival script is manual; run it regularly and before source logs reach the retention limit. No scheduled archival or off-site copy is configured.

### 7.1 Rotate the current binary log

```sql
FLUSH BINARY LOGS;

SHOW BINARY LOGS;
```

The newest log is active. Do not archive it as a completed immutable log.

### 7.2 Binary-log archival script

Use the maintained [binary-log archival script](scripts/archive-binlogs.ps1) from the project directory:

Run:

```powershell
.\scripts\archive-binlogs.ps1
```

The script reads credentials from the resolved Compose configuration, rotates the active binary log, and copies each closed log from `/var/lib/mysql` into the mounted `backups\binlogs` directory. It writes each copy through a temporary file before renaming it, skips archive files that already exist, and prints SHA-256 hashes. Each run rotates the binary log, so it creates another log even when there are no new database changes.

The script copies raw binlog files; it does not require `mysqlbinlog`. Existing files are skipped by filename and are not compared to the source automatically.

### 7.3 Verify archived files

List:

```powershell
Get-ChildItem .\backups\binlogs -File |
    Sort-Object Name |
    Select-Object Name, Length, LastWriteTime
```

Calculate hashes:

```powershell
Get-ChildItem .\backups\binlogs -File |
    Get-FileHash -Algorithm SHA256 |
    Format-Table Hash, Path -AutoSize
```

Compare an archived file with its source while the source log is still present in the primary container:

```powershell
$binlogFile = Get-ChildItem .\backups\binlogs\mysql-bin.* |
    Sort-Object Name |
    Select-Object -Last 1

if ($null -eq $binlogFile) {
    throw "No archived binary logs were found."
}

$binlog = $binlogFile.Name
$sourceLine = docker compose exec -T mysql-primary sha256sum "/var/lib/mysql/$binlog"
if ($LASTEXITCODE -ne 0) {
    throw "Unable to hash the source binary log."
}

$sourceHash = ($sourceLine -split '\s+')[0]
$archiveHash = (Get-FileHash ".\backups\binlogs\$binlog" -Algorithm SHA256).Hash

if ($sourceHash -ne $archiveHash) {
    throw "Archived binary-log checksum does not match the source."
}

Write-Host "Source and archive match: $binlog"
```

The current `mysql:8.4` container does not include `mysqlbinlog`. Binlog decoding, checksum validation with `mysqlbinlog`, and PITR replay therefore require a separate compatible MySQL client environment. Do not run `mysqlbinlog` commands with `docker compose exec mysql-primary` unless that tool has been added to the image.

Do not purge source binary logs until the archive has been verified and retained safely.

**Important:** The backup directory is on the same computer as the MySQL containers. It is not protection against loss of the entire computer. A production DR strategy must include off-site copies.

---

## 8. Restore Testing

The recovery instance is:

```text
Container: mysql-recovery
Image: mysql:8.4
Host port: 3310
Server ID: 104
```

### 8.1 Check all containers

```powershell
docker compose ps
```

### 8.2 Verify recovery instance

```powershell
docker compose exec mysql-recovery `
    mysql -uroot -p -e "SELECT @@hostname, @@port, @@server_id, VERSION();"
```

Expected:

```text
@@port       3306
@@server_id  104
VERSION()    8.4.13
```

### 8.3 Select the backup

```powershell
$backup = Get-ChildItem .\backups\full\full_*.sql |
    Sort-Object LastWriteTime -Descending |
    Select-Object -First 1

if ($null -eq $backup) {
    throw "No full backup was found."
}

$backup | Select-Object Name, Length, LastWriteTime
```

Choose the latest valid backup.

### 8.4 Copy backup into the recovery instance

```powershell
docker compose cp `
    $backup.FullName `
    mysql-recovery:/tmp/restore.sql
```

Run the selection and checksum verification steps in sections 8.3 and 6.4 in the same PowerShell session before copying the backup.

Verify:

```powershell
docker compose exec mysql-recovery ls -lh /tmp/restore.sql
```

### 8.5 Restore the database

```powershell
docker compose exec -T mysql-recovery sh -c `
'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" < /tmp/restore.sql'
```

If the command fails, stop and investigate. Do not use `--force` to hide SQL errors.

### 8.6 Verify the restored databases

```powershell
docker compose exec mysql-recovery `
    mysql -uroot -p -e "SHOW DATABASES;"
```

Verify the test database:

```powershell
docker compose exec mysql-recovery `
    mysql -uroot -p dr_lab -e "SHOW TABLES;"
```

Verify sample data:

```powershell
docker compose exec mysql-recovery `
    mysql -uroot -p dr_lab -e "SELECT * FROM replication_test;"
```

**Phase 4 restore status:** Full backup restored successfully into `mysql-recovery`.

---

## 9. Point-in-Time Recovery (PITR)

### 9.1 Objective

PITR allows a database to be restored to a point between the full backup and the current time.

Example:

```text
06:13  Full backup created
06:27  New records inserted
06:28  Accidental deletion
06:30  Recovery begins
```

We want the database as it existed immediately before the accidental deletion.

### 9.2 Create a PITR test table

Connect to the primary:

```powershell
docker compose exec mysql-primary mysql -uroot -p dr_lab
```

Execute:

```sql
CREATE TABLE IF NOT EXISTS pitr_test (
    id INT PRIMARY KEY,
    description VARCHAR(100) NOT NULL,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

INSERT INTO pitr_test (id, description)
VALUES
    (1, 'Transaction A - keep'),
    (2, 'Transaction B - keep'),
    (3, 'Transaction C - will be deleted');

SELECT * FROM pitr_test ORDER BY id;

EXIT;
```

Expected: three records.

### 9.3 Archive logs containing the inserts

Rotate the binary log:

```powershell
docker compose exec mysql-primary mysql -uroot -p -e "FLUSH BINARY LOGS;"
```

Archive closed logs:

```powershell
.\scripts\archive-binlogs.ps1
```

### 9.4 Simulate accidental deletion

Connect to primary:

```powershell
docker compose exec mysql-primary mysql -uroot -p dr_lab
```

Execute:

```sql
DELETE FROM pitr_test WHERE id = 3;

SELECT * FROM pitr_test ORDER BY id;

EXIT;
```

Expected: only IDs 1 and 2 remain.

Rotate and archive again:

```powershell
docker compose exec mysql-primary mysql -uroot -p -e "FLUSH BINARY LOGS;"
```

```powershell
.\scripts\archive-binlogs.ps1
```

### 9.5 Identify the backup coordinate

Select the intended full backup:

```powershell
$backup = Get-ChildItem .\backups\full\full_*.sql |
    Sort-Object LastWriteTime -Descending |
    Select-Object -First 1

if ($null -eq $backup) {
    throw "No full backup was found."
}

Select-String `
    -Path $backup.FullName `
    -Pattern "CHANGE REPLICATION SOURCE TO"
```

Record:

- Binary-log filename
- Binary-log position

These are the starting coordinates for replay.

### 9.6 Inspect and validate PITR logs

The current MySQL container does not include `mysqlbinlog`; use a separate environment with a compatible MySQL 8.4 `mysqlbinlog` client. The archived files are raw binlogs and can be read from `backups\binlogs`.

On a Windows host where `mysqlbinlog` is installed, list the available archive files:

```powershell
$logs = Get-ChildItem .\backups\binlogs\mysql-bin.* |
    Sort-Object Name

if ($logs.Count -eq 0) {
    throw "No archived binary logs were found."
}

$logs | Select-Object Name, Length
```

Inspect decoded row events and verify binlog checksums:

```powershell
$mysqlbinlog = Get-Command mysqlbinlog -ErrorAction Stop

& $mysqlbinlog.Source --base64-output=DECODE-ROWS -vv $logs.FullName
if ($LASTEXITCODE -ne 0) {
    throw "Unable to decode archived binary logs."
}

& $mysqlbinlog.Source --verify-binlog-checksum $logs.FullName
if ($LASTEXITCODE -ne 0) {
    throw "Binary-log checksum verification failed."
}
```

Use the backup's recorded coordinates to narrow the log range when appropriate. Look for the `pitr_test` inserts and the row-delete event for ID 3. With ROW-based binary logging, a DELETE may appear as a row event rather than an ordinary SQL `DELETE` statement.

### 9.7 Replay logs up to the recovery point

**Pending verification — no replay command has been validated for this lab. Do not execute a replay until the exact starting coordinate and complete deletion transaction have been identified.**

The intended recovery procedure is:

1. Restore the full backup into an empty, isolated recovery instance.
2. Identify the starting binlog filename and position from the backup.
3. Identify the exact position of the unwanted deletion event.
4. Confirm a compatible `mysqlbinlog` client is available and determine how it will connect to the isolated recovery instance.
5. Replay the required archived logs in order, stopping before the complete unwanted transaction.
6. Verify the recovered records and document the exact command and coordinates used.

Do not use the archive script as a replay tool: it only copies closed logs. Validate the replay procedure on a disposable recovery instance before relying on it.

**PITR completion status:** Pending a compatible `mysqlbinlog` environment, exact event-position inspection, and replay verification.

---

## 10. RPO and RTO Measurement

### 10.1 RPO — Recovery Point Objective

RPO measures how much data can be lost, expressed as time.

Example:

```text
Last recoverable transaction: 06:27:30
Failure detected:             06:30:00

RPO = 2 minutes 30 seconds
```

In this lab, calculate RPO using the latest successfully recoverable transaction before the failure point.

### 10.2 RTO — Recovery Time Objective

RTO measures how long it takes to restore service.

Record:

| Activity | Start time | End time |
|---|---|---|
| Failure detection | | |
| Recovery preparation | | |
| Backup restoration | | |
| Binary-log replay | | |
| Validation | | |
| Service available | | |

Formula:

```text
RTO = Service Available Time - Failure Detection Time
```

Measure actual times during the recovery exercise rather than assuming a target.

### 10.3 Suggested measurement record

| Metric | Actual result |
|---|---|
| Full backup duration | To measure |
| Full backup size | To measure |
| Binary-log archive size | To measure |
| Restore duration | To measure |
| PITR replay duration | To measure |
| RPO | To measure |
| RTO | To measure |

---

## 11. Operational Safety Checklist

Before a backup:

- [ ] Confirm primary is healthy.
- [ ] Confirm database storage is available.
- [ ] Confirm backup account works.
- [ ] Create the full backup.
- [ ] Verify backup file is not empty.
- [ ] Verify SHA-256 checksum.
- [ ] Record binary-log coordinates.

During archival:

- [ ] Rotate the binary log.
- [ ] Identify the active log.
- [ ] Archive closed logs.
- [ ] Verify archived files.
- [ ] Preserve log ordering.
- [ ] Do not purge logs before archive verification.

During restoration:

- [ ] Confirm recovery instance is separate.
- [ ] Verify the selected backup checksum.
- [ ] Restore into the recovery instance.
- [ ] Inspect errors.
- [ ] Verify tables and data.
- [ ] Record recovery duration.

During PITR:

- [ ] Identify backup starting coordinates.
- [ ] Inspect archived transactions.
- [ ] Identify the exact unwanted transaction.
- [ ] Stop before that transaction.
- [ ] Verify expected data.
- [ ] Record actual RPO and RTO.

Never run this command during normal testing:

```powershell
docker compose down -v
```

It removes named Docker volumes and can destroy all lab database data.

---

## 12. Current Project Progress

| Phase | Activity | Status |
|---|---|---|
| 1 | Docker and MySQL deployment | Completed |
| 2 | GTID replication | Completed |
| 3 | Full logical backup | Completed |
| 3 | Backup checksum verification | Completed |
| 3 | Binary-log archival | Files created; hashes calculated |
| 4 | Separate recovery instance | Completed |
| 4 | Full backup restoration | Completed |
| 4 | PITR test transactions | Created; log inspection pending |
| 4 | PITR replay | Pending compatible client and replay verification |
| 4 | RPO/RTO measurement | Pending |

---

## 13. Future Improvements

After the basic PITR exercise passes, consider extending the lab with:

1. Automated full backups using Windows Task Scheduler.
2. Continuous binary-log archival.
3. Off-site backup storage.
4. Backup retention policies.
5. Scheduled restore testing.
6. Prometheus and Grafana monitoring.
7. Automated failover testing.
8. Physical backups using Percona XtraBackup where appropriate.
9. MySQL Router and application reconnection tests.
10. Disaster recovery documentation and recovery drills.

### 13.1 Final architecture goal

```text
MySQL Primary
     |
     +----> MySQL Replica
     |
     +----> MySQL DR
     |
     +----> Full Backup
     |
     +----> Binary Log Archive
                    |
                    v
             Backup Repository
                    |
                    v
             Recovery Instance
                    |
                    v
             Verified PITR
```

**Final objective:** Demonstrate that a database can be recovered from a full backup, replayed to a selected point in time, validated, and measured against defined RPO/RTO targets.

**Lab note:** This is a learning environment. A production deployment also needs off-site backups, access controls, encryption, monitoring, tested failover procedures and independent backup verification.
