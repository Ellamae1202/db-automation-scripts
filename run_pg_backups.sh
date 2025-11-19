#!/bin/bash

set -e
set -o pipefail

# ============================================
# CONFIGURATION VARIABLES
# ============================================
HOSTNAME=$(hostname)
BACKUP_DIR="/home/$HOSTNAME/Laboratory Exercises/Lab8"
LOG_FILE="/var/log/pg_backup.log"
DATABASE_NAME="production_db"
PGUSER="postgres"
RETENTION_DAYS=7
EMAIL_TO="venturaellamae8@gmail.com"
RCLONE_REMOTE="gdrive_backups:"
BACKUP_FAILED=0

# Timestamp for filenames
TIMESTAMP=$(date +%Y-%m-%d-%H%M%S)
DATE_ONLY=$(date +%Y-%m-%d)

# Backup filenames
LOGICAL_BACKUP="production_db_${TIMESTAMP}.dump"
PHYSICAL_BACKUP="pg_base_backup_${TIMESTAMP}.tar.gz"

# ============================================
# LOGGING FUNCTION
# ============================================
log_message() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

# ============================================
# EMAIL NOTIFICATION FUNCTION
# ============================================
send_email() {
    local subject="$1"
    local body="$2"
    echo "$body" | mail -s "$subject" "$EMAIL_TO"
}

# ============================================
# START BACKUP PROCESS
# ============================================
{
    log_message "=========================================="
    log_message "Starting PostgreSQL Backup Process"
    log_message "=========================================="

    # Ensure backup directory exists
    mkdir -p "$BACKUP_DIR"
    cd "$BACKUP_DIR"

    # ============================================
    # TASK 1: FULL LOGICAL BACKUP
    # ============================================
    log_message "Task 1: Starting full logical backup of $DATABASE_NAME"
    
    if sudo -u "$PGUSER" pg_dump -Fc "$DATABASE_NAME" -f "$BACKUP_DIR/$LOGICAL_BACKUP"; then
        log_message "SUCCESS: Logical backup completed - $LOGICAL_BACKUP"
    else
        log_message "ERROR: Logical backup failed for $DATABASE_NAME"
        BACKUP_FAILED=1
    fi

    # ============================================
    # TASK 2: PHYSICAL BASE BACKUP
    # ============================================
    if [ $BACKUP_FAILED -eq 0 ]; then
        log_message "Task 2: Starting physical base backup"
        
        if sudo -u "$PGUSER" pg_basebackup -D - -Ft -Z 9 > "$BACKUP_DIR/$PHYSICAL_BACKUP"; then
            log_message "SUCCESS: Physical backup completed - $PHYSICAL_BACKUP"
        else
            log_message "ERROR: Physical base backup failed"
            BACKUP_FAILED=1
        fi
    else
        log_message "SKIPPED: Physical backup (logical backup failed)"
    fi

    # ============================================
    # ERROR HANDLING AND NOTIFICATION
    # ============================================
    if [ $BACKUP_FAILED -eq 1 ]; then
        log_message "BACKUP FAILED: Sending failure notification"
        
        FAILED_TASK=""
        if [ ! -f "$BACKUP_DIR/$LOGICAL_BACKUP" ]; then
            FAILED_TASK="Logical backup (pg_dump)"
        elif [ ! -f "$BACKUP_DIR/$PHYSICAL_BACKUP" ]; then
            FAILED_TASK="Physical backup (pg_basebackup)"
        fi
        
        EMAIL_BODY="PostgreSQL Backup Failed

Failed Task: $FAILED_TASK
Date: $(date)
Server: $HOSTNAME

Last 15 lines from log:
==========================================
$(tail -n 15 "$LOG_FILE")
==========================================

Please investigate immediately."

        send_email "FAILURE: PostgreSQL Backup Task" "$EMAIL_BODY"
        log_message "Failure email sent. Exiting without upload."
        exit 1
    fi

    # ============================================
    # CLOUD UPLOAD (GOOGLE DRIVE)
    # ============================================
    log_message "Starting upload to Google Drive"
    
    UPLOAD_FAILED=0
    if ! rclone copy "$BACKUP_DIR/$LOGICAL_BACKUP" "$RCLONE_REMOTE" --log-level INFO; then
        log_message "ERROR: Failed to upload $LOGICAL_BACKUP"
        UPLOAD_FAILED=1
    fi
    
    if ! rclone copy "$BACKUP_DIR/$PHYSICAL_BACKUP" "$RCLONE_REMOTE" --log-level INFO; then
        log_message "ERROR: Failed to upload $PHYSICAL_BACKUP"
        UPLOAD_FAILED=1
    fi

    if [ $UPLOAD_FAILED -eq 1 ]; then
        log_message "UPLOAD FAILED: Sending failure notification"
        
        EMAIL_BODY="PostgreSQL Backup Upload Failed

Backups were created locally but failed to upload to Google Drive.
Date: $(date)
Server: $HOSTNAME

Local backup files:
- $LOGICAL_BACKUP
- $PHYSICAL_BACKUP

Check rclone logs and verify Google Drive connectivity."

        send_email "FAILURE: PostgreSQL Backup Upload" "$EMAIL_BODY"
        exit 1
    fi

    log_message "SUCCESS: All backups uploaded to Google Drive"

    # ============================================
    # SUCCESS NOTIFICATION
    # ============================================
    EMAIL_BODY="PostgreSQL Backup Successful

Successfully created and uploaded:
- $LOGICAL_BACKUP
- $PHYSICAL_BACKUP

Date: $(date)
Server: $HOSTNAME
Backup Directory: $BACKUP_DIR
Remote: $RCLONE_REMOTE

All backups completed successfully."

    send_email "SUCCESS: PostgreSQL Backup and Upload" "$EMAIL_BODY"
    log_message "Success email sent"

    # ============================================
    # LOCAL CLEANUP
    # ============================================
    log_message "Starting cleanup of old backups (older than $RETENTION_DAYS days)"
    
    DELETED_COUNT=$(find "$BACKUP_DIR" -name "*.dump" -o -name "*.tar.gz" -type f -mtime +$RETENTION_DAYS | wc -l)
    find "$BACKUP_DIR" -name "*.dump" -o -name "*.tar.gz" -type f -mtime +$RETENTION_DAYS -delete
    
    log_message "Cleanup completed: Deleted $DELETED_COUNT old backup files"
    log_message "=========================================="
    log_message "Backup process completed successfully"
    log_message "=========================================="

} 2>&1 | tee -a "$LOG_FILE"
