
$ErrorActionPreference = "Stop"

Write-Host "====================================="
Write-Host " MYSQL FULL BACKUP"
Write-Host "====================================="

$stamp = Get-Date -Format "yyyyMMdd_HHmmss"

$backupName = "full_$stamp.sql"
$containerPath = "/backups/full/$backupName"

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

$hostDirectory = (Resolve-Path ".\backups\full").Path
$hostFile = Join-Path $hostDirectory $backupName

$shellCommand = 'mysqldump ' +
    '-h127.0.0.1 -P3306 ' +
    '-u"$BACKUP_USER" -p"$BACKUP_PASSWORD" ' +
    '--all-databases ' +
    '--single-transaction ' +
    '--source-data=2 ' +
    '--set-gtid-purged=OFF ' +
    '--routines --events --triggers ' +
    '--hex-blob ' +
    '--no-tablespaces ' +
    '> "' + $containerPath + '"'

$encodedCommand = [Convert]::ToBase64String(
    [Text.Encoding]::UTF8.GetBytes($shellCommand)
)
$command = "printf %s $encodedCommand | base64 -d | sh"

Write-Host "Starting backup: $backupName"

$previousBackupUser = $env:BACKUP_USER
$previousBackupPassword = $env:BACKUP_PASSWORD
$env:BACKUP_USER = $backupUser
$env:BACKUP_PASSWORD = $backupPassword

try {
    docker compose exec -T -e BACKUP_USER -e BACKUP_PASSWORD mysql-primary sh -c $command
    $dockerExitCode = $LASTEXITCODE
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

if ($dockerExitCode -ne 0) {
    throw "MySQL backup failed. Check the container logs."
}

if (!(Test-Path $hostFile)) {
    throw "Backup file was not created: $hostFile"
}

$file = Get-Item $hostFile

if ($file.Length -eq 0) {
    throw "Backup file is empty."
}

$hash = Get-FileHash $hostFile -Algorithm SHA256

$manifestPath = Join-Path `
    ".\backups\checksums" `
    "$backupName.sha256"

"$($hash.Hash)  $backupName" |
    Set-Content -Path $manifestPath -Encoding ASCII

Write-Host ""
Write-Host "BACKUP COMPLETED"
Write-Host "File: $hostFile"
Write-Host "Size: $([math]::Round($file.Length / 1MB, 2)) MB"
Write-Host "SHA256: $($hash.Hash)"
Write-Host "Manifest: $manifestPath"
