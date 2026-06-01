#!/bin/bash

# ============================================
# Smart Incremental Backup System
# ============================================
# A flexible backup utility that creates compressed archives
# of specified directories, tracks changes via metadata fingerprints,
# performs automatic cleanup of old backups, and verifies integrity.
#
# Designed for cron/automated usage but supports interactive modes
# for status checks, integrity verification, and manual control.
# ============================================

set -o pipefail

# ============================================
# Configuration
# ============================================
BACKUP_ROOT="/path/to/your/backups"     # Root directory for all backups
KEEP_DAYS=14                            # Retention period in days
LOG_FILE="$BACKUP_ROOT/backup.log"      # Log file location

# Backup targets: "NAME"="/path/to/source"
# Keys are friendly names, values are absolute or relative paths
declare -A BACKUP_TARGETS=(
    ["Documents"]="$HOME/Documents"
    ["Configs"]="$HOME/.config"
    ["Projects"]="/data/projects"
)

# Color codes (for interactive terminal output only)
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# ============================================
# Logging Functions
# ============================================
log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "$LOG_FILE"
}

log_error() {
    log "ERROR: $1"
    echo -e "${RED}❌ $1${NC}"
}

log_info() {
    log "INFO: $1"
    echo -e "${GREEN}✅ $1${NC}"
}

log_warn() {
    log "WARN: $1"
    echo -e "${YELLOW}⚠️  $1${NC}"
}

log_status() {
    log "$1"
    echo -e "${BLUE}📊 $1${NC}"
}

# ============================================
# Core Backup Functions
# ============================================

# Generate a metadata fingerprint of a directory
# Uses file paths, sizes, and modification times to detect changes
# Much faster than hashing all file contents for large directories
get_dir_fingerprint() {
    local dir="$1"
    
    if [ ! -d "$dir" ]; then
        echo "none"
        return
    fi
    
    # Collect file metadata: path|size|modification_time
    # Sort ensures consistent ordering regardless of filesystem order
    find "$dir" -type f -printf "%p|%s|%T@\n" 2>/dev/null | \
        sort | \
        md5sum | \
        cut -d' ' -f1
}

# Determine if a backup is needed by comparing fingerprints
# Returns true (0) if changes detected or no previous backup exists
has_changes() {
    local name="$1"
    local source_path="$2"
    local backup_dir="$BACKUP_ROOT/$name"
    local fingerprint_file="$backup_dir/.fingerprint"
    
    local current_fingerprint=$(get_dir_fingerprint "$source_path")
    
    if [ -f "$fingerprint_file" ]; then
        local last_fingerprint=$(cat "$fingerprint_file")
        [ "$current_fingerprint" != "$last_fingerprint" ]
    else
        return 0  # First backup always runs
    fi
}

# Remove backups older than KEEP_DAYS
cleanup_old_backups() {
    local backup_dir="$1"
    local name="$2"
    local deleted_count=0
    
    # Find archives older than retention period
    local old_archives=$(find "$backup_dir" -maxdepth 1 -name "*.tar.gz" -type f -mtime +$KEEP_DAYS 2>/dev/null)
    
    if [ -n "$old_archives" ]; then
        while IFS= read -r archive; do
            [ -z "$archive" ] && continue
            
            # Remove both archive and its checksum file
            local md5_file="${archive%.tar.gz}.md5"
            rm -f "$archive" "$md5_file" 2>/dev/null
            
            if [ $? -eq 0 ]; then
                deleted_count=$((deleted_count + 1))
            else
                log_warn "$name: Failed to remove $(basename "$archive")"
            fi
        done <<< "$old_archives"
        
        if [ $deleted_count -gt 0 ]; then
            log "🗑️  $name: Removed $deleted_count old backup(s)"
            echo -e "  ${YELLOW}🗑️  Cleaned up $deleted_count old backup(s)${NC}"
        fi
    fi
}

