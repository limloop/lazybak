<details>
<summary><i>🇷🇺 Русская версия / Russian version...</i></summary>

# 📦 Умная инкрементальная система резервного копирования

Легковесный скрипт резервного копирования для Linux, не требующий внешних зависимостей. Создаёт сжатые архивы только при обнаружении изменений. Разработан для простоты, надёжности и удобной автоматизации.

## ✨ Возможности

- **Обнаружение изменений** – использует контрольную сумму метаданных для пропуска бэкапов, если ничего не изменилось
- **Проверка целостности** – MD5-хеши для каждого архива со встроенной верификацией
- **Автоматическая очистка** – удаляет бэкапы старше заданного срока хранения
- **Управление симлинками** – поддерживает `latest.tar.gz`, указывающий на последний бэкап
- **Информационная панель** – быстрый обзор всех бэкапов, размеров и статуса синхронизации
- **Дружественность к cron** – молчалив по умолчанию, подробен только в интерактивных режимах
- **Гибкие пути** – резервное копирование любой директории в любом месте файловой системы

## 📋 Требования

- Linux с Bash 4.0+
- Стандартные утилиты: `tar`, `find`, `md5sum`, `du`
- Нет внешних зависимостей

## 🚀 Быстрый старт

1. **Скачайте скрипт**
   ```bash
   curl -O https://raw.githubusercontent.com/limloop/lazybak/main/backup_ru.sh
   chmod +x backup_ru.sh
   ```

2. **Настройте цели резервного копирования**

   Отредактируйте секцию конфигурации в начале `backup_ru.sh`:
   ```bash
   BACKUP_ROOT="/mnt/backups"    # Куда сохранять бэкапы
   KEEP_DAYS=14                   # Как долго хранить бэкапы
   
   declare -A BACKUP_TARGETS=(
       ["Документы"]="$HOME/Документы"
       ["Конфиги"]="$HOME/.config"
       ["ДанныеСервера"]="/opt/server/data"
   )
   ```

3. **Запустите первый бэкап**
   ```bash
   ./backup_ru.sh
   ```

## 📖 Использование

### Автоматическое резервное копирование (по умолчанию)
```bash
./backup_ru.sh
```
Молча проверяет все настроенные цели и создаёт бэкапы только при обнаружении изменений. Идеально для заданий cron.

### Проверка статуса
```bash
./backup_ru.sh --status
# или: ./backup_ru.sh -s
```
Отображает статистику бэкапов, даты последних архивов, размеры и синхронизированы ли источники.

### Проверка целостности
```bash
./backup_ru.sh --verify
# или: ./backup_ru.sh -v
```
Проверяет все архивы бэкапов на соответствие их MD5-хешам, чтобы убедиться в отсутствии повреждений.

### Справка
```bash
./backup_ru.sh --help
# или: ./backup_ru.sh -h
```

## ⏰ Автоматизация с помощью Cron

Добавьте в crontab (`crontab -e`):
```bash
# Запуск ежедневно в 2:00
0 2 * * * /home/user/backup_ru.sh

# Запуск каждые 6 часов с логированием
0 */6 * * * /home/user/backup_ru.sh >> /var/log/backup-cron.log 2>&1
```

С таймером systemd:
```ini
# /etc/systemd/system/backup.service
[Unit]
Description=Smart backup service

[Service]
Type=oneshot
ExecStart=/home/user/backup_ru.sh
User=user
```

```ini
# /etc/systemd/system/backup.timer
[Unit]
Description=Daily backup timer

[Timer]
OnCalendar=daily
Persistent=true

[Install]
WantedBy=timers.target
```

## 🗂️ Структура бэкапов

```
/mnt/backups/
├── backup.log                    # Журнал активности
├── Документы/
│   ├── 2026-06-01_02-00-00.tar.gz
│   ├── 2026-06-01_02-00-00.md5
│   ├── 2026-06-02_02-00-00.tar.gz
│   ├── 2026-06-02_02-00-00.md5
│   ├── .fingerprint              # Метаданные для обнаружения изменений
│   ├── .source_path              # Ссылка на исходный путь
│   ├── latest.tar.gz -> 2026-06-02_02-00-00.tar.gz
│   └── latest.md5 -> 2026-06-02_02-00-00.md5
├── Конфиги/
│   └── ...
└── ДанныеСервера/
    └── ...
```

## 🔧 Как это работает

### Обнаружение изменений
Вместо сравнения содержимого файлов (медленно для больших директорий) скрипт генерирует «отпечаток» из метаданных файлов:
- Пути к файлам
- Размеры файлов
- Временные метки изменения

Этот отпечаток хешируется и сравнивается с последним бэкапом. Полный бэкап запускается только если они различаются.

