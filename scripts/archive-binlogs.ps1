
$ErrorActionPreference = "Stop"

Write-Host "====================================="
Write-Host " MYSQL BINARY LOG ARCHIVAL"
Write-Host "====================================="

$composeConfigJson = docker compose config --format json
if ($LASTEXITCODE -ne 0) {
    throw "Unable to read Docker Compose configuration."
}

$composeConfig = $composeConfigJson | ConvertFrom-Json
$backupUser = $composeConfig.services.'mysql-primary'.environment.BACKUP_USER
$backupPassword = $composeConfig.services.'mysql-primary'.environment.BACKUP_PASSWORD

if ([string]::IsNullOrWhiteSpace($backupUser) -or
    [string]::IsNullOrWhiteSpace($backupPassword)) {
    throw "BACKUP_USER and BACKUP_PASSWORD must be set in the Compose environment."
}

$previousBackupUser = $env:BACKUP_USER
$previousBackupPassword = $env:BACKUP_PASSWORD
$env:BACKUP_USER = $backupUser
$env:BACKUP_PASSWORD = $backupPassword

try {
    # Rotate the current binary log and list available files.
    $shellCommand = 'mysql -N -h127.0.0.1 -u"$BACKUP_USER" -p"$BACKUP_PASSWORD" -e "FLUSH BINARY LOGS; SHOW BINARY LOGS;"'
    $encodedCommand = [Convert]::ToBase64String(
        [Text.Encoding]::UTF8.GetBytes($shellCommand)
    )
    $command = "printf %s $encodedCommand | base64 -d | sh"

    $output = docker compose exec -T -e BACKUP_USER -e BACKUP_PASSWORD mysql-primary sh -c $command

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to rotate or inspect binary logs."
    }

    $files = @(
        $output |
        ForEach-Object {
            $columns = $_ -split "`t"
            if ($columns.Count -ge 2 -and $columns[0] -match '^mysql-bin\.\d+$') {
                $columns[0].Trim()
            }
        }
    )

    if ($files.Count -lt 2) {
        throw "Not enough binary logs to identify closed logs."
    }

    # The newest file is the active binary log.
    $activeFile = $files[-1]
    $closedFiles = $files | Select-Object -SkipLast 1

    Write-Host "Current active log: $activeFile"
    Write-Host "Closed logs to archive: $($closedFiles.Count)"

    foreach ($binlog in $closedFiles) {

        $hostFile = Join-Path ".\backups\binlogs" $binlog

        if (Test-Path $hostFile) {
            Write-Host "Already archived: $binlog"
            continue
        }

        Write-Host "Archiving: $binlog"

        $shellCommand = 'tmp="/backups/binlogs/' + $binlog + '.tmp.$$"; ' +
            'trap ''rm -f -- "$tmp"'' EXIT; ' +
            'cp -- "/var/lib/mysql/' + $binlog + '" "$tmp" && ' +
            'mv -- "$tmp" "/backups/binlogs/' + $binlog + '"'
        $encodedCommand = [Convert]::ToBase64String(
            [Text.Encoding]::UTF8.GetBytes($shellCommand)
        )
        $command = "printf %s $encodedCommand | base64 -d | sh"

        docker compose exec -T mysql-primary sh -c $command

        if ($LASTEXITCODE -ne 0) {
            throw "Failed to archive $binlog"
        }
    }

    Write-Host ""
    Write-Host "ARCHIVAL COMPLETED"

    Get-ChildItem ".\backups\binlogs" -File |
        Get-FileHash -Algorithm SHA256 |
        Format-Table Hash, Path -AutoSize
}
finally {
    if ($null -eq $previousBackupUser) {
        Remove-Item Env:\BACKUP_USER -ErrorAction SilentlyContinue
    }
    else {
        $env:BACKUP_USER = $previousBackupUser
    }

    if ($null -eq $previousBackupPassword) {
        Remove-Item Env:\BACKUP_PASSWORD -ErrorAction SilentlyContinue
    }
    else {
        $env:BACKUP_PASSWORD = $previousBackupPassword
    }
}
