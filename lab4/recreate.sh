#!/usr/bin/env bash

set -euo pipefail

DB_NAME="alcotronic"
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$DIR")"

PYTHON="$ROOT/.venv/bin/python"
[ -x "$PYTHON" ] || PYTHON="python3"

export PGOPTIONS="-c client_min_messages=warning"

echo "1/5 Удаление базы $DB_NAME"
dropdb --if-exists --force "$DB_NAME"

echo "2/5 Создание базы $DB_NAME"
createdb "$DB_NAME"

echo "3/5 Схема (schema.sql)"
psql -d "$DB_NAME" -v ON_ERROR_STOP=1 -q -f "$DIR/schema.sql"

echo "4/5 Справочники (seed.sql)"
psql -d "$DB_NAME" -v ON_ERROR_STOP=1 -q -f "$DIR/seed.sql" > /dev/null

echo "5/5 Тестовые данные (generate_data.py)"
"$PYTHON" "$DIR/generate_data.py"

# обнавляем статистику, вывод кол-ва строк в табл
psql -d "$DB_NAME" -q -c "ANALYZE;"
psql -d "$DB_NAME" -P pager=off -c "
SELECT c.relname AS table_name, c.reltuples::bigint AS rows
FROM pg_class AS c
JOIN pg_namespace AS n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind = 'r'
ORDER BY c.relname;"
echo "Готово: база $DB_NAME пересоздана."
