#!/bin/bash

# ============================================
# Smart Incremental Backup System
# ============================================
# A flexible backup utility that creates compressed archives
# of specified directories, tracks changes via metadata fingerprints,
# performs automatic cleanup of old backups (by count, not age),
# and verifies integrity with interactive repair options.
#
# Designed for cron/automated usage but supports interactive modes
# for status checks, integrity verification, and manual cleanup.
# ============================================

set -o pipefail

# ============================================
# Configuration
# ============================================
BACKUP_ROOT="/path/to/your/backups"     # Root directory for all backups
MAX_BACKUPS=5                           # Maximum number of backups per target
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

# Remove old backups exceeding MAX_BACKUPS limit
# Archives are sorted by name (timestamp format ensures chronological order)
# Oldest archives are removed first to maintain the limit
cleanup_old_backups() {
    local backup_dir="$1"
    local name="$2"
    local max_backups="$3"
    local deleted_count=0
    
    # Collect all archives sorted by name (timestamp-based naming)
    local archives=($(find "$backup_dir" -maxdepth 1 -name "*.tar.gz" -type f 2>/dev/null | sort))
    local total_archives=${#archives[@]}
    
    # Remove oldest archives if limit exceeded
    if [ $total_archives -gt $max_backups ]; then
        local to_delete=$((total_archives - max_backups))
        
        # Delete the first N archives (oldest due to sort order)
        for ((i=0; i<to_delete; i++)); do
            local archive="${archives[$i]}"
            
            # Remove both archive and its checksum file
            local md5_file="${archive%.tar.gz}.md5"
            rm -f "$archive" "$md5_file" 2>/dev/null
            
            if [ $? -eq 0 ]; then
                deleted_count=$((deleted_count + 1))
                log "🗑️  $name: Removed old archive $(basename "$archive")"
            else
                log_warn "$name: Failed to remove $(basename "$archive")"
            fi
        done
        
        if [ $deleted_count -gt 0 ]; then
            echo -e "  ${YELLOW}🗑️  Cleaned up $deleted_count old backup(s) (keeping $MAX_BACKUPS)${NC}"
            log "🗑️  $name: Removed $deleted_count old backup(s), retained $MAX_BACKUPS"
        fi
    fi
}

# Create a backup for a single target
# Steps: check for changes → create archive → save checksum → update symlinks → cleanup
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
    
    # Remove backups exceeding the limit
    cleanup_old_backups "$backup_dir" "$name" "$MAX_BACKUPS"
    
    return 0
}

# ============================================
# Interactive Cleanup Functions
# ============================================