### Процесс резервного копирования
1. Проверить, существует ли исходная директория
2. Сгенерировать текущий отпечаток
3. Сравнить с сохранённым отпечатком → пропустить, если идентичны
4. Создать архив `.tar.gz`
5. Сгенерировать и сохранить MD5-хеш
6. Обновить симлинк `latest.tar.gz`
7. Очистить архивы старше `KEEP_DAYS`

### Восстановление из бэкапа
```bash
# Восстановить последний бэкап Документов
tar -xzf /mnt/backups/Документы/latest.tar.gz -C /путь/для/восстановления/

# Восстановить конкретную версию
tar -xzf /mnt/backups/Документы/2026-06-01_02-00-00.tar.gz -C /путь/для/восстановления/
```

## 📝 Примеры конфигурации

### Личные файлы
```bash
declare -A BACKUP_TARGETS=(
    ["Документы"]="$HOME/Документы"
    ["Фото"]="$HOME/Изображения"
    ["Музыка"]="$HOME/Музыка"
    ["ТочечныеФайлы"]="$HOME/.config"
)
```

### Проекты разработки
```bash
declare -A BACKUP_TARGETS=(
    ["Фронтенд"]="/var/www/project/frontend"
    ["БазаДанных"]="/var/lib/mysql/dumps"
    ["GitРепозитории"]="/home/dev/repos"
)
```

### Конфигурация сервера
```bash
declare -A BACKUP_TARGETS=(
    ["Nginx"]="/etc/nginx"
    ["Systemd"]="/etc/systemd/system"
    ["Docker"]="/var/lib/docker/volumes"
)
```

## 🛡️ Проверка целостности

Регулярная проверка предотвращает незаметное повреждение данных:

```bash
# Ручная проверка
./backup_ru.sh --verify

# Автоматическая ежемесячная проверка в cron
0 0 1 * * /home/user/backup_ru.sh --verify >> /var/log/backup-verify.log 2>&1
```

Скрипт сообщит:
- ✅ Действительные архивы (хеш совпадает)
- ❌ Повреждённые архивы (хеш не совпадает)
- ⚠️ Отсутствующие файлы хешей

## 📊 Мониторинг

Журнал бэкапов (`$BACKUP_ROOT/backup.log`) содержит временные метки для всех операций:
```
[2026-06-01 02:00:01] 🚀 Starting automatic backup
[2026-06-01 02:00:01] INFO: Documents: Changes detected, creating backup...
[2026-06-01 02:00:15] INFO: Documents: Created archive 45M (source: 52M)
[2026-06-01 02:00:15] 🗑️  Documents: Removed 2 old backup(s)
[2026-06-01 02:00:15] INFO: Configs: No changes detected, skipping
[2026-06-01 02:00:15] ✅ Backup complete: 1/2 targets processed
```

---

**Примечание**: Этот скрипт создаёт резервные копии, а не снимки. Он каждый раз создаёт независимые архивы `.tar.gz`. Для больших часто меняющихся наборов данных рассмотрите дополнительные решения, такие как `rsync` или `borgbackup`.

</details>

# 📦 Smart Incremental Backup System

A lightweight, dependency-free backup script for Linux that intelligently creates compressed archives only when changes are detected. Designed for simplicity, reliability, and easy automation.

## ✨ Features

- **Change Detection** – Uses metadata fingerprinting to skip backups when nothing has changed
- **Integrity Verification** – MD5 checksums for every archive with built-in verification
- **Automatic Cleanup** – Removes backups older than configurable retention period
- **Symlink Management** – Maintains `latest.tar.gz` pointing to the most recent backup
- **Status Dashboard** – Quick overview of all backups, sizes, and sync status
- **Cron-Friendly** – Silent by default, verbose only in interactive modes
- **Flexible Paths** – Back up any directory, anywhere on the filesystem

## 📋 Requirements

- Linux with Bash 4.0+
- Standard tools: `tar`, `find`, `md5sum`, `du`
- No external dependencies

## 🚀 Quick Start

1. **Download the script**
   ```bash
   curl -O https://raw.githubusercontent.com/limloop/lazybak/main/backup_en.sh
   chmod +x backup_en.sh
   ```

2. **Configure your backup targets**
   
   Edit the configuration section at the top of `backup_en.sh`:
   ```bash
   BACKUP_ROOT="/mnt/backups"    # Where to store backups
   KEEP_DAYS=14                   # How long to keep backups
   
   declare -A BACKUP_TARGETS=(
       ["Documents"]="$HOME/Documents"
       ["Configs"]="$HOME/.config"
       ["ServerData"]="/opt/server/data"
   )
   ```

3. **Run your first backup**
   ```bash
   ./backup_en.sh
   ```

## 📖 Usage

### Automatic Backup (Default)
```bash
./backup_en.sh
```
Silently checks all configured targets and creates backups only when changes are detected. Perfect for cron jobs.

