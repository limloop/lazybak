#!/bin/bash

# ============================================
# Умная система инкрементального резервного копирования
# ============================================
# Гибкая утилита для создания сжатых архивов указанных директорий,
# отслеживания изменений через метаданные, автоматической очистки
# старых бэкапов по их количеству и проверки целостности.
#
# Предназначена для автоматического запуска через cron, но также
# поддерживает интерактивные режимы для проверки статуса,
# верификации целостности и ручного управления очисткой.
# ============================================

set -o pipefail

# ============================================
# Конфигурация
# ============================================
BACKUP_ROOT="/путь/к/вашим/бэкапам"      # Корневая директория для всех бэкапов
MAX_BACKUPS=5                            # Максимальное количество бэкапов для каждой цели
LOG_FILE="$BACKUP_ROOT/backup.log"       # Путь к файлу журнала

# Цели резервного копирования: "ИМЯ"="путь/к/исходнику"
# Ключи — понятные имена, значения — абсолютные или относительные пути
declare -A BACKUP_TARGETS=(
    ["Документы"]="$HOME/Документы"
    ["Конфиги"]="$HOME/.config"
    ["Проекты"]="/данные/проекты"
)

# Цветовые коды (только для интерактивного вывода в терминал)
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # Без цвета

# ============================================
# Функции логирования
# ============================================
log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "$LOG_FILE"
}

log_error() {
    log "ОШИБКА: $1"
    echo -e "${RED}❌ $1${NC}"
}

log_info() {
    log "ИНФО: $1"
    echo -e "${GREEN}✅ $1${NC}"
}

log_warn() {
    log "ПРЕДУПРЕЖДЕНИЕ: $1"
    echo -e "${YELLOW}⚠️  $1${NC}"
}

log_status() {
    log "$1"
    echo -e "${BLUE}📊 $1${NC}"
}

# ============================================
# Основные функции резервного копирования
# ============================================

# Создание метаданного отпечатка директории
# Использует пути файлов, размеры и время модификации для обнаружения изменений
# Значительно быстрее полного хеширования содержимого для больших директорий
get_dir_fingerprint() {
    local dir="$1"
    
    if [ ! -d "$dir" ]; then
        echo "none"
        return
    fi
    
    # Сбор метаданных файлов: путь|размер|время_модификации
    # Сортировка обеспечивает одинаковый порядок независимо от файловой системы
    find "$dir" -type f -printf "%p|%s|%T@\n" 2>/dev/null | \
        sort | \
        md5sum | \
        cut -d' ' -f1
}

# Проверка необходимости создания бэкапа путём сравнения отпечатков
# Возвращает истину (0), если обнаружены изменения или нет предыдущего бэкапа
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
        return 0  # Первый бэкап всегда выполняется
    fi
}