# Interactive menu for handling problematic and excess backup files
# Allows users to selectively remove corrupted or excessive archives
interactive_cleanup() {
    local problem_files=("$@")
    
    if [ ${#problem_files[@]} -eq 0 ]; then
        return 1
    fi
    
    echo -e "\n${YELLOW}🔧 Found ${#problem_files[@]} problematic file(s)${NC}"
    echo -e "${YELLOW}What would you like to do?${NC}"
    echo "  1) Remove all problematic files"
    echo "  2) Select files to remove"
    echo "  3) Skip (do nothing)"
    echo "  4) Remove ALL old backups (keep only latest $MAX_BACKUPS for each target)"
    read -p "Choose an action [1-4]: " action
    
    case $action in
        1)
            # Remove all identified problematic files
            local deleted=0
            for file in "${problem_files[@]}"; do
                echo -e "  ${RED}Removing: $(basename "$file")${NC}"
                rm -f "$file" "${file%.tar.gz}.md5" 2>/dev/null
                if [ $? -eq 0 ]; then
                    deleted=$((deleted + 1))
                    log "🗑️  Removed problematic file: $file"
                fi
            done
            echo -e "${GREEN}✅ Removed $deleted file(s)${NC}"
            log "Removed $deleted problematic file(s)"
            ;;
        2)
            # Selective removal - user picks specific files
            echo -e "\n${YELLOW}Select files to remove (enter numbers separated by spaces):${NC}"
            local i=1
            for file in "${problem_files[@]}"; do
                local size=$(du -h "$file" 2>/dev/null | cut -f1)
                echo "  $i) $(basename "$file") ($size)"
                i=$((i + 1))
            done
            read -p "Numbers to remove: " numbers
            
            local deleted=0
            for num in $numbers; do
                if [ "$num" -ge 1 ] && [ "$num" -le ${#problem_files[@]} ]; then
                    local idx=$((num - 1))
                    local file="${problem_files[$idx]}"
                    echo -e "  ${RED}Removing: $(basename "$file")${NC}"
                    rm -f "$file" "${file%.tar.gz}.md5" 2>/dev/null
                    if [ $? -eq 0 ]; then
                        deleted=$((deleted + 1))
                        log "🗑️  Selectively removed: $file"
                    fi
                fi
            done
            echo -e "${GREEN}✅ Selectively removed $deleted file(s)${NC}"
            ;;
        3)
            echo -e "${BLUE}ℹ️  Skipping cleanup${NC}"
            ;;
        4)
            # Force cleanup of all targets to MAX_BACKUPS limit
            echo -e "\n${YELLOW}🗑️  Cleaning all old backups (keeping latest $MAX_BACKUPS per target)...${NC}"
            for backup_dir in "$BACKUP_ROOT"/*/; do
                [ ! -d "$backup_dir" ] && continue
                local target_name=$(basename "$backup_dir")
                cleanup_old_backups "$backup_dir" "$target_name" "$MAX_BACKUPS"
            done
            echo -e "${GREEN}✅ Cleanup complete${NC}"
            log "Performed full cleanup of old backups"
            ;;
        *)
            echo -e "${RED}Invalid choice, skipping${NC}"
            ;;
    esac
}

# ============================================
# Verification & Status Functions
# ============================================

# Verify integrity of all backup archives using their MD5 checksums
# Also detects backups exceeding the MAX_BACKUPS limit
# Offers interactive cleanup for corrupted or excessive archives
verify_backups() {
    local has_errors=0
    local total_archives=0
    local ok_archives=0
    local problem_files=()
    local excess_files=()
    
    echo -e "\n${BLUE}🔍 Verifying backup integrity...${NC}"
    log "Starting integrity verification"
    
    for backup_dir in "$BACKUP_ROOT"/*/; do
        [ ! -d "$backup_dir" ] && continue
        
        local name=$(basename "$backup_dir")
        local target_ok=0
        local target_total=0
        local target_problems=()
        local target_excess=()
        
        echo -e "\n${YELLOW}📁 $name:${NC}"
        
        # Collect all archives sorted by name
        local archives=($(find "$backup_dir" -maxdepth 1 -name "*.tar.gz" -type f 2>/dev/null | sort))
        
        # Check if backup count exceeds the limit
        if [ ${#archives[@]} -gt $MAX_BACKUPS ]; then
            local excess_count=$((${#archives[@]} - $MAX_BACKUPS))
            echo -e "  ${YELLOW}⚠️  Backup limit exceeded: ${#archives[@]}/$MAX_BACKUPS (+$excess_count)${NC}"
            
            # Mark oldest archives as excessive
            for ((i=0; i<excess_count; i++)); do
                excess_files+=("${archives[$i]}")
                target_excess+=("${archives[$i]}")
                echo -e "  ${YELLOW}📌 Excess: $(basename "${archives[$i]}")${NC}"
            done
        fi
        
        # Verify integrity of each archive
        for archive in "${archives[@]}"; do
            [ -z "$archive" ] && continue
            
            target_total=$((target_total + 1))
            total_archives=$((total_archives + 1))
            
            local archive_name=$(basename "$archive")
            local md5_file="${archive%.tar.gz}.md5"
            
            if [ ! -f "$md5_file" ]; then
                echo -e "  ${RED}❌ $archive_name - Missing checksum file${NC}"
                log_error "$name: $archive_name - Missing MD5 file"
                has_errors=1
                problem_files+=("$archive")
                target_problems+=("$archive")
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
                problem_files+=("$archive")
                target_problems+=("$archive")
            fi
        done
        
        if [ $target_total -gt 0 ]; then
            local status_icon="✅"
            [ ${#target_problems[@]} -gt 0 ] && status_icon="⚠️"
            echo -e "  ${BLUE}📊 Result: $target_ok/$target_total valid $status_icon${NC}"
        else
            echo -e "  ${BLUE}📭 No archives found${NC}"
        fi
    done
    
    echo ""
    
    # Merge problematic and excess files for cleanup
    local all_cleanup_files=()
    all_cleanup_files=("${problem_files[@]}" "${excess_files[@]}")
    
    # Remove duplicates from the combined list
    local unique_files=()
    declare -A seen
    for file in "${all_cleanup_files[@]}"; do
        if [ ! "${seen[$file]}" ]; then
            unique_files+=("$file")
            seen[$file]=1
        fi
    done
    
    # Display summary and offer cleanup if issues found
    if [ $has_errors -eq 0 ] && [ ${#excess_files[@]} -eq 0 ]; then
        echo -e "${GREEN}🎉 All backups are valid and within limits! ($ok_archives/$total_archives)${NC}"
        log "Verification passed: $ok_archives/$total_archives valid"
    else
        if [ $has_errors -ne 0 ]; then
            echo -e "${RED}⚠️  Corrupted backups detected!${NC}"
        fi
        if [ ${#excess_files[@]} -gt 0 ]; then
            echo -e "${YELLOW}📌 Backups exceeding limit ($MAX_BACKUPS) found!${NC}"
        fi
        
        # Offer interactive cleanup for identified issues
        if [ ${#unique_files[@]} -gt 0 ]; then
            echo -e "\n${YELLOW}💡 Cleanup is recommended for problematic and excess files${NC}"
            interactive_cleanup "${unique_files[@]}"
        fi
    fi
    
    return $has_errors
}

# Display current backup status for all targets
# Shows latest backup info, sync status, archive counts, and limit compliance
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
        
        # Count total archives and check limit compliance
        local archive_count=$(find "$backup_dir" -maxdepth 1 -name "*.tar.gz" 2>/dev/null | wc -l)
        local limit_status=""
        if [ $archive_count -gt $MAX_BACKUPS ]; then
            limit_status=" ${YELLOW}⚠️ EXCEEDS LIMIT!${NC}"
        fi
        echo -e "    📑 Total archives: $archive_count (max: $MAX_BACKUPS)$limit_status"
        
        # Show date range of available backups
        if [ $archive_count -gt 0 ]; then
            local oldest=$(find "$backup_dir" -maxdepth 1 -name "*.tar.gz" -type f 2>/dev/null | sort | head -n1)
            local newest=$(find "$backup_dir" -maxdepth 1 -name "*.tar.gz" -type f 2>/dev/null | sort | tail -n1)
            
            if [ -n "$oldest" ] && [ -n "$newest" ]; then
                echo -e "    📆 Range: $(basename "$oldest" .tar.gz) — $(basename "$newest" .tar.gz)"
            fi
        fi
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
        --cleanup|-c)
            # Force cleanup of all targets to MAX_BACKUPS limit
            echo -e "${BLUE}🗑️  Forcing cleanup of old backups...${NC}"
            for backup_dir in "$BACKUP_ROOT"/*/; do
                [ ! -d "$backup_dir" ] && continue
                local target_name=$(basename "$backup_dir")
                cleanup_old_backups "$backup_dir" "$target_name" "$MAX_BACKUPS"
            done
            echo -e "${GREEN}✅ Cleanup complete${NC}"
            exit 0
            ;;
        --help|-h)
            cat << 'EOF'
Usage: backup.sh [OPTION]

A smart incremental backup system with change detection, integrity verification,
and automatic cleanup by backup count.

Options:
  --verify, -v   Verify integrity of all backup archives (with interactive repair)
  --status, -s   Show backup status and sync information
  --cleanup, -c  Force removal of old backups exceeding the limit
  --help, -h     Display this help message

Without arguments: Run automatic backup (silent mode, suitable for cron)

Configuration:
  Edit BACKUP_ROOT, MAX_BACKUPS, and BACKUP_TARGETS at the top of the script.

Features:
  - Metadata-based change detection (fast, no full file hashing)
  - Compressed tar.gz archives with MD5 integrity checksums
  - Automatic cleanup: keeps only the latest N backups per target
  - Interactive verification: detect and remove corrupted/excess backups
  - Symlinks to latest backup for easy access
  - Comprehensive logging with timestamps

Examples:
  backup.sh              # Run all backups
  backup.sh --status     # Check backup status
  backup.sh --verify     # Verify integrity and clean up issues
  backup.sh --cleanup    # Force cleanup of old backups
  0 2 * * * /path/to/backup.sh  # Cron: daily at 2 AM
EOF
            exit 0
            ;;
        *)
            # Automatic mode (for cron/systemd timers)
            log "🚀 Starting automatic backup (max backups: $MAX_BACKUPS)"
            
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