### Check Status
```bash
./backup_en.sh --status
# or: ./backup_en.sh -s
```
Displays backup statistics, latest archive dates, sizes, and whether sources are in sync.

### Verify Integrity
```bash
./backup_en.sh --verify
# or: ./backup_en.sh -v
```
Checks all backup archives against their MD5 checksums to ensure nothing is corrupted.

### Help
```bash
./backup_en.sh --help
# or: ./backup_en.sh -h
```

## ⏰ Automation with Cron

Add to your crontab (`crontab -e`):
```bash
# Run daily at 2:00 AM
0 2 * * * /home/user/backup_en.sh

# Run every 6 hours with logging
0 */6 * * * /home/user/backup_en.sh >> /var/log/backup-cron.log 2>&1
```

With systemd timer:
```ini
# /etc/systemd/system/backup.service
[Unit]
Description=Smart backup service

[Service]
Type=oneshot
ExecStart=/home/user/backup_en.sh
User=user
```

```ini
# /etc/systemd/system/backup.timer
[Unit]
Description=Daily backup timer

[Timer]
OnCalendar=daily
Persistent=true

[Install]
WantedBy=timers.target
```

## 🗂️ Backup Structure

```
/mnt/backups/
├── backup.log                    # Activity log
├── Documents/
│   ├── 2026-06-01_02-00-00.tar.gz
│   ├── 2026-06-01_02-00-00.md5
│   ├── 2026-06-02_02-00-00.tar.gz
│   ├── 2026-06-02_02-00-00.md5
│   ├── .fingerprint              # Metadata for change detection
│   ├── .source_path              # Reference to original path
│   ├── latest.tar.gz -> 2026-06-02_02-00-00.tar.gz
│   └── latest.md5 -> 2026-06-02_02-00-00.md5
├── Configs/
│   └── ...
└── ServerData/
    └── ...
```

## 🔧 How It Works

### Change Detection
Instead of comparing file contents (slow for large directories), the script generates a "fingerprint" from file metadata:
- File paths
- File sizes  
- Modification timestamps

This fingerprint is hashed and compared against the last backup. Only if it differs does a full backup run.

### Backup Process
1. Check if source directory exists
2. Generate current fingerprint
3. Compare with saved fingerprint → skip if identical
4. Create `.tar.gz` archive
5. Generate and save MD5 checksum
6. Update `latest.tar.gz` symlink
7. Clean up archives older than `KEEP_DAYS`

### Restoring a Backup
```bash
# Restore latest backup of Documents
tar -xzf /mnt/backups/Documents/latest.tar.gz -C /restore/path/

# Restore specific version
tar -xzf /mnt/backups/Documents/2026-06-01_02-00-00.tar.gz -C /restore/path/
```

## 📝 Configuration Examples

### Personal Files
```bash
declare -A BACKUP_TARGETS=(
    ["Docs"]="$HOME/Documents"
    ["Pics"]="$HOME/Pictures"
    ["Music"]="$HOME/Music"
    ["Dotfiles"]="$HOME/.config"
)
```

### Development Projects
```bash
declare -A BACKUP_TARGETS=(
    ["Frontend"]="/var/www/project/frontend"
    ["Database"]="/var/lib/mysql/dumps"
    ["GitRepos"]="/home/dev/repos"
)
```

### Server Configuration
```bash
declare -A BACKUP_TARGETS=(
    ["Nginx"]="/etc/nginx"
    ["Systemd"]="/etc/systemd/system"
    ["Docker"]="/var/lib/docker/volumes"
)
```

## 🛡️ Integrity Verification

Regular verification prevents silent data corruption:

```bash
# Manual check
./backup_en.sh --verify

# Monthly automated check in cron
0 0 1 * * /home/user/backup_en.sh --verify >> /var/log/backup-verify.log 2>&1
```

The script will report:
- ✅ Valid archives (checksum matches)
- ❌ Corrupted archives (checksum mismatch)
- ⚠️ Missing checksum files

## 📊 Monitoring

The backup log (`$BACKUP_ROOT/backup.log`) contains timestamps for all operations:
```
[2026-06-01 02:00:01] 🚀 Starting automatic backup
[2026-06-01 02:00:01] INFO: Documents: Changes detected, creating backup...
[2026-06-01 02:00:15] INFO: Documents: Created archive 45M (source: 52M)
[2026-06-01 02:00:15] 🗑️  Documents: Removed 2 old backup(s)
[2026-06-01 02:00:15] INFO: Configs: No changes detected, skipping
[2026-06-01 02:00:15] ✅ Backup complete: 1/2 targets processed
```

---

**Note**: This script makes backups, not snapshots. It creates independent `.tar.gz` archives each time. For large frequently-changing datasets, consider complementary solutions like `rsync` or `borgbackup`.