# Удаление старых бэкапов при превышении лимита MAX_BACKUPS
# Архивы сортируются по имени (формат временной метки обеспечивает хронологический порядок)
# Самые старые архивы удаляются первыми для соблюдения лимита
cleanup_old_backups() {
    local backup_dir="$1"
    local name="$2"
    local max_backups="$3"
    local deleted_count=0
    
    # Сбор всех архивов, отсортированных по имени (именование на основе временных меток)
    local archives=($(find "$backup_dir" -maxdepth 1 -name "*.tar.gz" -type f 2>/dev/null | sort))
    local total_archives=${#archives[@]}
    
    # Удаление самых старых архивов при превышении лимита
    if [ $total_archives -gt $max_backups ]; then
        local to_delete=$((total_archives - max_backups))
        
        # Удаляем первые N архивов (самые старые из-за сортировки)
        for ((i=0; i<to_delete; i++)); do
            local archive="${archives[$i]}"
            
            # Удаляем и архив, и его файл контрольной суммы
            local md5_file="${archive%.tar.gz}.md5"
            rm -f "$archive" "$md5_file" 2>/dev/null
            
            if [ $? -eq 0 ]; then
                deleted_count=$((deleted_count + 1))
                log "🗑️  $name: Удалён старый архив $(basename "$archive")"
            else
                log_warn "$name: Не удалось удалить $(basename "$archive")"
            fi
        done
        
        if [ $deleted_count -gt 0 ]; then
            echo -e "  ${YELLOW}🗑️  Очищено старых бэкапов: $deleted_count (оставлено: $MAX_BACKUPS)${NC}"
            log "🗑️  $name: Удалено $deleted_count старых бэкапов, сохранено $MAX_BACKUPS"
        fi
    fi
}

# Создание бэкапа для одной цели
# Шаги: проверка изменений → создание архива → сохранение контрольной суммы → обновление симлинков → очистка
backup_target() {
    local name="$1"
    local source_path="$2"
    
    # Преобразование относительных путей в абсолютные
    source_path=$(realpath -s "$source_path" 2>/dev/null || echo "$source_path")
    
    local backup_dir="$BACKUP_ROOT/$name"
    local timestamp=$(date +%Y-%m-%d_%H-%M-%S)
    local archive="$backup_dir/${timestamp}.tar.gz"
    local md5_file="$backup_dir/${timestamp}.md5"
    local latest_link="$backup_dir/latest.tar.gz"
    local fingerprint_file="$backup_dir/.fingerprint"
    
    # Создание директории для бэкапов
    mkdir -p "$backup_dir" || {
        log_error "$name: Не удалось создать директорию $backup_dir"
        return 1
    }
    
    # Проверка существования исходника
    if [ ! -e "$source_path" ]; then
        log_warn "$name: Исходный путь не найден: $source_path"
        return 1
    fi
    
    # Пропуск, если изменений не обнаружено
    if ! has_changes "$name" "$source_path"; then
        log_status "$name: Изменений не обнаружено, пропускаю"
        return 0
    fi
    
    log_info "$name: Обнаружены изменения, создаю бэкап..."
    
    # Получение размера исходника до архивации
    local source_size=$(du -sb "$source_path" 2>/dev/null | cut -f1)
    
    # Создание сжатого архива (с сохранением структуры директорий)
    # Использование абсолютного пути исходника для избежания проблем с относительными путями
    if ! tar -czf "$archive" -C "$(dirname "$source_path")" "$(basename "$source_path")" 2>/dev/null; then
        log_error "$name: Не удалось создать архив"
        rm -f "$archive"
        return 1
    fi
    
    # Проверка успешности создания архива
    if [ ! -f "$archive" ] || [ ! -s "$archive" ]; then
        log_error "$name: Архив отсутствует или пуст"
        rm -f "$archive"
        return 1
    fi
    
    # Создание и сохранение контрольной суммы MD5
    md5sum "$archive" | cut -d' ' -f1 > "$md5_file"
    
    # Сохранение отпечатка для будущего обнаружения изменений
    get_dir_fingerprint "$source_path" > "$fingerprint_file"
    
    # Обновление симлинков на последний бэкап
    ln -snf "$(basename "$archive")" "$latest_link"
    ln -snf "$(basename "$md5_file")" "$backup_dir/latest.md5"
    
    # Сохранение пути исходника для отображения статуса
    echo "$source_path" > "$backup_dir/.source_path"
    
    # Вычисление размера архива для отчёта
    local archive_size=$(du -h "$archive" | cut -f1)
    local source_size_hr=$(numfmt --to=iec "$source_size" 2>/dev/null || echo "$source_size bytes")
    
    log_info "$name: Создан архив $archive_size (исходник: $source_size_hr)"
    
    # Удаление бэкапов, превышающих лимит
    cleanup_old_backups "$backup_dir" "$name" "$MAX_BACKUPS"
    
    return 0
}

# ============================================
# Функции интерактивной очистки
# ============================================

# Интерактивное меню для обработки проблемных и избыточных файлов бэкапов
# Позволяет пользователям выборочно удалять повреждённые или лишние архивы
interactive_cleanup() {
    local problem_files=("$@")
    
    if [ ${#problem_files[@]} -eq 0 ]; then
        return 1
    fi
    
    echo -e "\n${YELLOW}🔧 Найдено проблемных файлов: ${#problem_files[@]}${NC}"
    echo -e "${YELLOW}Что вы хотите сделать?${NC}"
    echo "  1) Удалить все проблемные файлы"
    echo "  2) Выбрать файлы для удаления"
    echo "  3) Пропустить (ничего не делать)"
    echo "  4) Удалить ВСЕ старые бэкапы (оставить только последние $MAX_BACKUPS для каждой цели)"
    read -p "Выберите действие [1-4]: " action
    
    case $action in
        1)
            # Удаление всех выявленных проблемных файлов
            local deleted=0
            for file in "${problem_files[@]}"; do
                echo -e "  ${RED}Удаляю: $(basename "$file")${NC}"
                rm -f "$file" "${file%.tar.gz}.md5" 2>/dev/null
                if [ $? -eq 0 ]; then
                    deleted=$((deleted + 1))
                    log "🗑️  Удалён проблемный файл: $file"
                fi
            done
            echo -e "${GREEN}✅ Удалено файлов: $deleted${NC}"
            log "Удалено проблемных файлов: $deleted"
            ;;
        2)
            # Выборочное удаление — пользователь выбирает конкретные файлы
            echo -e "\n${YELLOW}Выберите файлы для удаления (введите номера через пробел):${NC}"
            local i=1
            for file in "${problem_files[@]}"; do
                local size=$(du -h "$file" 2>/dev/null | cut -f1)
                echo "  $i) $(basename "$file") ($size)"
                i=$((i + 1))
            done
            read -p "Номера для удаления: " numbers
            
            local deleted=0
            for num in $numbers; do
                if [ "$num" -ge 1 ] && [ "$num" -le ${#problem_files[@]} ]; then
                    local idx=$((num - 1))
                    local file="${problem_files[$idx]}"
                    echo -e "  ${RED}Удаляю: $(basename "$file")${NC}"
                    rm -f "$file" "${file%.tar.gz}.md5" 2>/dev/null
                    if [ $? -eq 0 ]; then
                        deleted=$((deleted + 1))
                        log "🗑️  Выборочно удалён: $file"
                    fi
                fi
            done
            echo -e "${GREEN}✅ Выборочно удалено файлов: $deleted${NC}"
            ;;
        3)
            echo -e "${BLUE}ℹ️  Пропускаю очистку${NC}"
            ;;
        4)
            # Принудительная очистка всех целей до лимита MAX_BACKUPS
            echo -e "\n${YELLOW}🗑️  Очистка всех старых бэкапов (оставляю последние $MAX_BACKUPS для каждой цели)...${NC}"
            for backup_dir in "$BACKUP_ROOT"/*/; do
                [ ! -d "$backup_dir" ] && continue
                local target_name=$(basename "$backup_dir")
                cleanup_old_backups "$backup_dir" "$target_name" "$MAX_BACKUPS"
            done
            echo -e "${GREEN}✅ Очистка завершена${NC}"
            log "Выполнена полная очистка старых бэкапов"
            ;;
        *)
            echo -e "${RED}Неверный выбор, пропускаю${NC}"
            ;;
    esac
}

# ============================================
# Функции проверки и статуса
# ============================================

# Проверка целостности всех архивов бэкапов с использованием контрольных сумм MD5
# Также обнаруживает бэкапы, превышающие лимит MAX_BACKUPS
# Предлагает интерактивную очистку для повреждённых или избыточных архивов
verify_backups() {
    local has_errors=0
    local total_archives=0
    local ok_archives=0
    local problem_files=()
    local excess_files=()
    
    echo -e "\n${BLUE}🔍 Проверка целостности бэкапов...${NC}"
    log "Начало проверки целостности"
    
    for backup_dir in "$BACKUP_ROOT"/*/; do
        [ ! -d "$backup_dir" ] && continue
        
        local name=$(basename "$backup_dir")
        local target_ok=0
        local target_total=0
        local target_problems=()
        local target_excess=()
        
        echo -e "\n${YELLOW}📁 $name:${NC}"
        
        # Сбор всех архивов, отсортированных по имени
        local archives=($(find "$backup_dir" -maxdepth 1 -name "*.tar.gz" -type f 2>/dev/null | sort))
        
        # Проверка превышения лимита бэкапов
        if [ ${#archives[@]} -gt $MAX_BACKUPS ]; then
            local excess_count=$((${#archives[@]} - $MAX_BACKUPS))
            echo -e "  ${YELLOW}⚠️  Превышен лимит бэкапов: ${#archives[@]}/$MAX_BACKUPS (+$excess_count)${NC}"
            
            # Отмечаем самые старые архивы как избыточные
            for ((i=0; i<excess_count; i++)); do
                excess_files+=("${archives[$i]}")
                target_excess+=("${archives[$i]}")
                echo -e "  ${YELLOW}📌 Избыточный: $(basename "${archives[$i]}")${NC}"
            done
        fi
        
        # Проверка целостности каждого архива
        for archive in "${archives[@]}"; do
            [ -z "$archive" ] && continue
            
            target_total=$((target_total + 1))
            total_archives=$((total_archives + 1))
            
            local archive_name=$(basename "$archive")
            local md5_file="${archive%.tar.gz}.md5"
            
            if [ ! -f "$md5_file" ]; then
                echo -e "  ${RED}❌ $archive_name - Отсутствует файл контрольной суммы${NC}"
                log_error "$name: $archive_name - Отсутствует MD5 файл"
                has_errors=1
                problem_files+=("$archive")
                target_problems+=("$archive")
                continue
            fi
            
            local expected_hash=$(cat "$md5_file")
            local actual_hash=$(md5sum "$archive" | cut -d' ' -f1)
            
            if [ "$expected_hash" = "$actual_hash" ]; then
                echo -e "  ${GREEN}✅ $archive_name - Целый${NC}"
                target_ok=$((target_ok + 1))
                ok_archives=$((ok_archives + 1))
            else
                echo -e "  ${RED}❌ $archive_name - ПОВРЕЖДЁН!${NC}"
                echo -e "     Ожидалось: $expected_hash"
                echo -e "     Получено:  $actual_hash"
                log_error "$name: $archive_name - Несовпадение хеша (повреждён)"
                has_errors=1
                problem_files+=("$archive")
                target_problems+=("$archive")
            fi
        done
        
        if [ $target_total -gt 0 ]; then
            local status_icon="✅"
            [ ${#target_problems[@]} -gt 0 ] && status_icon="⚠️"
            echo -e "  ${BLUE}📊 Результат: $target_ok/$target_total целых $status_icon${NC}"
        else
            echo -e "  ${BLUE}📭 Архивов не найдено${NC}"
        fi
    done
    
    echo ""
    
    # Объединение проблемных и избыточных файлов для очистки
    local all_cleanup_files=()
    all_cleanup_files=("${problem_files[@]}" "${excess_files[@]}")
    
    # Удаление дубликатов из объединённого списка
    local unique_files=()
    declare -A seen
    for file in "${all_cleanup_files[@]}"; do
        if [ ! "${seen[$file]}" ]; then
            unique_files+=("$file")
            seen[$file]=1
        fi
    done
    
    # Отображение сводки и предложение очистки при обнаружении проблем
    if [ $has_errors -eq 0 ] && [ ${#excess_files[@]} -eq 0 ]; then
        echo -e "${GREEN}🎉 Все бэкапы целы и в пределах лимита! ($ok_archives/$total_archives)${NC}"
        log "Проверка пройдена: $ok_archives/$total_archives целых"
    else
        if [ $has_errors -ne 0 ]; then
            echo -e "${RED}⚠️  Обнаружены повреждённые бэкапы!${NC}"
        fi
        if [ ${#excess_files[@]} -gt 0 ]; then
            echo -e "${YELLOW}📌 Обнаружены бэкапы сверх лимита ($MAX_BACKUPS)!${NC}"
        fi
        
        # Предложение интерактивной очистки для выявленных проблем
        if [ ${#unique_files[@]} -gt 0 ]; then
            echo -e "\n${YELLOW}💡 Рекомендуется очистка проблемных и избыточных файлов${NC}"
            interactive_cleanup "${unique_files[@]}"
        fi
    fi
    
    return $has_errors
}

# Отображение текущего статуса бэкапов для всех целей
# Показывает информацию о последнем бэкапе, статус синхронизации, количество архивов и соблюдение лимита
show_status() {
    local total_size=0
    
    echo -e "\n${BLUE}📊 Статус бэкапов:${NC}"
    log "Запрошен статус"
    
    for backup_dir in "$BACKUP_ROOT"/*/; do
        [ ! -d "$backup_dir" ] && continue
        
        local name=$(basename "$backup_dir")
        local target_size=$(du -sb "$backup_dir" 2>/dev/null | cut -f1)
        total_size=$((total_size + target_size))
        
        echo -e "\n  ${YELLOW}📦 $name:${NC}"
        
        # Чтение сохранённого пути исходника
        local source_path_file="$backup_dir/.source_path"
        local source_path=""
        [ -f "$source_path_file" ] && source_path=$(cat "$source_path_file")
        
        # Проверка статуса последнего бэкапа
        local latest_link="$backup_dir/latest.tar.gz"
        if [ -L "$latest_link" ] && [ -f "$latest_link" ]; then
            local latest_name=$(basename "$(readlink "$latest_link")")
            local latest_date=$(stat -c %y "$latest_link" 2>/dev/null | cut -d. -f1)
            local size_hr=$(du -sh "$backup_dir" 2>/dev/null | cut -f1)
            
            echo -e "    📅 Последний: $latest_name"
            echo -e "    🕐 Дата: $latest_date"
            echo -e "    💾 Размер: $size_hr"
            
            # Отображение статуса синхронизации, если исходник существует
            if [ -n "$source_path" ] && [ -e "$source_path" ]; then
                local fingerprint_file="$backup_dir/.fingerprint"
                if [ -f "$fingerprint_file" ]; then
                    local current_fingerprint=$(get_dir_fingerprint "$source_path")
                    local saved_fingerprint=$(cat "$fingerprint_file")
                    
                    if [ "$current_fingerprint" = "$saved_fingerprint" ]; then
                        echo -e "    ${GREEN}✅ Синхронизирован${NC}"
                    else
                        echo -e "    ${YELLOW}⚠️  Есть изменения (требуется бэкап)${NC}"
                    fi
                fi
            elif [ -n "$source_path" ]; then
                echo -e "    ${RED}❌ Исходная директория отсутствует${NC}"
            fi
        else
            echo -e "    ${BLUE}📭 Бэкапов пока нет${NC}"
        fi
        
        # Подсчёт общего количества архивов и проверка соблюдения лимита
        local archive_count=$(find "$backup_dir" -maxdepth 1 -name "*.tar.gz" 2>/dev/null | wc -l)
        local limit_status=""
        if [ $archive_count -gt $MAX_BACKUPS ]; then
            limit_status=" ${YELLOW}⚠️ ПРЕВЫШЕН ЛИМИТ!${NC}"
        fi
        echo -e "    📑 Всего архивов: $archive_count (макс: $MAX_BACKUPS)$limit_status"
        
        # Отображение диапазона дат доступных бэкапов
        if [ $archive_count -gt 0 ]; then
            local oldest=$(find "$backup_dir" -maxdepth 1 -name "*.tar.gz" -type f 2>/dev/null | sort | head -n1)
            local newest=$(find "$backup_dir" -maxdepth 1 -name "*.tar.gz" -type f 2>/dev/null | sort | tail -n1)
            
            if [ -n "$oldest" ] && [ -n "$newest" ]; then
                echo -e "    📆 Диапазон: $(basename "$oldest" .tar.gz) — $(basename "$newest" .tar.gz)"
            fi
        fi
    done
    
    local total_size_hr=$(numfmt --to=iec "$total_size" 2>/dev/null || echo "$total_size bytes")
    echo -e "\n${BLUE}💾 Общий размер бэкапов: $total_size_hr${NC}"
    
    log "Статус: Общий размер $total_size_hr"
}

# ============================================
# Главная точка входа
# ============================================
main() {
    # Создание корневой директории бэкапов, если её нет
    mkdir -p "$BACKUP_ROOT" || {
        echo "Ошибка: Не удалось создать $BACKUP_ROOT" >&2
        exit 1
    }
    
    # Разбор аргументов командной строки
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
            # Принудительная очистка всех целей до лимита MAX_BACKUPS
            echo -e "${BLUE}🗑️  Принудительная очистка старых бэкапов...${NC}"
            for backup_dir in "$BACKUP_ROOT"/*/; do
                [ ! -d "$backup_dir" ] && continue
                local target_name=$(basename "$backup_dir")
                cleanup_old_backups "$backup_dir" "$target_name" "$MAX_BACKUPS"
            done
            echo -e "${GREEN}✅ Очистка завершена${NC}"
            exit 0
            ;;
        --help|-h)
            cat << 'EOF'
Использование: backup.sh [ОПЦИЯ]

Умная система инкрементального резервного копирования с обнаружением изменений,
проверкой целостности и автоматической очисткой по количеству бэкапов.

Опции:
  --verify, -v   Проверить целостность всех архивов (с интерактивным восстановлением)
  --status, -s   Показать статус бэкапов и информацию о синхронизации
  --cleanup, -c  Принудительно удалить старые бэкапы, превышающие лимит
  --help, -h     Показать эту справку

Без аргументов: Запуск автоматического бэкапа (тихий режим, подходит для cron)

Конфигурация:
  Отредактируйте BACKUP_ROOT, MAX_BACKUPS и BACKUP_TARGETS в начале скрипта.

Возможности:
  - Обнаружение изменений на основе метаданных (быстро, без полного хеширования)
  - Сжатые архивы tar.gz с контрольными суммами MD5 для целостности
  - Автоматическая очистка: хранение только последних N бэкапов для каждой цели
  - Интерактивная проверка: обнаружение и удаление повреждённых/избыточных бэкапов
  - Симлинки на последний бэкап для удобного доступа
  - Подробное логирование с временными метками

Примеры:
  backup.sh              # Запуск всех бэкапов
  backup.sh --status     # Проверка статуса бэкапов
  backup.sh --verify     # Проверка целостности и очистка проблем
  backup.sh --cleanup    # Принудительная очистка старых бэкапов
  0 2 * * * /путь/к/backup.sh  # Cron: ежедневно в 2 часа ночи
EOF
            exit 0
            ;;
        *)
            # Автоматический режим (для cron/systemd таймеров)
            log "🚀 Запуск автоматического бэкапа (макс. бэкапов: $MAX_BACKUPS)"
            
            local success_count=0
            local total_count=${#BACKUP_TARGETS[@]}
            
            # Обработка всех настроенных целей бэкапа
            for target_name in "${!BACKUP_TARGETS[@]}"; do
                if backup_target "$target_name" "${BACKUP_TARGETS[$target_name]}"; then
                    success_count=$((success_count + 1))
                fi
            done
            
            log "✅ Бэкап завершён: обработано $success_count/$total_count целей"
            ;;
    esac
}

# ============================================
# Запуск
# ============================================
main "$@"