# Create a backup for a single target
# Steps: check for changes → create archive → save checksum → update symlinks
backup_target() {
    local name="$1"
    local source_path="$2"
    
    # Resolve relative paths to absolute
    source_path=$(realpath -s "$source_path" 2>/dev/null || echo "$source_path")
    
    local backup_dir="$BACKUP_ROOT/$name"
    local timestamp=$(date +%Y-%m-%d_%H-%M-%S)
    local archive="$backup_dir/${timestamp}.tar.gz"
    local md5_file="$backup_dir/${timestamp}.md5"
    local latest_link="$backup_dir/latest.tar.gz"
    local fingerprint_file="$backup_dir/.fingerprint"
    
    # Create backup directory
    mkdir -p "$backup_dir" || {
        log_error "$name: Cannot create directory $backup_dir"
        return 1
    }
    
    # Verify source exists
    if [ ! -e "$source_path" ]; then
        log_warn "$name: Source path not found: $source_path"
        return 1
    fi
    
    # Skip if no changes detected
    if ! has_changes "$name" "$source_path"; then
        log_status "$name: No changes detected, skipping"
        return 0
    fi
    
    log_info "$name: Changes detected, creating backup..."
    
    # Get source size before archiving
    local source_size=$(du -sb "$source_path" 2>/dev/null | cut -f1)
    
    # Create compressed archive (preserving directory structure)
    # Use absolute source path to avoid issues with relative paths
    if ! tar -czf "$archive" -C "$(dirname "$source_path")" "$(basename "$source_path")" 2>/dev/null; then
        log_error "$name: Failed to create archive"
        rm -f "$archive"
        return 1
    fi
    
    # Verify archive was created successfully
    if [ ! -f "$archive" ] || [ ! -s "$archive" ]; then
        log_error "$name: Archive is missing or empty"
        rm -f "$archive"
        return 1
    fi
    
    # Generate and save MD5 checksum
    md5sum "$archive" | cut -d' ' -f1 > "$md5_file"
    
    # Save fingerprint for future change detection
    get_dir_fingerprint "$source_path" > "$fingerprint_file"
    
    # Update symlinks to point to latest backup
    ln -snf "$(basename "$archive")" "$latest_link"
    ln -snf "$(basename "$md5_file")" "$backup_dir/latest.md5"
    
    # Save source path reference for status display
    echo "$source_path" > "$backup_dir/.source_path"
    
    # Calculate archive size for reporting
    local archive_size=$(du -h "$archive" | cut -f1)
    local source_size_hr=$(numfmt --to=iec "$source_size" 2>/dev/null || echo "$source_size bytes")
    
    log_info "$name: Created archive $archive_size (source: $source_size_hr)"
    
    # Remove expired backups
    cleanup_old_backups "$backup_dir" "$name"
    
    return 0
}

# ============================================
# Verification & Status Functions
# ============================================

# Verify integrity of all backup archives using their MD5 checksums
verify_backups() {
    local has_errors=0
    local total_archives=0
    local ok_archives=0
    
    echo -e "\n${BLUE}🔍 Verifying backup integrity...${NC}"
    log "Starting integrity verification"
    
    for backup_dir in "$BACKUP_ROOT"/*/; do
        [ ! -d "$backup_dir" ] && continue
        
        local name=$(basename "$backup_dir")
        local target_ok=0
        local target_total=0
        
        echo -e "\n${YELLOW}📁 $name:${NC}"
        
        # Verify each archive in the backup directory
        while IFS= read -r archive; do
            [ -z "$archive" ] && continue
            
            target_total=$((target_total + 1))
            total_archives=$((total_archives + 1))
            
            local archive_name=$(basename "$archive")
            local md5_file="${archive%.tar.gz}.md5"
            
            if [ ! -f "$md5_file" ]; then
                echo -e "  ${RED}❌ $archive_name - Missing checksum file${NC}"
                log_error "$name: $archive_name - Missing MD5 file"
                has_errors=1
                continue
            fi
            
            local expected_hash=$(cat "$md5_file")
            local actual_hash=$(md5sum "$archive" | cut -d' ' -f1)
            
            if [ "$expected_hash" = "$actual_hash" ]; then
                echo -e "  ${GREEN}✅ $archive_name - Valid${NC}"
                target_ok=$((target_ok + 1))
                ok_archives=$((ok_archives + 1))
            else
                echo -e "  ${RED}❌ $archive_name - CORRUPTED!${NC}"
                echo -e "     Expected: $expected_hash"
                echo -e "     Got:      $actual_hash"
                log_error "$name: $archive_name - Hash mismatch (corrupted)"
                has_errors=1
            fi
        done < <(find "$backup_dir" -maxdepth 1 -name "*.tar.gz" -type f 2>/dev/null | sort)
        
        if [ $target_total -gt 0 ]; then
            echo -e "  ${BLUE}📊 Result: $target_ok/$target_total valid${NC}"
        else
            echo -e "  ${BLUE}📭 No archives found${NC}"
        fi
    done
    
    echo ""
    
    if [ $has_errors -eq 0 ]; then
        echo -e "${GREEN}🎉 All backups are valid! ($ok_archives/$total_archives)${NC}"
        log "Verification passed: $ok_archives/$total_archives valid"
    else
        echo -e "${RED}⚠️  Integrity issues detected! ($ok_archives/$total_archives)${NC}"
        log "Verification failed: $ok_archives/$total_archives valid"
    fi
    
    return $has_errors
}

# Display current backup status for all targets
show_status() {
    local total_size=0
    
    echo -e "\n${BLUE}📊 Backup Status:${NC}"
    log "Status requested"
    
    for backup_dir in "$BACKUP_ROOT"/*/; do
        [ ! -d "$backup_dir" ] && continue
        
        local name=$(basename "$backup_dir")
        local target_size=$(du -sb "$backup_dir" 2>/dev/null | cut -f1)
        total_size=$((total_size + target_size))
        
        echo -e "\n  ${YELLOW}📦 $name:${NC}"
        
        # Read saved source path
        local source_path_file="$backup_dir/.source_path"
        local source_path=""
        [ -f "$source_path_file" ] && source_path=$(cat "$source_path_file")
        
        # Check latest backup status
        local latest_link="$backup_dir/latest.tar.gz"
        if [ -L "$latest_link" ] && [ -f "$latest_link" ]; then
            local latest_name=$(basename "$(readlink "$latest_link")")
            local latest_date=$(stat -c %y "$latest_link" 2>/dev/null | cut -d. -f1)
            local size_hr=$(du -sh "$backup_dir" 2>/dev/null | cut -f1)
            
            echo -e "    📅 Latest: $latest_name"
            echo -e "    🕐 Date: $latest_date"
            echo -e "    💾 Size: $size_hr"
            
            # Show synchronization status if source exists
            if [ -n "$source_path" ] && [ -e "$source_path" ]; then
                local fingerprint_file="$backup_dir/.fingerprint"
                if [ -f "$fingerprint_file" ]; then
                    local current_fingerprint=$(get_dir_fingerprint "$source_path")
                    local saved_fingerprint=$(cat "$fingerprint_file")
                    
                    if [ "$current_fingerprint" = "$saved_fingerprint" ]; then
                        echo -e "    ${GREEN}✅ In sync${NC}"
                    else
                        echo -e "    ${YELLOW}⚠️  Changes pending (backup needed)${NC}"
                    fi
                fi
            elif [ -n "$source_path" ]; then
                echo -e "    ${RED}❌ Source directory missing${NC}"
            fi
        else
            echo -e "    ${BLUE}📭 No backups yet${NC}"
        fi
        
        # Count total archives
        local archive_count=$(find "$backup_dir" -maxdepth 1 -name "*.tar.gz" 2>/dev/null | wc -l)
        echo -e "    📑 Total archives: $archive_count"
    done
    
    local total_size_hr=$(numfmt --to=iec "$total_size" 2>/dev/null || echo "$total_size bytes")
    echo -e "\n${BLUE}💾 Total backup size: $total_size_hr${NC}"
    
    log "Status: Total size $total_size_hr"
}

# ============================================
# Main Entry Point
# ============================================
main() {
    # Ensure backup root directory exists
    mkdir -p "$BACKUP_ROOT" || {
        echo "Error: Cannot create $BACKUP_ROOT" >&2
        exit 1
    }
    
    # Parse command-line arguments
    case "$1" in
        --verify|-v)
            verify_backups
            exit $?
            ;;
        --status|-s)
            show_status
            exit 0
            ;;
        --help|-h)
            cat << 'EOF'
Usage: backup.sh [OPTION]

A smart incremental backup system with change detection and integrity verification.

Options:
  --verify, -v   Verify integrity of all backup archives
  --status, -s   Show backup status and sync information
  --help, -h     Display this help message

Without arguments: Run automatic backup (silent mode, suitable for cron)

Configuration:
  Edit BACKUP_ROOT, KEEP_DAYS, and BACKUP_TARGETS at the top of the script.

Examples:
  backup.sh              # Run all backups
  backup.sh --status     # Check backup status
  backup.sh --verify     # Verify backup integrity
  0 2 * * * /path/to/backup.sh  # Cron: daily at 2 AM
EOF
            exit 0
            ;;
        *)
            # Automatic mode (for cron/systemd timers)
            log "🚀 Starting automatic backup"
            
            local success_count=0
            local total_count=${#BACKUP_TARGETS[@]}
            
            # Process all configured backup targets
            for target_name in "${!BACKUP_TARGETS[@]}"; do
                if backup_target "$target_name" "${BACKUP_TARGETS[$target_name]}"; then
                    success_count=$((success_count + 1))
                fi
            done
            
            log "✅ Backup complete: $success_count/$total_count targets processed"
            ;;
    esac
}

# ============================================
# Execute
# ============================================
main "$@"